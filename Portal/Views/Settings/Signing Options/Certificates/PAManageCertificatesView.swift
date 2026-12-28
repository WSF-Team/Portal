//
//  PAManageCertificatesView.swift
//  Portal
//
//  Manage Certificates: lists the development certificates Apple returns for
//  the selected developer team, lets the user inspect one, revoke it with
//  confirmation, and import a signing identity.
//

import SwiftUI
import NimbleViews

// MARK: - Formatting helpers

enum PACertificateFormat {
	static func date(_ date: Date?) -> String {
		guard let date else { return String.localized("Unknown") }
		return date.formatted(date: .abbreviated, time: .shortened)
	}

	static func remaining(_ interval: TimeInterval?, now: Date = Date()) -> String {
		guard let interval else { return String.localized("Unknown") }
		if interval <= 0 { return String.localized("Expired") }
		let formatter = DateComponentsFormatter()
		formatter.unitsStyle = .full
		formatter.maximumUnitCount = 2
		formatter.allowedUnits = interval >= 24 * 60 * 60 ? [.day, .hour] : [.hour, .minute]
		return formatter.string(from: interval) ?? String.localized("Less than a minute")
	}
}

// MARK: - Status badge

struct PACertificateStatusBadge: View {
	let status: PACertificateStatus

	private var color: Color {
		switch status {
		case .active: return .green
		case .expired: return .orange
		case .revoked: return .red
		case .inUse: return .accentColor
		case .privateKeyUnavailable: return .orange
		case .renewalRequired: return .yellow
		}
	}

	var body: some View {
		Label {
			Text(verbatim: status.title)
		} icon: {
			Image(systemName: status.systemImage)
		}
			.font(.caption2.weight(.semibold))
			.labelStyle(.titleAndIcon)
			.lineLimit(1)
			.fixedSize()
			.padding(.horizontal, 8)
			.padding(.vertical, 4)
			.foregroundStyle(color)
			.background(color.opacity(0.14), in: Capsule())
	}
}

// MARK: - Row

struct PACertificateRowView: View {
	let record: PACertificateRecord

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Text(record.certificate.displayName)
				.font(.headline)
				.lineLimit(1)
			Text(record.certificate.certificateTypeDisplayName)
				.font(.caption)
				.foregroundStyle(.secondary)
			if let expiration = record.expirationDate {
				Text(verbatim: .localized("Expires %@", arguments: PACertificateFormat.date(expiration)))
					.font(.caption)
					.foregroundStyle(.secondary)
			}
			ScrollView(.horizontal, showsIndicators: false) {
				HStack(spacing: 6) {
					ForEach(record.statusList, id: \.self) { status in
						PACertificateStatusBadge(status: status)
					}
				}
			}
		}
		.padding(.vertical, 2)
	}
}

// MARK: - Manage Certificates

struct PAManageCertificatesView: View {
	@Environment(\.dismiss) private var dismiss
	@StateObject private var _manager = PACertificateManager.shared
	@StateObject private var _signingManager = AppleAccountSigningManager.shared

	let showsCloseButton: Bool
	let recovery: PACertificateRecoveryContext?

	@State private var _isImporting = false
	@State private var _pendingRevocation: PACertificateRecord?
	@State private var _showRevokeConfirm = false
	@State private var _isRevoking = false
	@State private var _actionError: PACertificateError?
	@State private var _revokedMessage: String?
	@State private var _isRecovering = false

	init(showsCloseButton: Bool = false, recovery: PACertificateRecoveryContext? = nil) {
		self.showsCloseButton = showsCloseButton
		self.recovery = recovery
	}

	var body: some View {
		NBList(.localized("Manage Certificates")) {
			_teamSection
			if let error = _manager.lastError {
				_errorSection(error)
			}
			if let explanation = _manager.reuseExplanation {
				_explanationSection(explanation)
			}
			_certificatesSection
			_importSection
		}
		.toolbar {
			if showsCloseButton {
				NBToolbarButton(role: .close)
			}
			NBToolbarButton(
				systemImage: "arrow.clockwise",
				style: .icon,
				placement: .topBarTrailing,
				isDisabled: _manager.isLoading || _isRevoking
			) {
				Task { await _manager.refresh(force: true) }
			}
			NBToolbarButton(
				systemImage: "plus",
				style: .icon,
				placement: .topBarTrailing,
				isDisabled: !_signingManager.isSignedIn || _isRevoking
			) {
				_isImporting = true
			}
		}
		.refreshable {
			await _manager.refresh(force: true)
		}
		.task {
			if _manager.isSignedIn {
				await _manager.refresh(force: true)
			}
		}
		.sheet(isPresented: $_isImporting) {
			NBNavigationView(.localized("Import .p12"), displayMode: .inline) {
				PACertificateImportView()
			}
		}
		.confirmationDialog(
			.localized("Revoke Certificate?"),
			isPresented: $_showRevokeConfirm,
			titleVisibility: .visible
		) {
			Button(.localized("Revoke Certificate"), role: .destructive) {
				_revokePending()
			}
			Button(.localized("Cancel"), role: .cancel) {
				_pendingRevocation = nil
			}
		} message: {
			Text(.localized("Applications signed using this certificate may stop working and may need to be signed and installed again. This action cannot be undone."))
		}
		.alert(
			_actionError?.errorTitle ?? String.localized("Certificate Error"),
			isPresented: Binding(
				get: { _actionError != nil },
				set: { if !$0 { _actionError = nil } }
			)
		) {
			Button(.localized("OK"), role: .cancel) { _actionError = nil }
			if _actionError?.recoveryAction == .retry || _actionError?.recoveryAction == .waitAndRetry {
				Button(.localized("Retry")) {
					_actionError = nil
					Task { await _manager.refresh(force: true) }
				}
			}
		} message: {
			Text(_actionError?.errorDescription ?? "")
		}
		.alert(
			.localized("Certificate Revoked"),
			isPresented: Binding(
				get: { _revokedMessage != nil },
				set: { if !$0 { _revokedMessage = nil } }
			)
		) {
			Button(.localized("OK"), role: .cancel) { _revokedMessage = nil }
		} message: {
			Text(_revokedMessage ?? "")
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

extension PAManageCertificatesView {
	@ViewBuilder
	private var _teamSection: some View {
		NBSection(.localized("Developer Team"), systemName: "person.2") {
			LabeledContent(.localized("Apple Account")) {
				Text(_signingManager.appleAccount ?? .localized("Not Signed In"))
			}
			LabeledContent(.localized("Team")) {
				Text(_manager.selectedTeam?.name ?? _signingManager.teamName ?? .localized("Unknown"))
			}
			LabeledContent(.localized("Account Type")) {
				Text(_manager.capabilities?.accountType.displayName ?? .localized("Unknown"))
			}
		} footer: {
			if let note = _manager.capabilities?.limitationNote {
				Text(note)
			} else if recovery != nil {
				Text(.localized("Revoke a certificate to free space. Portal will retry the certificate request automatically."))
			} else {
				Text(.localized("Only development certificates for this team are shown. Portal never revokes a certificate from another team."))
			}
		}
	}

	@ViewBuilder
	private func _errorSection(_ error: PACertificateError) -> some View {
		NBSection(.localized("Apple Service"), systemName: "exclamationmark.triangle") {
			Label(error.errorTitle, systemImage: "exclamationmark.triangle.fill")
				.foregroundStyle(.orange)
			Text(error.errorDescription ?? "")
				.font(.footnote)
				.foregroundStyle(.secondary)
			Button(.localized("Retry")) {
				Task { await _manager.refresh(force: true) }
			}
		}
	}

	@ViewBuilder
	private func _explanationSection(_ explanation: String) -> some View {
		NBSection(.localized("Signing Identity"), systemName: "key.slash") {
			Text(explanation)
				.font(.footnote)
				.foregroundStyle(.secondary)
		}
	}

	@ViewBuilder
	private var _certificatesSection: some View {
		NBSection(
			.localized("Certificates"),
			secondary: _manager.records.isEmpty ? nil : "\(_manager.records.count)",
			systemName: "checkmark.seal"
		) {
			if _manager.isLoading && _manager.records.isEmpty {
				HStack(spacing: 8) {
					ProgressView()
					Text(.localized("Loading certificates from Apple…"))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			} else if _manager.records.isEmpty {
				if _manager.lastError == nil {
					Text(.localized("Apple did not return any development certificates for this team."))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			} else {
				ForEach(_manager.records) { record in
					NavigationLink {
						PACertificateDetailView(record: record, recovery: recovery)
					} label: {
						PACertificateRowView(record: record)
					}
					.swipeActions(edge: .trailing, allowsFullSwipe: false) {
						Button(role: .destructive) {
							_pendingRevocation = record
							_showRevokeConfirm = true
						} label: {
							Label(.localized("Revoke"), systemImage: "xmark.octagon")
						}
					}
					.contextMenu {
						Button(role: .destructive) {
							_pendingRevocation = record
							_showRevokeConfirm = true
						} label: {
							Label(.localized("Revoke Certificate…"), systemImage: "xmark.octagon")
						}
						Button {
							UIPasteboard.general.string = record.certificate.serialNumber
						} label: {
							Label(.localized("Copy Serial Number"), systemImage: "doc.on.doc")
						}
					}
				}
			}
		} footer: {
			Text(.localized("Certificates come from Apple's authenticated developer services. \"Private Key Unavailable\" means Portal has no matching private key on this device, so it cannot reuse that certificate."))
		}
	}

	@ViewBuilder
	private var _importSection: some View {
		NBSection(.localized("Signing Identity Import"), systemName: "square.and.arrow.down") {
			Button {
				_isImporting = true
			} label: {
				Label(.localized("Import .p12 Identity"), systemImage: "doc.badge.plus")
			}
			.disabled(!_signingManager.isSignedIn)
		} footer: {
			Text(.localized("Import an existing Apple Development identity from a password-protected .p12 file. Portal checks the certificate, private key, expiration date, and team before saving it."))
		}
	}
}

// MARK: - Actions

extension PAManageCertificatesView {
	private func _revokePending() {
		guard let record = _pendingRevocation else { return }
		_isRevoking = true

		Task {
			defer {
				_isRevoking = false
				_pendingRevocation = nil
			}
			do {
				let result = try await _manager.revoke(record)
				if let recovery {
					_isRecovering = true
					defer { _isRecovering = false }
					try await recovery.onCertificateRevoked(result.certificate)
				} else {
					_revokedMessage = result.localImpact.affectedApps.isEmpty
						? String.localized("The certificate was revoked on Apple's side.")
						: String.localized("The certificate was revoked on Apple's side. %d signed app(s) may need to be signed and installed again.", arguments: result.localImpact.affectedApps.count)
				}
			} catch let error as PACertificateError {
				_actionError = error
			} catch {
				_actionError = PACertificateErrorHandler.classify(error, operation: .revoke)
			}
		}
	}
}
