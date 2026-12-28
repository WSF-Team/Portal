//
//  AppleAccountSigningView.swift
//  Portal
//
//  The Apple Account signing method: sign in with an Apple Account, let Portal ask Apple
//  for a development certificate, and sign apps with it.
//

import SwiftUI
import NimbleViews

struct AppleAccountSigningView: View {
	@StateObject private var _manager = AppleAccountSigningManager.shared

	@AppStorage(AppleAccountSigningManager.automaticCertificatesKey) private var _automaticCertificates = true

	@State private var _email: String = ""
	@State private var _password: String = ""
	@State private var _code: String = ""
	@State private var _udid: String = ""

	@State private var _isBusy = false
	@State private var _showCodeAlert = false
	@State private var _showSignOutAlert = false
	@State private var _showOtherCodeSheet = false
	@State private var _showManageCertificates = false
	@State private var _showQuotaAlert = false
	@State private var _quotaError: PACertificateError?

	var body: some View {
		NBList(.localized("Apple Account Signing")) {
			if _manager.isSignedIn {
				_accountSection
				_teamSection
				_certificateSection
				_automaticCertificatesSection
				_signOutSection
			} else {
				_signInSection
			}
			
			_deviceSection
			_creditsSection
		}
		.onAppear {
			_udid = _manager.account?.deviceUDID ?? _manager.pendingUDID ?? AppleAccountSigningManager.deviceUDID() ?? ""
		}
		.onChange(of: _manager.account?.deviceUDID) { newValue in
			if let udid = newValue, !udid.isEmpty {
				_udid = udid
			}
		}
		.onChange(of: _manager.pendingUDID) { newValue in
			if let udid = newValue, !udid.isEmpty {
				_udid = udid
			}
		}
		.onChange(of: _manager.challenge != nil) { needsCode in
			if needsCode {
				_showCodeAlert = true
			}
		}
		.onChange(of: _manager.quotaError) { error in
			if let error {
				_quotaError = error
				_showQuotaAlert = true
			}
		}
		.alert(.localized("2FA Code"), isPresented: $_showCodeAlert) {
			TextField(.localized("Enter Code"), text: $_code)
				.keyboardType(.numberPad)
				.textContentType(.oneTimeCode)

			Button(.localized("Finish")) {
				_submitCode()
			}
			Button(.localized("Cancel"), role: .cancel) {
				_code = ""
				_showOtherCodeSheet = true
			}
		} message: {
			Text(_twoFactorMessage)
		}
		.sheet(isPresented: $_showOtherCodeSheet) {
			_otherCodeOptions
				.presentationDetents([.medium])
		}
		.alert(_quotaError?.errorTitle ?? String.localized("Certificate Limit Reached"), isPresented: $_showQuotaAlert) {
			Button(.localized("Manage Certificates")) {
				_showManageCertificates = true
			}
			Button(.localized("Retry")) {
				_createCertificate()
			}
			Button(.localized("Cancel"), role: .cancel) {}
		} message: {
			Text(_quotaError?.errorDescription ?? String.localized(PACertificateError.quotaMessage))
		}
		.sheet(isPresented: $_showManageCertificates) {
			NBNavigationView(.localized("Manage Certificates"), displayMode: .inline) {
				PAManageCertificatesView(showsCloseButton: true, recovery: PACertificateRecoveryContext(onCertificateRevoked: { _ in
					try await _recoverCertificate()
				}))
			}
		}
	}
}

// MARK: - Sign in

extension AppleAccountSigningView {
	@ViewBuilder
	private var _signInSection: some View {
		NBSection(.localized("Apple Account")) {
			TextField(.localized("Email"), text: $_email)
				.textContentType(.username)
				.keyboardType(.emailAddress)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()

			SecureField(.localized("Password"), text: $_password)
				.textContentType(.password)

			Button {
				_signIn()
			} label: {
				Label(.localized("Sign In"), systemImage: "person.badge.key")
			}
			.disabled(_email.isEmpty || _password.isEmpty || _isBusy)

			if _isBusy {
				HStack(spacing: 8) {
					ProgressView()
					Text(.localized("Talking to Apple…"))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			}
		} footer: {
			Text(.localized("Your Apple Account is used on this device only, to ask Apple for a certificate. Portal never sends it anywhere else."))
		}

		if _manager.challenge != nil && !_showCodeAlert {
			_twoFactorSection
		}
	}

	@ViewBuilder
	private var _twoFactorSection: some View {
		if let challenge = _manager.challenge {
			NBSection(.localized("2FA Code")) {
				if let error = challenge.lastError {
					Text(error)
						.font(.footnote)
						.foregroundStyle(.red)
				}

				Button {
					_showCodeAlert = true
				} label: {
					Label(.localized("Enter Code"), systemImage: "number")
				}

				Button {
					_showOtherCodeSheet = true
				} label: {
					Label(.localized("Other Code Options"), systemImage: "ellipsis.circle")
				}
			}
		}
	}

	@ViewBuilder
	private var _otherCodeOptions: some View {
		NBList(.localized("Other Code Options")) {
			if let challenge = _manager.challenge {
				Section {
					switch challenge.method {
					case .device:
						Label(.localized("Apple sent a code to your other devices."), systemImage: "iphone.gen2")
					case .sms:
						Label(.localized("Apple sent the code by text."), systemImage: "message")
					case .voice:
						Label(.localized("Apple will call you with the code."), systemImage: "phone")
					case .choose:
						Label(.localized("Choose where Apple should send the code."), systemImage: "questionmark.circle")
					}

					Button(.localized("Send to Other Devices"), systemImage: "iphone.gen2") {
						_run { try await _manager.sendCodeToDevices() }
					}

					ForEach(challenge.numbers, id: \.id) { number in
						if number.pushMode.lowercased() == "voice" {
							Button("\(number.number) — \(String.localized("Call"))", systemImage: "phone") {
								_run { try await _manager.callNumber(numberID: number.id) }
							}
						} else {
							Button("\(number.number) — \(String.localized("Text"))", systemImage: "message") {
								_run { try await _manager.sendCodeBySMS(numberID: number.id) }
							}
						}
					}

					Button(.localized("Send the Code Again"), systemImage: "arrow.clockwise") {
						_run { try await _manager.resendCode() }
					}

					Button(.localized("Enter Code"), systemImage: "number") {
						_showOtherCodeSheet = false
						_showCodeAlert = true
					}
				}
			}
		}
	}

	private var _twoFactorMessage: String {
		guard let challenge = _manager.challenge else {
			return .localized("Enter the code Apple sent you.")
		}

		switch challenge.method {
		case .device:
			return .localized("Apple sent a code to your other devices.")
		case .sms:
			return .localized("Apple sent the code by text.")
		case .voice:
			return .localized("Apple will call you with the code.")
		case .choose:
			return .localized("Choose where Apple should send the code.")
		}
	}
}

// MARK: - Account

extension AppleAccountSigningView {
	@ViewBuilder
	private var _accountSection: some View {
		NBSection(.localized("Signed In")) {
			LabeledContent(.localized("Apple Account")) {
				Text(_manager.appleAccount ?? .localized("Unknown"))
			}
			LabeledContent(.localized("Team")) {
				Text(_manager.teamName ?? .localized("Unknown"))
			}
		}
	}

	@ViewBuilder
	private var _teamSection: some View {
		if let teams = _manager.account?.session?.teams, teams.count > 1 {
			NBSection(.localized("Team")) {
				Picker(.localized("Signing Team"), selection: Binding(
					get: { _manager.account?.teamID ?? "" },
					set: { teamID in
						if let team = teams.first(where: { $0.teamID == teamID }) {
							_manager.selectTeam(team)
						}
					}
				)) {
					ForEach(teams) { team in
						Text(team.name).tag(team.teamID)
					}
				}
			}
		}
	}

	@ViewBuilder
	private var _deviceSection: some View {
		let storedUDID = _manager.account?.deviceUDID
		let pendingUDID = _manager.pendingUDID
		let automaticUDID = AppleAccountSigningManager.deviceUDID()
		let udid = (storedUDID?.isEmpty == false ? storedUDID : (pendingUDID?.isEmpty == false ? pendingUDID : automaticUDID)) ?? ""

		NBSection(.localized("Device")) {
			if udid.isEmpty || !_manager.isSignedIn {
				TextField(.localized("UDID"), text: $_udid)
					.font(.system(.footnote, design: .monospaced))
					.textInputAutocapitalization(.characters)
					.autocorrectionDisabled()
					.submitLabel(.done)
					.onSubmit { _saveUDID() }

				Button(.localized("Save UDID")) {
					_saveUDID()
				}
				.disabled(_udid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

				if !_manager.isSignedIn {
					Text(.localized("This UDID will be saved and used when you sign in."))
						.font(.caption)
						.foregroundStyle(.secondary)
				}
			} else {
				LabeledContent(.localized("Device UDID")) {
					Text(udid)
						.font(.system(.footnote, design: .monospaced))
						.textSelection(.enabled)
				}
			}
		} footer: {
			if udid.isEmpty {
				Text(.localized("Portal couldn't read this device's UDID. Enter it manually — once a UDID is added, it can't be edited for this device."))
			} else if !_manager.isSignedIn {
				Text(.localized("This UDID will be saved permanently when you sign in with your Apple Account."))
			} else {
				Text(.localized("Apple puts this device's UDID in the provisioning profile. It is read from Portal's own profile when it can be."))
			}
		}
	}

	@ViewBuilder
	private var _certificateSection: some View {
		NBSection(.localized("Certificate")) {
			if let certificate = _manager.certificate {
				CertificatesCellView(cert: certificate)

				Button {
					_createCertificate()
				} label: {
					Label(.localized("Make New Certificate"), systemImage: "arrow.clockwise")
				}
				.disabled(_isBusy)

				NavigationLink {
					PAManageCertificatesView()
				} label: {
					Label(.localized("Manage Certificates"), systemImage: "list.bullet.rectangle")
				}
			} else {
				if let error = _manager.certificateError {
					Text(error)
						.font(.footnote)
						.foregroundStyle(.red)
				}

				if let quotaError = _manager.quotaError {
					_quotaInline(quotaError)
				}

				Button {
					_createCertificate()
				} label: {
					Label(.localized("Request Certificate"), systemImage: "checkmark.seal")
				}
				.disabled(_isBusy || _manager.isWorking)

				NavigationLink {
					PAManageCertificatesView()
				} label: {
					Label(.localized("Manage Certificates"), systemImage: "list.bullet.rectangle")
				}

				if _isBusy || _manager.isWorking {
					HStack(spacing: 8) {
						ProgressView()
						Text(.localized("Asking Apple for a certificate…"))
							.font(.footnote)
							.foregroundStyle(.secondary)
					}
				}
			}
		} footer: {
			Text(.localized("Portal reuses an existing signing identity when it can. If Apple reports the certificate limit is reached, manage your certificates here to free space."))
		}
	}

	@ViewBuilder
	private func _quotaInline(_ error: PACertificateError) -> some View {
		VStack(alignment: .leading, spacing: 8) {
			Label(error.errorTitle, systemImage: "exclamationmark.triangle.fill")
				.foregroundStyle(.orange)
			Text(error.errorDescription ?? "")
				.font(.footnote)
				.foregroundStyle(.secondary)
			HStack {
				Button(.localized("Manage Certificates")) {
					_showManageCertificates = true
				}
				Button(.localized("Retry")) {
					_createCertificate()
				}
			}
			.buttonStyle(.bordered)
			.controlSize(.small)
		}
	}

	@ViewBuilder
	private var _automaticCertificatesSection: some View {
		Section {
			Toggle(.localized("Automatic Certificates"), isOn: $_automaticCertificates)
		} footer: {
			Text(.localized("Portal checks the certificate and provisioning profile expiration separately. It reuses a valid identity, refreshes only the profile when needed, and asks for a new certificate only when necessary. The system decides when background checks run; Portal also checks when it opens or returns to the foreground."))
		}
	}

	@ViewBuilder
	private var _creditsSection: some View {
		Section {
			Link(destination: URL(string: "https://github.com/FrizzleM/SideInstaller")!) {
				Label(.localized("Credits to Frizzle"), systemImage: "arrow.up.right.square")
			}
		}
	}

	@ViewBuilder
	private var _signOutSection: some View {
		Section {
			Button(.localized("Sign Out"), systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
				_showSignOutAlert = true
			}
			.alert(.localized("Sign Out"), isPresented: $_showSignOutAlert) {
				Button(.localized("Cancel"), role: .cancel) {}
				Button(.localized("Sign Out"), role: .destructive) {
					_manager.signOut()
					_password = ""
					_code = ""
					_showCodeAlert = false
					_showOtherCodeSheet = false
				}
			} message: {
				Text("Do you want to sign out of your Apple Account in Portal?")
			}
		}
	}
}

// MARK: - Actions

extension AppleAccountSigningView {
	@MainActor
	private func _createCertificate() {
		_isBusy = true
		Task {
			defer { _isBusy = false }
			do {
				_ = try await _manager.createCertificate()
				_quotaError = nil
			} catch let error as PACertificateError {
				if error.isQuotaError {
					_quotaError = error
					_showQuotaAlert = true
				} else {
					UIAlertController.showAlertWithOk(title: error.errorTitle, message: error.errorDescription ?? "")
				}
			} catch {
				UIAlertController.showAlertWithOk(
					title: .localized("Apple Account Signing"),
					message: error.localizedDescription
				)
			}
		}
	}

	/// Continues the original certificate request after the user revoked a
	/// certificate in Manage Certificates.
	@MainActor
	private func _recoverCertificate() async throws {
		do {
			_ = try await _manager.createCertificate()
			_showManageCertificates = false
			_showQuotaAlert = false
			_quotaError = nil
		} catch let error as PACertificateError {
			_quotaError = error
			if error.isQuotaError {
				_showQuotaAlert = true
			}
			throw error
		}
	}

	private func _signIn() {
		_run {
			_ = try await _manager.signIn(appleAccount: _email, password: _password)
			_password = ""
		}
	}

	private func _submitCode() {
		_isBusy = true
		Task {
			defer { _isBusy = false }
			do {
				try await _manager.submit(code: _code)
				_code = ""
			} catch {
				// Keep the code alert up so the code can be tried again.
				_showCodeAlert = true
				UIAlertController.showAlertWithOk(
					title: .localized("Apple Account Signing"),
					message: error.localizedDescription
				)
			}
		}
	}

	private func _saveUDID() {
		_manager.setDeviceUDID(_udid)
		// Show feedback based on sign-in state
		if _manager.isSignedIn {
			UIAlertController.showAlertWithOk(
				title: .localized("UDID Saved"),
				message: .localized("Device UDID has been saved permanently.")
			)
		} else {
			UIAlertController.showAlertWithOk(
				title: .localized("UDID Saved"),
				message: .localized("Device UDID will be saved when you sign in with your Apple Account.")
			)
		}
	}

	private func _run(_ action: @escaping () async throws -> Void) {
		_isBusy = true
		Task {
			defer { _isBusy = false }
			do {
				try await action()
			} catch {
				UIAlertController.showAlertWithOk(
					title: .localized("Apple Account Signing"),
					message: error.localizedDescription
				)
			}
		}
	}
}
