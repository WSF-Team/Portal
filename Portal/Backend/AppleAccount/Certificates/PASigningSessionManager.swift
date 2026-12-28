//
//  PASigningSessionManager.swift
//  Portal
//
//  Validates the Apple Account session before a certificate operation and
//  builds developer services that renew the token and save the new session.
//

import Foundation

@MainActor
final class PASigningSessionManager {
	static let shared = PASigningSessionManager(signingManager: .shared)

	private unowned let _signingManager: AppleAccountSigningManager

	init(signingManager: AppleAccountSigningManager) {
		self._signingManager = signingManager
	}

	func currentSession() throws -> AppleAccountAuthSession {
		guard let session = _signingManager.account?.session else {
			throw PACertificateError.authenticationExpired("")
		}
		return session
	}

	func selectedTeam() throws -> AppleAccountTeam {
		guard let account = _signingManager.account, account.session != nil else {
			throw PACertificateError.authenticationExpired("")
		}
		if let team = account.session?.teams.first(where: { $0.teamID == account.teamID }) {
			return team
		}
		guard !account.teamID.isEmpty else {
			throw PACertificateError.developerTeamUnavailable("")
		}
		return AppleAccountTeam(teamID: account.teamID, name: account.teamName, type: nil)
	}

	/// A developer service for `teamID`. Throws when there is no usable
	/// session; the service renews an expiring token on its own.
	func makeDeveloperService(teamID: String) throws -> AppleDeveloperService {
		guard let service = _signingManager.developerService() else {
			throw PACertificateError.authenticationExpired("")
		}
		service.teamID = teamID
		return service
	}

	/// Checks that the session is present and renews an expiring or expired
	/// developer token. Throws structured errors for an expired session or a
	/// required verification challenge.
	func validateSession() async throws {
		let session = try currentSession()
		if let expiry = session.tokenExpiry, expiry.timeIntervalSinceNow > 60 {
			return
		}
		do {
			try await _signingManager.refreshDeveloperSession()
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .refreshSession)
		}
	}
}
