//
//  PACertificateDetailView.swift
//  Portal
//
//  Details for one development certificate, including the destructive Revoke
//  Certificate action and the .p12 export sheet.
//

import SwiftUI
import NimbleViews

struct PACertificateDetailView: View {
	@Environment(\.dismiss) private var dismiss
	@StateObject private var _manager = PACertificateManager.shared

	let record: PACertificateRecord
	let recovery: PACertificateRecoveryContext?

	@State private var _showRevokeConfirm = false
	@State private var _showExport = false
	@State private var _isRevoking = false
	@State private var _isRecovering = false
	@State private var _actionError: PACertificateError?
	@State private var _revocationResult: PARevocationResult?
	@State private var _showRevokedAlert = false

	init(record: PACertificateRecord, recovery: PACertificateRecoveryContext? = nil) {
		self.record = record
		self.recovery = recovery
	}

	var body: some View {
		NBList(record.certificate.displayName) {
			_headerSection
			_detailsSection
			_keySection
			_usageSection
			_signedAppsSection
			_automaticRevocationSection
			_actionsSection
		}
		.navigationTitle(record.certificate.displayName)
		.navigationBarTitleDisplayMode(.inline)
		.confirmationDialog(
			.localized("Revoke Certificate?"),
			isPresented: $_showRevokeConfirm,
			titleVisibility: .visible
		) {
			Button(.localized("Revoke Certificate"), role: .destructive) {
				_revoke()
			}
			Button(.localized("Cancel"), role: .cancel) {}
		} message: {
			Text(.localized("Applications signed using this certificate may stop working and may need to be signed and installed again. This action cannot be undone."))
		}
		.sheet(isPresented: $_showExport) {
			NBNavigationView(.localized("Export .p12"), displayMode: .inline) {
				PACertificateExportView(record: record)
			}
		}
		.alert(
			_actionError?.errorTitle ?? String.localized("Certificate Error"),
			isPresented: Binding(
				get: { _actionError != nil },
				set: { if !$0 { _actionError = nil } }
			)
		) {
			Button(.localized("OK"), role: .cancel) { _actionError = nil }
			if _actionError?.isQuotaError == true || _actionError?.recoveryAction == .manageCertificates {
				Button(.localized("Manage Certificates")) {
					_actionError = nil
					dismiss()
				}
			}
		} message: {
			Text(_actionError?.errorDescription ?? "")
		}
		.alert(.localized("Certificate Revoked"), isPresented: $_showRevokedAlert) {
			Button(.localized("OK"), role: .cancel) {
				dismiss()
			}
		} message: {
			Text(_revocationMessage)
		}
		.overlay {
			if _isRevoking || _isRecovering {
				VStack(spacing: 10) {
					ProgressView()
					Text(_isRecovering ? .localized("Retrying certificate creation…") : .localized("Revoking certificate…"))
						.font(.footnote)
				}
				.padding(20)
				.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
			}
		}
	}
}

// MARK: - Sections

extension PACertificateDetailView {
	@ViewBuilder
	private var _headerSection: some View {
		Section {
			ScrollView(.horizontal, showsIndicators: false) {
				HStack(spacing: 6) {
					ForEach(record.statusList, id: \.self) { status in
						PACertificateStatusBadge(status: status)
					}
				}
				.padding(.vertical, 4)
			}
			.frame(maxWidth: .infinity, alignment: .leading)
		}
	}

	@ViewBuilder
	private var _detailsSection: some View {
		NBSection(.localized("Certificate"), systemName: "checkmark.seal") {
			_info(.localized("Name"), record.certificate.displayName)
			_info(.localized("Type"), record.certificate.certificateTypeDisplayName)
			_info(.localized("Serial Number"), record.certificate.serialNumber.isEmpty ? .localized("Unknown") : record.certificate.serialNumber)
			_info(.localized("Created"), PACertificateFormat.date(record.creationDate))
			_info(.localized("Expires"), PACertificateFormat.date(record.expirationDate))
			_info(.localized("Remaining Validity"), PACertificateFormat.remaining(record.remainingValidity()))
			_info(.localized("Developer Team"), record.teamName ?? record.certificate.teamID)
			_info(.localized("Team ID"), record.certificate.teamID)
			if let machine = record.certificate.machineName, !machine.isEmpty {
				_info(.localized("Machine"), machine)
			}
		}
	}

	@ViewBuilder
	private var _keySection: some View {
		NBSection(.localized("Local Signing Identity"), systemName: record.hasLocalPrivateKey ? "key.fill" : "key.slash") {
			LabeledContent(.localized("Private Key")) {
				Text(record.hasLocalPrivateKey ? .localized("Available") : .localized("Unavailable"))
					.foregroundStyle(record.hasLocalPrivateKey ? .green : .orange)
			}
			if let identity = record.localIdentity {
				LabeledContent(.localized("Local Identity")) {
					Text(identity.nickname ?? identity.certificateUUID)
				}
				LabeledContent(.localized("Key Pair Valid")) {
					Text(identity.isValidKeyPair ? .localized("Yes") : .localized("No"))
				}
				if let profileExpiration = identity.profileExpiration {
					LabeledContent(.localized("Profile Expires")) {
						Text(PACertificateFormat.date(profileExpiration))
					}
				}
			}
		} footer: {
			if record.hasLocalPrivateKey {
				Text(.localized("Portal has the private key for this certificate and can reuse this signing identity."))
			} else {
				Text(.localized("Portal does not have a usable private key for this certificate, so it cannot reuse it. Portal cannot recover, recreate, or fabricate a missing private key. Import the signing identity with its .p12 file, or revoke this certificate to free space."))
			}
		}
	}

	@ViewBuilder
	private var _usageSection: some View {
		NBSection(.localized("Portal Usage"), systemName: "app.badge") {
			LabeledContent(.localized("Used by Portal")) {
				Text(record.isCurrentlyUsed ? .localized("Currently in Use") : .localized("Not in Use"))
					.foregroundStyle(record.isCurrentlyUsed ? Color.accentColor : Color.secondary)
			}
			LabeledContent(.localized("Signed Applications")) {
				Text("\(record.signedApps.count)")
			}
		}
	}

	@ViewBuilder
	private var _signedAppsSection: some View {
		if !record.signedApps.isEmpty {
			NBSection(.localized("Apps Signed With This Certificate"), systemName: "square.stack.3d.up") {
				ForEach(record.signedApps, id: \.uuid) { app in
					VStack(alignment: .leading, spacing: 2) {
						Text(app.name)
						Text(app.identifier)
							.font(.caption)
							.foregroundStyle(.secondary)
					}
				}
			} footer: {
				Text(.localized("If this certificate is revoked, these applications may stop working and may need to be signed and installed again."))
			}
		}
	}

	@ViewBuilder
	private var _automaticRevocationSection: some View {
		if let identity = record.localIdentity, identity.isUsable, !record.isCurrentlyUsed {
			NBSection(.localized("Automatic Renewal"), systemName: "arrow.triangle.2.circlepath") {
				Toggle(
					.localized("Allow Automatic Renewal to Revoke"),
					isOn: Binding(
						get: { _manager.isAutomaticRevocationAuthorized(localIdentityUUID: identity.certificateUUID) },
						set: { _manager.setAutomaticRevocationAuthorized($0, localIdentityUUID: identity.certificateUUID) }
					)
				)
			} footer: {
				Text(.localized("When Apple reports the certificate limit during automatic renewal, Portal may revoke this specific certificate only, after you turn this on. Other certificates are never revoked automatically."))
			}
		}
	}

	@ViewBuilder
	private var _actionsSection: some View {
		NBSection(.localized("Actions"), systemName: "ellipsis.circle") {
			if record.hasLocalPrivateKey {
				Button {
					_showExport = true
				} label: {
					Label(.localized("Export .p12 Identity"), systemImage: "square.and.arrow.up")
				}
				.disabled(_isRevoking || _isRecovering)
			}
			Button(role: .destructive) {
				_showRevokeConfirm = true
			} label: {
				Label(.localized("Revoke Certificate"), systemImage: "xmark.octagon")
			}
			.disabled(_isRevoking || _isRecovering)
		} footer: {
			Text(.localized("Revoking a certificate removes it on Apple's servers for this developer team. Deleting a local certificate is not the same as revoking it."))
		}
	}

	@ViewBuilder
	private func _info(_ title: String, _ value: String) -> some View {
		LabeledContent(title) {
			Text(value)
				.multilineTextAlignment(.trailing)
		}
		.copyableText(value)
	}
}

// MARK: - Actions

extension PACertificateDetailView {
	private var _revocationMessage: String {
		guard let result = _revocationResult else {
			return String.localized("The certificate was revoked on Apple's side.")
		}
		if result.localImpact.affectedApps.isEmpty {
			return String.localized("The certificate was revoked on Apple's side.")
		}
		let names = result.localImpact.affectedApps.map(\.name).joined(separator: ", ")
		return String.localized("The certificate was revoked on Apple's side. These signed applications may need to be signed and installed again: %@", arguments: names)
	}

	private func _revoke() {
		_isRevoking = true
		Task {
			defer { _isRevoking = false }
			do {
				let result = try await _manager.revoke(record)
				_revocationResult = result
				if let recovery {
					_isRecovering = true
					defer { _isRecovering = false }
					try await recovery.onCertificateRevoked(result.certificate)
					dismiss()
				} else {
					_showRevokedAlert = true
				}
			} catch let error as PACertificateError {
				_actionError = error
			} catch {
				_actionError = PACertificateErrorHandler.classify(error, operation: .revoke)
			}
		}
	}
}

// MARK: - Export

struct PACertificateExportView: View {
	@Environment(\.dismiss) private var dismiss
	@StateObject private var _manager = PACertificateManager.shared

	let record: PACertificateRecord

	@State private var _password = ""
	@State private var _confirmPassword = ""
	@State private var _isExporting = false
	@State private var _error: PACertificateError?

	private var _canExport: Bool {
		_password.count >= 8 && _password == _confirmPassword && !_isExporting
	}

	var body: some View {
		Form {
			NBSection(.localized("Export Password"), systemName: "lock") {
				SecureField(.localized("Password"), text: $_password)
					.textContentType(.newPassword)
				SecureField(.localized("Confirm Password"), text: $_confirmPassword)
					.textContentType(.newPassword)
				if !_password.isEmpty && _password.count < 8 {
					Text(.localized("Use at least 8 characters."))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
				if !_confirmPassword.isEmpty && _password != _confirmPassword {
					Text(.localized("The passwords do not match."))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			} footer: {
				Text(.localized("The exported .p12 file is locked with this password. Portal does not export your Apple Account password, session, or tokens."))
			}

			Section {
				Button {
					_export()
				} label: {
					Label(_isExporting ? .localized("Exporting…") : .localized("Export and Share .p12"), systemImage: "square.and.arrow.up")
				}
				.disabled(!_canExport)
			} footer: {
				Text(verbatim: .localized("The export contains only the certificate and its private key for %@.", arguments: record.certificate.displayName))
			}
		}
		.navigationTitle(.localized("Export .p12"))
		.toolbar {
			NBToolbarButton(role: .close)
		}
		.alert(
			_error?.errorTitle ?? String.localized("Export Failed"),
			isPresented: Binding(
				get: { _error != nil },
				set: { if !$0 { _error = nil } }
			)
		) {
			Button(.localized("OK"), role: .cancel) { _error = nil }
		} message: {
			Text(_error?.errorDescription ?? "")
		}
	}
}

extension PACertificateExportView {
	private func _export() {
		guard _canExport else { return }
		_isExporting = true
		let password = _password
		Task {
			defer { _isExporting = false }
			do {
				let url = try await _manager.exportIdentity(for: record, password: password)
				_password = ""
				_confirmPassword = ""
				_share(url)
			} catch let error as PACertificateError {
				_error = error
			} catch {
				_error = PACertificateError.exportFailed(error.localizedDescription)
			}
		}
	}

	private func _share(_ url: URL) {
		guard let presenter = UIApplication.topViewController() else {
			_manager.cleanupExport(at: url)
			_error = PACertificateError.exportFailed(.localized("Portal could not open the share sheet."))
			return
		}
		let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
		controller.popoverPresentationController?.sourceView = presenter.view
		controller.popoverPresentationController?.sourceRect = CGRect(
			x: presenter.view.bounds.midX,
			y: presenter.view.bounds.midY,
			width: 0,
			height: 0
		)
		controller.completionWithItemsHandler = { _, _, _, _ in
			Task { @MainActor in
				_manager.cleanupExport(at: url)
			}
		}
		presenter.present(controller, animated: true)
	}
}
