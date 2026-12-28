//
//  PACertificateDiagnosticsView.swift
//  Portal
//
//  Certificate diagnostics for the selected Apple Account team, with a
//  Copy Diagnostics action that copies a sanitized report.
//

import SwiftUI
import NimbleViews

struct PACertificateDiagnosticsView: View {
	@StateObject private var _manager = PACertificateManager.shared

	@State private var _snapshot: PACertificateDiagnosticsSnapshot?
	@State private var _copied = false

	var body: some View {
		NBList(.localized("Certificate Diagnostics")) {
			if let snapshot = _snapshot {
				_teamSection(snapshot)
				_sessionSection(snapshot)
				_inventorySection(snapshot)
				_identitiesSection(snapshot)
				_profilesSection(snapshot)
				_historySection(snapshot)
				_quotaSection(snapshot)
				_copySection(snapshot)
			} else {
				HStack(spacing: 8) {
					ProgressView()
					Text(.localized("Collecting diagnostics…"))
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
			}
		}
		.task {
			await _load()
		}
		.refreshable {
			await _load()
		}
		.toolbar {
			NBToolbarButton(systemImage: "arrow.clockwise", style: .icon, placement: .topBarTrailing) {
				Task { await _load() }
			}
		}
	}
}

extension PACertificateDiagnosticsView {
	private func _load() async {
		if _manager.isSignedIn {
			await _manager.refresh(force: false)
		}
		_snapshot = await _manager.makeDiagnosticsSnapshot()
	}

	@ViewBuilder
	private func _teamSection(_ snapshot: PACertificateDiagnosticsSnapshot) -> some View {
		NBSection(.localized("Developer Team"), systemName: "person.2") {
			LabeledContent(.localized("Selected Team")) {
				Text(snapshot.teamName ?? .localized("None"))
			}
			LabeledContent(.localized("Team ID")) {
				Text(snapshot.teamID ?? .localized("None"))
			}
			LabeledContent(.localized("Account Type")) {
				Text(snapshot.accountType.displayName)
			}
		}
	}

	@ViewBuilder
	private func _sessionSection(_ snapshot: PACertificateDiagnosticsSnapshot) -> some View {
		NBSection(.localized("Authentication Session"), systemName: "person.badge.key") {
			LabeledContent(.localized("Status")) {
				Text(snapshot.sessionStatus)
					.multilineTextAlignment(.trailing)
			}
			LabeledContent(.localized("Token Expiry")) {
				Text(PACertificateFormat.date(snapshot.sessionExpiry))
			}
		}
	}

	@ViewBuilder
	private func _inventorySection(_ snapshot: PACertificateDiagnosticsSnapshot) -> some View {
		NBSection(.localized("Certificate Inventory"), systemName: "checkmark.seal") {
			LabeledContent(.localized("Last Refresh")) {
				Text(PACertificateFormat.date(snapshot.lastInventoryRefresh))
			}
			LabeledContent(.localized("Certificates From Apple")) {
				Text("\(snapshot.inventoryCount)")
			}
		}
	}

	@ViewBuilder
	private func _identitiesSection(_ snapshot: PACertificateDiagnosticsSnapshot) -> some View {
		NBSection(.localized("Signing Identities"), systemName: "key") {
			if snapshot.identities.isEmpty {
				Text(.localized("No signing identities are stored on this device."))
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
			ForEach(snapshot.identities, id: \.uuid) { identity in
				VStack(alignment: .leading, spacing: 4) {
					Text(identity.name)
						.font(.subheadline.weight(.semibold))
					Text(verbatim: .localized("Private key: %@", arguments: identity.hasPrivateKey ? String.localized("Available") : String.localized("Unavailable")))
						.font(.caption)
						.foregroundStyle(identity.hasPrivateKey ? Color.secondary : Color.orange)
					Text(verbatim: .localized("Key pair valid: %@ · Revoked: %@", arguments: identity.isValidKeyPair ? String.localized("Yes") : String.localized("No"), identity.isRevoked ? String.localized("Yes") : String.localized("No")))
						.font(.caption)
						.foregroundStyle(.secondary)
					Text(verbatim: .localized("Certificate expires: %@ · Profile expires: %@", arguments: PACertificateFormat.date(identity.certificateExpiration), PACertificateFormat.date(identity.profileExpiration)))
						.font(.caption)
						.foregroundStyle(.secondary)
				}
				.padding(.vertical, 2)
			}
		}
	}

	@ViewBuilder
	private func _profilesSection(_ snapshot: PACertificateDiagnosticsSnapshot) -> some View {
		NBSection(.localized("Provisioning Profiles"), systemName: "doc.text") {
			if snapshot.profiles.isEmpty {
				Text(.localized("No provisioning profiles are stored."))
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
			ForEach(Array(snapshot.profiles.enumerated()), id: \.offset) { _, profile in
				VStack(alignment: .leading, spacing: 2) {
					Text(profile.name)
						.font(.subheadline.weight(.semibold))
					Text(verbatim: .localized("Expires %@ · %@", arguments: PACertificateFormat.date(profile.expiration), profile.isValid ? String.localized("Valid") : String.localized("Expired")))
						.font(.caption)
						.foregroundStyle(profile.isValid ? Color.secondary : Color.orange)
				}
				.padding(.vertical, 2)
			}
		}
	}

	@ViewBuilder
	private func _historySection(_ snapshot: PACertificateDiagnosticsSnapshot) -> some View {
		NBSection(.localized("Recent Operations"), systemName: "clock.arrow.circlepath") {
			_eventRow(.localized("Last Certificate Creation"), snapshot.state.lastCreationAttempt)
			_eventRow(.localized("Last Renewal Attempt"), snapshot.state.lastRenewalAttempt)
			_eventRow(.localized("Last Revocation Result"), snapshot.state.lastRevocationResult)
			_eventRow(.localized("Last Apple Service Error"), snapshot.state.lastServiceError)
		}
	}

	@ViewBuilder
	private func _eventRow(_ title: String, _ event: PACertificateDiagnosticsState.Event?) -> some View {
		VStack(alignment: .leading, spacing: 2) {
			Text(title)
				.font(.subheadline.weight(.semibold))
			if let event {
				Text("\(PACertificateFormat.date(event.date)) · \(event.outcome)\(event.code.map { " · code \($0)" } ?? "")")
					.font(.caption)
					.foregroundStyle(.secondary)
				if let detail = event.detail, !detail.isEmpty {
					Text(detail)
						.font(.caption)
						.foregroundStyle(.secondary)
				}
			} else {
				Text(.localized("None"))
					.font(.caption)
					.foregroundStyle(.secondary)
			}
		}
		.padding(.vertical, 2)
	}

	@ViewBuilder
	private func _quotaSection(_ snapshot: PACertificateDiagnosticsSnapshot) -> some View {
		NBSection(.localized("Certificate Quota Error History"), systemName: "exclamationmark.triangle") {
			if snapshot.state.quotaErrorHistory.isEmpty {
				Text(.localized("Apple has not reported a certificate limit for this device."))
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
			ForEach(snapshot.state.quotaErrorHistory) { event in
				VStack(alignment: .leading, spacing: 2) {
					Text(event.date.formatted(date: .abbreviated, time: .shortened))
						.font(.caption)
					Text("\(event.outcome)\(event.code.map { " · code \($0)" } ?? "")")
						.font(.caption)
						.foregroundStyle(.secondary)
				}
				.padding(.vertical, 2)
			}
		}
	}

	@ViewBuilder
	private func _copySection(_ snapshot: PACertificateDiagnosticsSnapshot) -> some View {
		Section {
			Button {
				UIPasteboard.general.string = PACertificateDiagnosticsReport.make(from: snapshot)
				_copied = true
				DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
					_copied = false
				}
			} label: {
				Label(_copied ? .localized("Copied") : .localized("Copy Diagnostics"), systemImage: _copied ? "checkmark" : "doc.on.doc")
			}
		} footer: {
			Text(.localized("The copied report contains only certificate and session state. Credentials, private keys, authentication tokens, and request headers are never included."))
		}
	}
}
