//
//  PACertificateRevocationManager.swift
//  Portal
//
//  Revokes one development certificate for the selected team: checks the
//  session, confirms the certificate belongs to that team, sends one
//  revocation request, and confirms the result with Apple before local state
//  changes. Local certificate deletion is never treated as revocation.
//

import Foundation

struct PARemoteRevocationLocalImpact: Sendable, Equatable {
	var markedIdentityUUID: String?
	var affectedApps: [PASignedAppReference]
	var wasCurrentCertificate: Bool

	static let empty = PARemoteRevocationLocalImpact(markedIdentityUUID: nil, affectedApps: [], wasCurrentCertificate: false)
}

struct PARevocationResult: Sendable {
	var certificate: PADeveloperCertificate
	var confirmedAt: Date
	var localImpact: PARemoteRevocationLocalImpact
	var alreadyRevoked: Bool
}

actor PACertificateRevocationManager {
	typealias SessionValidator = @Sendable () async throws -> Void
	typealias LocalHandler = @Sendable (PADeveloperCertificate) async -> PARemoteRevocationLocalImpact

	private let _service: PACertificateService
	private let _diagnostics: PACertificateDiagnostics
	private let _validateSession: SessionValidator
	private let _localHandler: LocalHandler

	init(
		service: PACertificateService,
		diagnostics: PACertificateDiagnostics = .shared,
		validateSession: @escaping SessionValidator,
		localHandler: @escaping LocalHandler
	) {
		self._service = service
		self._diagnostics = diagnostics
		self._validateSession = validateSession
		self._localHandler = localHandler
	}

	func revoke(
		certificate: PADeveloperCertificate,
		team: AppleAccountTeam,
		now: Date = Date()
	) async throws -> PARevocationResult {
		// 1. Validate the authenticated session.
		do {
			try await _validateSession()
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .revoke)
			_record(mapped, outcome: String.localized("Blocked: session not valid"))
			throw mapped
		}

		// 2. Verify the certificate belongs to the selected team using a fresh list.
		let inventory: [PADeveloperCertificate]
		do {
			inventory = try await _service.inventory(teamID: team.teamID, forceRefresh: true)
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .list)
			_record(mapped, outcome: String.localized("Blocked: inventory unavailable"))
			throw mapped
		}

		guard certificate.teamID == team.teamID, let match = inventory.first(where: { Self.matches($0, certificate) }) else {
			let error = PACertificateError.invalidSigningIdentity(
				.localized("This certificate does not belong to the selected developer team (%@), so Portal did not revoke it.", arguments: team.name)
			)
			_record(error, outcome: String.localized("Blocked: certificate not in selected team"))
			throw error
		}

		// Apple may already show the certificate as revoked. Confirm and update
		// local records without sending another revocation request.
		if match.isServerRevoked {
			let impact = await _localHandler(match)
			_diagnostics.recordRevocation(outcome: String.localized("Already revoked"), code: nil, detail: nil)
			return PARevocationResult(certificate: match, confirmedAt: now, localImpact: impact, alreadyRevoked: true)
		}

		// 3. Submit exactly one revocation request.
		do {
			try await _service.revokeCertificate(serialNumber: match.serialNumber, teamID: team.teamID)
		} catch let error as PACertificateError where !error.isAuthenticationError {
			// 7252/not found can mean the certificate is already gone; check.
			if case .certificateRevoked = error {
				return try await _confirmAndUpdate(certificate: match, team: team, treatMissingAsRevoked: true, now: now)
			}
			_record(error, outcome: String.localized("Revocation request failed"))
			throw error
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .revoke)
			_record(mapped, outcome: String.localized("Revocation request failed"))
			throw mapped
		}

		// 4. Confirm with Apple that the certificate is no longer active.
		return try await _confirmAndUpdate(certificate: match, team: team, treatMissingAsRevoked: false, now: now)
	}

	private func _confirmAndUpdate(
		certificate: PADeveloperCertificate,
		team: AppleAccountTeam,
		treatMissingAsRevoked: Bool,
		now: Date
	) async throws -> PARevocationResult {
		let after: [PADeveloperCertificate]
		do {
			after = try await _service.inventory(teamID: team.teamID, forceRefresh: true)
		} catch {
			let error = PACertificateError.certificateRevocationFailed(
				code: nil,
				message: .localized("Portal sent the revocation request, but could not confirm the result with Apple. Refresh the certificate list to check the certificate before trying again.")
			)
			_diagnostics.recordRevocation(outcome: String.localized("Sent; confirmation failed"), code: PACertificateErrorHandler.classify(error, operation: .list).sanitizedCode, detail: nil)
			throw error
		}

		let stillListed = after.first(where: { Self.matches($0, certificate) })
		if let stillListed, !stillListed.isServerRevoked {
			let error = PACertificateError.certificateRevocationFailed(
				code: nil,
				message: .localized("Apple did not confirm that the certificate was revoked. Refresh the list and try again.")
			)
			_record(error, outcome: String.localized("Not confirmed"))
			throw error
		}
		if stillListed == nil && !treatMissingAsRevoked {
			// Apple removed it from the list after our request; that confirms
			// revocation on Apple's side.
		}

		// 5. Update local signing identity records only after confirmation.
		let impact = await _localHandler(certificate)
		_diagnostics.recordRevocation(
			outcome: String.localized("Revoked"),
			code: nil,
			detail: impact.affectedApps.isEmpty
				? nil
				: String.localized("%d signed app(s) marked as affected", arguments: impact.affectedApps.count)
		)
		return PARevocationResult(certificate: certificate, confirmedAt: now, localImpact: impact, alreadyRevoked: false)
	}

	private func _record(_ error: PACertificateError, outcome: String) {
		_diagnostics.recordRevocation(outcome: outcome, code: error.sanitizedCode, detail: error.errorDescription)
	}

	nonisolated static func matches(_ lhs: PADeveloperCertificate, _ rhs: PADeveloperCertificate) -> Bool {
		if !lhs.certificateID.isEmpty, !rhs.certificateID.isEmpty, lhs.certificateID == rhs.certificateID {
			return true
		}
		if !lhs.serialNumber.isEmpty, !rhs.serialNumber.isEmpty {
			return lhs.serialNumber.caseInsensitiveCompare(rhs.serialNumber) == .orderedSame
		}
		return false
	}
}
