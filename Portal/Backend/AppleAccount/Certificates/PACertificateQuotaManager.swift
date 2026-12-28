//
//  PACertificateQuotaManager.swift
//  Portal
//
//  Remembers when Apple answered with its certificate limit and which
//  inventory that answer was for. Automatic flows use this to avoid sending
//  certificate requests again and again. Portal never assumes a limit; Apple's
//  own answer is the only source.
//

import Foundation

actor PACertificateQuotaManager {
	private let _diagnostics: PACertificateDiagnostics
	private let _cooldown: TimeInterval

	private var _lastError: (date: Date, code: String?, fingerprint: String, teamID: String)?

	init(diagnostics: PACertificateDiagnostics = .shared, cooldown: TimeInterval = 15 * 60) {
		self._diagnostics = diagnostics
		self._cooldown = cooldown

		let state = diagnostics.snapshot()
		if let date = state.lastQuotaErrorAt,
		   let fingerprint = state.lastQuotaFingerprint,
		   let teamID = state.lastQuotaTeamID {
			self._lastError = (date, state.lastQuotaErrorCode, fingerprint, teamID)
		}
	}

	/// A stable fingerprint of the team's certificate list. A changed list
	/// means the user or Apple changed something, so a new attempt is allowed.
	nonisolated func fingerprint(of inventory: [PADeveloperCertificate]) -> String {
		inventory
			.map { "\($0.serialNumber)|\($0.status ?? "")" }
			.sorted()
			.joined(separator: ",")
	}

	func recordQuotaError(
		code: String?,
		teamID: String,
		inventory: [PADeveloperCertificate],
		at date: Date = Date()
	) {
		let print = fingerprint(of: inventory)
		_lastError = (date, code, print, teamID)
		_diagnostics.recordQuotaError(
			code: code,
			message: PACertificateError.quotaMessage,
			teamID: teamID,
			fingerprint: print,
			at: date
		)
	}

	/// True when Apple already refused a creation for this team, not long ago,
	/// and the certificate list has not changed since.
	func isBlocked(teamID: String, inventory: [PADeveloperCertificate], now: Date = Date()) -> Bool {
		guard let last = _lastError, last.teamID == teamID else { return false }
		guard now.timeIntervalSince(last.date) < _cooldown else { return false }
		return last.fingerprint == fingerprint(of: inventory)
	}

	func lastQuotaError(teamID: String) -> (date: Date, code: String?)? {
		guard let last = _lastError, last.teamID == teamID else { return nil }
		return (last.date, last.code)
	}

	func clear(teamID: String) {
		if _lastError?.teamID == teamID {
			_lastError = nil
		}
	}
}
