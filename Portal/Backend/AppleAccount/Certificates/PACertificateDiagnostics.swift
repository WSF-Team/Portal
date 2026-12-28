//
//  PACertificateDiagnostics.swift
//  Portal
//
//  Certificate diagnostics history. Only sanitized outcomes, dates, and Apple
//  result codes are kept. Credentials, keys, tokens, and request headers are
//  never written here.
//

import Foundation

struct PACertificateDiagnosticsState: Codable, Sendable {
	struct Event: Codable, Hashable, Sendable, Identifiable {
		var id: UUID = UUID()
		var date: Date
		var outcome: String
		var code: String?
		var detail: String?
	}

	var lastInventoryRefresh: Date?
	var lastInventoryCount: Int?
	var lastInventoryTeamID: String?
	var lastCreationAttempt: Event?
	var lastRenewalAttempt: Event?
	var lastRevocationResult: Event?
	var lastServiceError: Event?
	var quotaErrorHistory: [Event] = []
	var lastQuotaErrorAt: Date?
	var lastQuotaErrorCode: String?
	var lastQuotaFingerprint: String?
	var lastQuotaTeamID: String?

	mutating func addQuotaEvent(_ event: Event) {
		quotaErrorHistory.append(event)
		if quotaErrorHistory.count > 20 {
			quotaErrorHistory.removeFirst(quotaErrorHistory.count - 20)
		}
	}
}

final class PACertificateDiagnostics: @unchecked Sendable {
	static let shared = PACertificateDiagnostics()

	private let _queue = DispatchQueue(label: "com.wsfteam.portal.certificate-diagnostics")
	private let _defaults: UserDefaults
	private let _key: String
	private var _state: PACertificateDiagnosticsState

	init(defaults: UserDefaults = .standard, key: String = "portal.appleAccount.certificateDiagnostics") {
		self._defaults = defaults
		self._key = key
		if let data = defaults.data(forKey: key),
		   let saved = try? JSONDecoder().decode(PACertificateDiagnosticsState.self, from: data) {
			self._state = saved
		} else {
			self._state = PACertificateDiagnosticsState()
		}
	}

	func snapshot() -> PACertificateDiagnosticsState {
		_queue.sync { _state }
	}

	func update(_ body: (inout PACertificateDiagnosticsState) -> Void) {
		_queue.sync {
			body(&_state)
			if let data = try? JSONEncoder().encode(_state) {
				_defaults.set(data, forKey: _key)
			}
		}
	}

	func reset() {
		update { $0 = PACertificateDiagnosticsState() }
	}

	// MARK: - Recording

	func recordInventoryRefresh(teamID: String?, count: Int) {
		update {
			$0.lastInventoryRefresh = Date()
			$0.lastInventoryCount = count
			$0.lastInventoryTeamID = teamID
		}
	}

	func recordCreation(outcome: String, code: String?, detail: String?) {
		let event = PACertificateDiagnosticsState.Event(
			date: Date(),
			outcome: outcome,
			code: code,
			detail: detail.map(PACertificateErrorHandler.sanitize)
		)
		update { $0.lastCreationAttempt = event }
	}

	func recordRenewal(outcome: String, code: String?, detail: String?) {
		let event = PACertificateDiagnosticsState.Event(
			date: Date(),
			outcome: outcome,
			code: code,
			detail: detail.map(PACertificateErrorHandler.sanitize)
		)
		update { $0.lastRenewalAttempt = event }
	}

	func recordRevocation(outcome: String, code: String?, detail: String?) {
		let event = PACertificateDiagnosticsState.Event(
			date: Date(),
			outcome: outcome,
			code: code,
			detail: detail.map(PACertificateErrorHandler.sanitize)
		)
		update { $0.lastRevocationResult = event }
	}

	func recordServiceError(code: String?, detail: String?) {
		let event = PACertificateDiagnosticsState.Event(
			date: Date(),
			outcome: String.localized("Apple service error"),
			code: code,
			detail: detail.map(PACertificateErrorHandler.sanitize)
		)
		update { $0.lastServiceError = event }
	}

	func recordQuotaError(code: String?, message: String, teamID: String, fingerprint: String, at date: Date = Date()) {
		let event = PACertificateDiagnosticsState.Event(
			date: date,
			outcome: String.localized("Certificate limit reached"),
			code: code,
			detail: message.isEmpty ? nil : PACertificateErrorHandler.sanitize(message)
		)
		update {
			$0.lastQuotaErrorAt = date
			$0.lastQuotaErrorCode = code
			$0.lastQuotaFingerprint = fingerprint
			$0.lastQuotaTeamID = teamID
			$0.addQuotaEvent(event)
		}
	}
}

// MARK: - Report

/// Live values shown by `PACertificateDiagnosticsView` and copied by its
/// Copy Diagnostics action. The report is built from an allowlist of fields.
struct PACertificateDiagnosticsSnapshot: Sendable {
	struct IdentityRow: Hashable, Sendable, Identifiable {
		var id: String { "\(teamID ?? ""):\(uuid)" }
		var name: String
		var uuid: String
		var teamID: String?
		var hasPrivateKey: Bool
		var isValidKeyPair: Bool
		var isRevoked: Bool
		var certificateExpiration: Date?
		var profileExpiration: Date?
	}

	struct ProfileRow: Hashable, Sendable {
		var name: String
		var expiration: Date?
		var isValid: Bool
	}

	var teamName: String?
	var teamID: String?
	var accountType: PACertificateAccountType
	var sessionStatus: String
	var sessionExpiry: Date?
	var lastInventoryRefresh: Date?
	var inventoryCount: Int
	var identities: [IdentityRow]
	var profiles: [ProfileRow]
	var state: PACertificateDiagnosticsState
}

enum PACertificateDiagnosticsReport {
	/// A sanitized plain-text report. It never includes credentials, keys,
	/// tokens, or request headers.
	static func make(from snapshot: PACertificateDiagnosticsSnapshot, generatedAt: Date = Date()) -> String {
		let formatter = ISO8601DateFormatter()
		func date(_ value: Date?) -> String {
			guard let value else { return "—" }
			return formatter.string(from: value)
		}
		func event(_ value: PACertificateDiagnosticsState.Event?) -> String {
			guard let value else { return "—" }
			var text = "\(date(value.date)) · \(PACertificateErrorHandler.sanitize(value.outcome))"
			if let code = value.code { text += " · code \(PACertificateErrorHandler.sanitize(code))" }
			if let detail = value.detail, !detail.isEmpty {
				text += " · \(PACertificateErrorHandler.sanitize(detail))"
			}
			return text
		}

		var lines: [String] = []
		lines.append("Portal Apple Account Certificate Diagnostics")
		lines.append("Generated: \(date(generatedAt))")
		lines.append("")
		lines.append("Selected team: \(snapshot.teamName ?? "—") (\(snapshot.teamID ?? "—"))")
		lines.append("Account type: \(snapshot.accountType.displayName)")
		lines.append("Authentication session: \(snapshot.sessionStatus)")
		lines.append("Session expiry: \(date(snapshot.sessionExpiry))")
		lines.append("Last inventory refresh: \(date(snapshot.lastInventoryRefresh))")
		lines.append("Certificates returned by Apple: \(snapshot.inventoryCount)")
		lines.append("")
		lines.append("Signing identities:")
		if snapshot.identities.isEmpty {
			lines.append("  — none")
		}
		for identity in snapshot.identities {
			lines.append("  - \(identity.name) [\(identity.uuid)]")
			lines.append("    team: \(identity.teamID ?? "—") · private key: \(identity.hasPrivateKey ? "available" : "unavailable") · key pair valid: \(identity.isValidKeyPair ? "yes" : "no") · revoked: \(identity.isRevoked ? "yes" : "no")")
			lines.append("    certificate expires: \(date(identity.certificateExpiration)) · profile expires: \(date(identity.profileExpiration))")
		}
		lines.append("")
		lines.append("Provisioning profiles:")
		if snapshot.profiles.isEmpty {
			lines.append("  — none")
		}
		for profile in snapshot.profiles {
			lines.append("  - \(profile.name): expires \(date(profile.expiration)) · \(profile.isValid ? "valid" : "expired or missing")")
		}
		lines.append("")
		lines.append("Last certificate creation attempt: \(event(snapshot.state.lastCreationAttempt))")
		lines.append("Last renewal attempt: \(event(snapshot.state.lastRenewalAttempt))")
		lines.append("Last revocation result: \(event(snapshot.state.lastRevocationResult))")
		lines.append("Last Apple service error: \(event(snapshot.state.lastServiceError))")
		lines.append("")
		lines.append("Certificate quota error history:")
		if snapshot.state.quotaErrorHistory.isEmpty {
			lines.append("  — none")
		}
		for quota in snapshot.state.quotaErrorHistory {
			lines.append("  - \(event(quota))")
		}
		return lines.joined(separator: "\n")
	}
}
