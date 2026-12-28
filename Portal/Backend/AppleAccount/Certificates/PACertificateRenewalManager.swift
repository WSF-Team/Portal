//
//  PACertificateRenewalManager.swift
//  Portal
//
//  Automatic certificate renewal. Certificate expiry and provisioning profile
//  expiry are evaluated separately. A profile is refreshed without making a
//  new certificate. A new certificate is only requested when no valid identity
//  can be reused, Apple's recent quota answer is respected, and the current
//  identity stays in place until its replacement exists.
//

import Foundation

enum PARenewalTrigger: String, Sendable {
	case launch
	case foreground
	case background
	case manual
}

struct PARenewalOutcome: Sendable {
	enum Kind: Sendable {
		case skipped(String)
		case upToDate
		case profileRefreshed(certificateUUID: String)
		case renewed(newCertificateUUID: String, previousCertificateUUID: String?)
		case quotaBlocked(PACertificateError)
		case failed(PACertificateError)
	}

	let kind: Kind
	let date: Date
}

/// The main-actor actions renewal needs. Keeping them in a struct lets tests
/// replace the store and Apple's service.
struct PARenewalActions: Sendable {
	var isSignedIn: @Sendable () async -> Bool
	var selectedTeam: @Sendable () async -> AppleAccountTeam?
	var currentCertificateUUID: @Sendable () async -> String?
	var loadLocalIdentities: @Sendable () async -> [PALocalSigningIdentity]
	var refreshProfile: @Sendable (_ certificateUUID: String, _ teamID: String) async throws -> Void
	var createReplacement: @Sendable (_ teamID: String) async throws -> String
	var revokeAuthorized: @Sendable (_ identity: PALocalSigningIdentity, _ team: AppleAccountTeam) async throws -> Void
	var adopt: @Sendable (_ certificateUUID: String) async -> Void
	var authorizedRevocationIdentity: @Sendable (_ teamID: String, _ currentCertificateUUID: String?) async -> PALocalSigningIdentity?
}

actor PACertificateRenewalManager {
	private struct InterruptionMarker: Codable {
		var teamID: String
		var previousCertificateUUID: String?
		var startedAt: Date
	}

	private let _service: PACertificateService
	private let _store: PACertificateStore
	private let _quota: PACertificateQuotaManager
	private let _diagnostics: PACertificateDiagnostics
	private let _defaults: UserDefaults
	private let _interruptionKey = "portal.appleAccount.renewalInProgress"

	private var _isRenewing = false

	init(
		service: PACertificateService,
		store: PACertificateStore,
		quota: PACertificateQuotaManager,
		diagnostics: PACertificateDiagnostics = .shared,
		defaults: UserDefaults = .standard
	) {
		self._service = service
		self._store = store
		self._quota = quota
		self._diagnostics = diagnostics
		self._defaults = defaults
	}

	var isRenewing: Bool {
		_isRenewing
	}

	/// Runs one renewal evaluation. Concurrent callers do not start a second
	/// operation; they get a `skipped` outcome.
	func performRenewal(
		trigger: PARenewalTrigger,
		actions: PARenewalActions,
		now: Date = Date()
	) async -> PARenewalOutcome {
		if _isRenewing {
			return PARenewalOutcome(kind: .skipped("already in progress"), date: now)
		}
		_isRenewing = true
		defer { _isRenewing = false }

		_reconcileInterruptedRenewal()

		guard await actions.isSignedIn() else {
			_record("skipped: not signed in", error: nil, trigger: trigger)
			return PARenewalOutcome(kind: .skipped("not signed in"), date: now)
		}
		guard let team = await actions.selectedTeam() else {
			let error = PACertificateError.developerTeamUnavailable("")
			_record("failed: team unavailable", error: error, trigger: trigger)
			return PARenewalOutcome(kind: .failed(error), date: now)
		}

		let currentUUID = await actions.currentCertificateUUID()
		let identities = await actions.loadLocalIdentities()

		// Reading Apple's list first also refreshes the identity store, so a
		// previous interrupted creation that was saved locally can be reused.
		let inventory: [PADeveloperCertificate]
		do {
			inventory = try await _service.inventory(teamID: team.teamID, forceRefresh: true)
		} catch {
			let error = PACertificateErrorHandler.classify(error, operation: .list)
			_record("failed: inventory", error: error, trigger: trigger)
			return PARenewalOutcome(kind: .failed(error), date: now)
		}

		let current = currentUUID.flatMap { uuid in identities.first { $0.certificateUUID == uuid } }

		// No current identity at all: establish one (reuse or create).
		guard let current, let currentUUID else {
			do {
				let newUUID = try await _ensureWithQuotaRecovery(team: team, inventory: inventory, currentUUID: nil, actions: actions, now: now)
				_record("created identity", error: nil, trigger: trigger)
				return PARenewalOutcome(kind: .renewed(newCertificateUUID: newUUID, previousCertificateUUID: nil), date: now)
			} catch let error as PACertificateError where error.isQuotaError {
				_record("quota reached", error: error, trigger: trigger)
				return PARenewalOutcome(kind: .quotaBlocked(error), date: now)
			} catch {
				let mapped = PACertificateErrorHandler.classify(error, operation: .create)
				_record("failed", error: mapped, trigger: trigger)
				return PARenewalOutcome(kind: .failed(mapped), date: now)
			}
		}

		let records = await _store.makeRecords(
			inventory: inventory,
			teamID: team.teamID,
			teamName: team.name,
			currentCertificateUUID: currentUUID,
			now: now
		)
		let currentRecord = records.first { $0.localIdentity?.certificateUUID == currentUUID }

		// Certificate expiry and profile expiry are independent.
		let certificateExpiry = currentRecord?.expirationDate ?? current.certificateExpiration
		let profileExpiry = currentRecord?.localIdentity?.profileExpiration ?? current.profileExpiration
		let threshold = now.addingTimeInterval(PACertificateIdentityResolver.renewalWindow)

		if let certificateExpiry, certificateExpiry > threshold {
			if profileExpiry == nil || profileExpiry! <= threshold {
				do {
					try await actions.refreshProfile(currentUUID, team.teamID)
					_record("profile refreshed (certificate still valid)", error: nil, trigger: trigger)
					return PARenewalOutcome(kind: .profileRefreshed(certificateUUID: currentUUID), date: now)
				} catch {
					let mapped = PACertificateErrorHandler.classify(error, operation: .profile)
					_record("failed: profile refresh", error: mapped, trigger: trigger)
					return PARenewalOutcome(kind: .failed(mapped), date: now)
				}
			}
			_record("up to date", error: nil, trigger: trigger)
			return PARenewalOutcome(kind: .upToDate, date: now)
		}

		// The certificate is expired, expiring, or its expiration is unknown.
		// Reuse another identity with enough life before creating anything.
		let resolution = await _store.resolution(
			inventory: inventory,
			teamID: team.teamID,
			teamName: team.name,
			currentCertificateUUID: currentUUID,
			minimumRemainingValidity: PACertificateIdentityResolver.renewalWindow,
			now: now
		)
		if case .reusable(_, let identity) = resolution, identity.certificateUUID != currentUUID {
			await actions.adopt(identity.certificateUUID)
			_record("reused existing identity", error: nil, trigger: trigger)
			return PARenewalOutcome(kind: .renewed(newCertificateUUID: identity.certificateUUID, previousCertificateUUID: currentUUID), date: now)
		}

		// Do not send another creation request when Apple already said the
		// limit was reached and the certificate list has not changed.
		if await _quota.isBlocked(teamID: team.teamID, inventory: inventory, now: now) {
			let code = await _quota.lastQuotaError(teamID: team.teamID)?.code
			let error = PACertificateError.quotaReached(code: code, message: PACertificateError.quotaMessage)
			_record("quota blocked (recent Apple answer)", error: error, trigger: trigger)
			return PARenewalOutcome(kind: .quotaBlocked(error), date: now)
		}

		do {
			let newUUID = try await _ensureWithQuotaRecovery(team: team, inventory: inventory, currentUUID: currentUUID, actions: actions, now: now)
			_record("renewed", error: nil, trigger: trigger)
			return PARenewalOutcome(kind: .renewed(newCertificateUUID: newUUID, previousCertificateUUID: currentUUID), date: now)
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .create)
			if mapped.isQuotaError {
				await _quota.recordQuotaError(code: mapped.sanitizedCode, teamID: team.teamID, inventory: inventory, at: now)
				_record("quota reached", error: mapped, trigger: trigger)
				return PARenewalOutcome(kind: .quotaBlocked(mapped), date: now)
			}
			_record("failed", error: mapped, trigger: trigger)
			return PARenewalOutcome(kind: .failed(mapped), date: now)
		}
	}

	/// Creates a replacement (or reuses an identity with enough life). If Apple
	/// refuses for quota and the user has explicitly authorized revocation of a
	/// specific other Portal-managed certificate, that one certificate is
	/// revoked and creation is tried once more.
	private func _ensureWithQuotaRecovery(
		team: AppleAccountTeam,
		inventory: [PADeveloperCertificate],
		currentUUID: String?,
		actions: PARenewalActions,
		now: Date
	) async throws -> String {
		_writeInterruptionMarker(teamID: team.teamID, previous: currentUUID, at: now)
		do {
			let newUUID = try await actions.createReplacement(team.teamID)
			_clearInterruptionMarker()
			return newUUID
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .create)
			guard mapped.isQuotaError else {
				_clearInterruptionMarker()
				throw mapped
			}
			if let authorized = await actions.authorizedRevocationIdentity(team.teamID, currentUUID),
			   authorized.certificateUUID != currentUUID {
				do {
					try await actions.revokeAuthorized(authorized, team)
					await _quota.clear(teamID: team.teamID)
					let newUUID = try await actions.createReplacement(team.teamID)
					_clearInterruptionMarker()
					return newUUID
				} catch {
					_clearInterruptionMarker()
					throw PACertificateErrorHandler.classify(error, operation: .revoke)
				}
			}
			_clearInterruptionMarker()
			throw mapped
		}
	}

	// MARK: - Interrupted renewal recovery

	private func _writeInterruptionMarker(teamID: String, previous: String?, at date: Date) {
		let marker = InterruptionMarker(teamID: teamID, previousCertificateUUID: previous, startedAt: date)
		if let data = try? JSONEncoder().encode(marker) {
			_defaults.set(data, forKey: _interruptionKey)
		}
	}

	private func _clearInterruptionMarker() {
		_defaults.removeObject(forKey: _interruptionKey)
	}

	/// A marker left behind means a previous renewal stopped mid-way (for
	/// example, the app was closed). The marker is cleared and the normal flow
	/// re-reads Apple's list and local identities first, so it reuses any
	/// identity that was stored and never repeats a creation blindly.
	private func _reconcileInterruptedRenewal() {
		guard _defaults.data(forKey: _interruptionKey) != nil else { return }
		_clearInterruptionMarker()
		_diagnostics.recordRenewal(outcome: String.localized("Recovered an interrupted renewal"), code: nil, detail: nil)
	}

	private func _record(_ outcome: String, error: PACertificateError?, trigger: PARenewalTrigger) {
		_diagnostics.recordRenewal(
			outcome: "\(trigger.rawValue): \(outcome)",
			code: error?.sanitizedCode,
			detail: error?.errorDescription
		)
	}
}
