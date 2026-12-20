//
//  AppleIDSigningView.swift
//  Portal
//
//  The Apple ID signing method: sign in with an Apple ID, let Portal ask Apple
//  for a development certificate, and sign apps with it.
//

import SwiftUI
import NimbleViews

struct AppleIDSigningView: View {
	@StateObject private var _manager = AppleIDSigningManager.shared

	@State private var _email: String = ""
	@State private var _password: String = ""
	@State private var _code: String = ""
	@State private var _udid: String = ""

	@State private var _isBusy = false

	var body: some View {
		NBList(.localized("Apple ID Signing")) {
			if _manager.isSignedIn {
				_accountSection
				_teamSection
				_deviceSection
				_certificateSection
				_signOutSection
			} else {
				_signInSection
				_deviceSection
			}
		}
		.onAppear {
			_udid = _manager.account?.deviceUDID ?? AppleIDSigningManager.deviceUDID() ?? ""
		}
	}
}

// MARK: - Sign in

extension AppleIDSigningView {
	@ViewBuilder
	private var _signInSection: some View {
		NBSection(.localized("Apple ID")) {
			TextField(.localized("Apple ID Email"), text: $_email)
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
			Text(.localized("Your Apple ID is used on this device only, to ask Apple for a certificate. Portal never sends it anywhere else."))
		}

		if let challenge = _manager.challenge {
			_twoFactorSection(challenge)
		}
	}

	@ViewBuilder
	private func _twoFactorSection(_ challenge: AppleIDTwoFactorChallenge) -> some View {
		NBSection(.localized("Two-Factor Code")) {
			switch challenge.method {
			case .device:
				Text(.localized("Apple sent a code to your other devices."))
					.font(.footnote)
					.foregroundStyle(.secondary)
			case .sms:
				Text(.localized("Apple sent the code by text."))
					.font(.footnote)
					.foregroundStyle(.secondary)
			case .voice:
				Text(.localized("Apple will call you with the code."))
					.font(.footnote)
					.foregroundStyle(.secondary)
			case .choose:
				Text(.localized("Choose where Apple should send the code."))
					.font(.footnote)
					.foregroundStyle(.secondary)
			}

			if let error = challenge.lastError {
				Text(error)
					.font(.footnote)
					.foregroundStyle(.red)
			}

			TextField(.localized("Six-Digit Code"), text: $_code)
				.keyboardType(.numberPad)
				.textContentType(.oneTimeCode)

			Button {
				_submitCode()
			} label: {
				Label(.localized("Send Code"), systemImage: "checkmark.circle")
			}
			.disabled(_code.isEmpty || _isBusy)

			if !challenge.numbers.isEmpty {
				Menu {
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
				} label: {
					Label(.localized("Other Code Options"), systemImage: "ellipsis.circle")
				}
			}
		}
	}
}

// MARK: - Account

extension AppleIDSigningView {
	@ViewBuilder
	private var _accountSection: some View {
		NBSection(.localized("Signed In")) {
			LabeledContent(.localized("Apple ID")) {
				Text(_manager.appleID ?? .localized("Unknown"))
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
		NBSection(.localized("Device")) {
			TextField(.localized("Device UDID"), text: $_udid)
				.font(.system(.footnote, design: .monospaced))
				.textInputAutocapitalization(.characters)
				.autocorrectionDisabled()
				.onChange(of: _udid) { value in
					_manager.setDeviceUDID(value)
				}
		} footer: {
			Text(.localized("Apple puts this device's UDID in the provisioning profile. It is read from Portal's own profile when it can be."))
		}
	}

	@ViewBuilder
	private var _certificateSection: some View {
		NBSection(.localized("Certificate")) {
			if let certificate = _manager.certificate {
				CertificatesCellView(cert: certificate)

				Button {
					_run { try await _manager.createCertificate() }
				} label: {
					Label(.localized("Make a New Certificate"), systemImage: "arrow.clockwise")
				}
				.disabled(_isBusy)
			} else {
				Button {
					_run { try await _manager.createCertificate() }
				} label: {
					Label(.localized("Create Certificate"), systemImage: "checkmark.seal")
				}
				.disabled(_isBusy)

				if _isBusy {
					HStack(spacing: 8) {
						ProgressView()
						Text(.localized("Asking Apple for a certificate…"))
							.font(.footnote)
							.foregroundStyle(.secondary)
					}
				}
			}
		} footer: {
			Text(.localized("A free Apple ID can have two certificates. If Apple says the limit is reached, revoke one on the Apple Developer website first."))
		}
	}

	@ViewBuilder
	private var _signOutSection: some View {
		Section {
			Button(.localized("Sign Out"), systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
				_manager.signOut()
				_password = ""
				_code = ""
			}
		}
	}
}

// MARK: - Actions

extension AppleIDSigningView {
	private func _signIn() {
		_run {
			_ = try await _manager.signIn(appleID: _email, password: _password)
			_password = ""
		}
	}

	private func _submitCode() {
		_run {
			try await _manager.submit(code: _code)
			_code = ""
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
					title: .localized("Apple ID Signing"),
					message: error.localizedDescription
				)
			}
		}
	}
}
