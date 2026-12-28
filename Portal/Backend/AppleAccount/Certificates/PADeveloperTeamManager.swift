//
//  PADeveloperTeamManager.swift
//  Portal
//
//  Developer team discovery and account capability detection. Free Personal
//  Teams are a first-class type: their capabilities come from the team Apple
//  lists, and unsupported operations return a clear limitation.
//

import Foundation

enum PADeveloperTeamManager {
	/// The teams Apple listed for the signed-in session, with the selected one.
	static func teams(for session: AppleAccountAuthSession?) -> [AppleAccountTeam] {
		session?.teams ?? []
	}

	static func selectedTeam(for session: AppleAccountAuthSession?, teamID: String?) -> AppleAccountTeam? {
		guard let session else { return nil }
		let id = teamID ?? session.teamID
		return session.teams.first { $0.teamID == id }
	}

	static func capabilities(for team: AppleAccountTeam) -> PACertificateCapabilities {
		PACertificateCapabilities.make(for: team)
	}

	static func accountType(for team: AppleAccountTeam) -> PACertificateAccountType {
		PACertificateAccountType.resolve(team: team)
	}

	/// Apple's Personal Team is the free team type. Portal does not treat any
	/// other team type as free.
	static func isPersonalTeam(_ team: AppleAccountTeam) -> Bool {
		accountType(for: team).isPersonalTeam
	}

	/// A message for an operation Apple refused for this kind of team. It
	/// states Apple's limitation and an action the user can take inside Portal.
	static func limitationMessage(for team: AppleAccountTeam, operation: String, appleMessage: String) -> String {
		let sanitized = PACertificateErrorHandler.sanitize(appleMessage)
		let alternative: String
		if isPersonalTeam(team) {
			alternative = String.localized("This is a free Personal Team, so Apple does not offer that operation here. You can still list, create, and revoke development certificates in Portal.")
		} else {
			alternative = String.localized("Manage the certificate in Portal, or use a team with the needed membership.")
		}
		if sanitized.isEmpty {
			return String.localized("%@ is not supported for this developer team. %@", arguments: operation, alternative)
		}
		return String.localized("%@ is not supported for this developer team. Apple said: %@. %@", arguments: operation, sanitized, alternative)
	}
}
