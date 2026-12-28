//
//  PACertificateManager.swift
//  Portal
//
//  The main-actor face of Apple Account certificate management. The views use
//  it to list certificates, reuse or create a signing identity, revoke and
//  confirm a certificate, import and export identities, run automatic renewal,
//  and build certificate diagnostics.
//

import Foundation
import SwiftUI

/// Passed by the certificate limit alert and the signing screen so that a
/// successful revocation continues the original operation.
struct PACertificateRecoveryContext {
	var onCertificateRevoked: (PADeveloperCertificate) async throws -> Void
}

enum PAIdentityPurpose: Sendable {
	case signing
	case renewal
}

@MainActor
final class PACertificateManager: ObservableObject {
	static let shared = PACertificateManager()

	// Dependencies
	let service: PACertificateService
	let store: PACertificateStore
	let quota: PACertificateQuotaManager
	let importExport: PACertificateIdentityImportExport
	let diagnostics: PACertificateDiagnostics
	private let _signingManager: AppleAccountSigningManager

	// Published state for the interface
	@Published private(set) var inventory: [PADeveloperCertificate] = []
	@Published private(set) var records: [PACertificateRecord] = []
	@Published private(set) var selectedTeam: AppleAccountTeam?
	@Published private(set) var capabilities: PACertificateCapabilities?
	@Published private(set) var isLoading = false
	@Published private(set) var lastRefresh: Date?
	@Published private(set) var lastError: PACertificateError?
	@Published var actionError: PACertificateError?
	@Published private(set) var reuseExplanation: String?
	@Published private(set) var quotaError: PACertificateError?
	@Published private(set) var lastRevocationResult: PARevocationResult?
	@Published private(set) var authorizedRevocationUUIDs: Set<String>

	// Internal state
	private var _identities: [PALocalSigningIdentity] = []
	private let _ensureCoalescer = PAOperationCoalescer<PASendableBox<CertificatePair>>()
	private let _creationCoalescer = PAOperationCoalescer<PASendableBox<CertificatePair>>()

	static let authorizedRevocationKey = "portal.appleAccount.authorizedRevocation"
	static let bootstrapBundleID = "com.portal.appleid"

	private(set) lazy var revocationManager: PACertificateRevocationManager = PACertificateRevocationManager(
		service: service,
		diagnostics: diagnostics,
		validateSession: {
			try await PASigningSessionManager.shared.validateSession()
		},
		localHandler: { [weak self] certificate in
			guard let self else { return .empty }
			return await self.applyLocalRevocation(for: certificate)
		}
	)

	private(set) lazy var renewalManager: PACertificateRenewalManager = PACertificateRenewalManager(
		service: service,
		store: store,
		quota: quota,
		diagnostics: diagnostics
	)

	init(
		signingManager: AppleAccountSigningManager = .shared,
		backend: (any PADeveloperBackend)? = nil,
		store: PACertificateStore = PACertificateStore(),
		diagnostics: PACertificateDiagnostics = .shared
	) {
		self._signingManager = signingManager
		self.diagnostics = diagnostics
		self.store = store
		let service = PACertificateService(backend: backend ?? PALiveDeveloperBackend(), diagnostics: diagnostics)
		self.service = service
		self.quota = PACertificateQuotaManager(diagnostics: diagnostics)
		self.importExport = PACertificateIdentityImportExport(service: service, diagnostics: diagnostics)
		self.authorizedRevocationUUIDs = Set(UserDefaults.standard.stringArray(forKey: Self.authorizedRevocationKey) ?? [])
	}

	// MARK: - Team

	var isSignedIn: Bool {
		_signingManager.isSignedIn
	}

	func currentTeam() -> AppleAccountTeam? {
		guard let account = _signingManager.account, account.session != nil else { return nil }
		if let team = account.session?.teams.first(where: { $0.teamID == account.teamID }) {
			return team
		}
		guard !account.teamID.isEmpty else { return nil }
		return AppleAccountTeam(teamID: account.teamID, name: account.teamName, type: nil)
	}

	// MARK: - Local snapshots

	private func _localSnapshots() -> [PALocalCertificateSnapshot] {
		let certificates = Storage.shared.getAllCertificates()
		return certificates.compactMap { cert in
			guard let uuid = cert.uuid else { return nil }
			let keyURL = Storage.shared.getFile(.certificate, from: cert)
			let profileURL = Storage.shared.getFile(.provision, from: cert)
			let decoded = CertificateReader(profileURL).decoded
			let apps: [PASignedAppReference] = ((cert.signedApps as? Set<Signed>) ?? []).compactMap { app in
				guard let appUUID = app.uuid else { return nil }
				return PASignedAppReference(
					uuid: appUUID,
					name: app.name ?? .localized("Unknown"),
					identifier: app.identifier ?? ""
				)
			}.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

			return PALocalCertificateSnapshot(
				uuid: uuid,
				nickname: cert.nickname,
				password: cert.password,
				keyFileURL: keyURL,
				profileURL: profileURL,
				profileExpiration: decoded?.ExpirationDate ?? cert.expiration,
				teamID: decoded?.TeamIdentifier.first,
				isRevoked: cert.revoked,
				isImported: cert.importedCert,
				signedApps: apps
			)
		}
	}

	@discardableResult
	func loadLocalIdentities() async -> [PALocalSigningIdentity] {
		let snapshots = _localSnapshots()
		let identities = await store.reload(from: snapshots)
		_identities = identities
		return identities
	}

	// MARK: - Inventory

	/// Refreshes the selected team's certificate list and local records.
	func refresh(force: Bool = false) async {
		guard let team = currentTeam() else {
			selectedTeam = nil
			capabilities = nil
			inventory = []
			records = []
			return
		}

		selectedTeam = team
		capabilities = PADeveloperTeamManager.capabilities(for: team)
		isLoading = true
		defer { isLoading = false }

		await loadLocalIdentities()

		do {
			let fresh = try await service.inventory(teamID: team.teamID, forceRefresh: force)
			inventory = fresh
			lastRefresh = Date()
			lastError = nil
			records = await store.makeRecords(
				inventory: fresh,
				teamID: team.teamID,
				teamName: team.name,
				currentCertificateUUID: _signingManager.account?.certificateUUID,
				now: Date()
			)
			if quotaError != nil, await quota.isBlocked(teamID: team.teamID, inventory: fresh) == false {
				// The certificate list changed or the cooldown passed, so the
				// old limit answer no longer describes the current state.
				quotaError = nil
			}
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .list)
			lastError = mapped
			diagnostics.recordServiceError(code: mapped.sanitizedCode, detail: mapped.errorDescription)
			records = await store.makeRecords(
				inventory: inventory,
				teamID: team.teamID,
				teamName: team.name,
				currentCertificateUUID: _signingManager.account?.certificateUUID,
				now: Date()
			)
		}
	}

	// MARK: - Certificate reuse and creation

	/// Returns the signing identity Portal should use for the selected team.
	/// Reuses a valid local identity when possible; otherwise asks Apple for a
	/// certificate. Concurrent calls for the same team share one operation.
	func ensureCertificate(forceCreate: Bool = false) async throws -> CertificatePair {
		guard _signingManager.isSignedIn, let team = currentTeam() else {
			throw PACertificateError.authenticationExpired("")
		}

		do {
			let box = try await _ensureCoalescer.run(key: team.teamID) { [weak self] in
				guard let self else { throw PACertificateError.cancelled }
				return PASendableBox(value: try await self._ensureCertificate(team: team, forceCreate: forceCreate, purpose: .signing))
			}
			return box.value
		} catch let error as PACertificateError {
			throw error
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .create)
		}
	}

	/// Used by automatic renewal. Reuse requires an identity with a full
	/// renewal window left, so an expiring certificate is not chosen again.
	func renewalEnsureReplacement(teamID: String) async throws -> String {
		guard let team = currentTeam(), team.teamID == teamID else {
			throw PACertificateError.developerTeamUnavailable("")
		}
		let box = try await _ensureCoalescer.run(key: teamID) { [weak self] in
			guard let self else { throw PACertificateError.cancelled }
			return PASendableBox(value: try await self._ensureCertificate(team: team, forceCreate: false, purpose: .renewal))
		}
		return box.value.uuid ?? ""
	}

	private func _ensureCertificate(team: AppleAccountTeam, forceCreate: Bool, purpose: PAIdentityPurpose) async throws -> CertificatePair {
		let fresh: [PADeveloperCertificate]
		do {
			fresh = try await service.inventory(teamID: team.teamID, forceRefresh: true)
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .list)
			diagnostics.recordServiceError(code: mapped.sanitizedCode, detail: mapped.errorDescription)
			throw mapped
		}

		await loadLocalIdentities()
		inventory = fresh

		let now = Date()
		let minimumValidity: TimeInterval = purpose == .renewal ? PACertificateIdentityResolver.renewalWindow : 0
		let resolution = await store.resolution(
			inventory: fresh,
			teamID: team.teamID,
			teamName: team.name,
			currentCertificateUUID: _signingManager.account?.certificateUUID,
			minimumRemainingValidity: minimumValidity,
			now: now
		)

		switch resolution {
		case .reusable(let certificate, let identity):
			reuseExplanation = nil
			quotaError = nil
			await quota.clear(teamID: team.teamID)
			_adopt(uuid: identity.certificateUUID)
			diagnostics.recordCreation(
				outcome: purpose == .renewal ? "renewal reused existing identity" : "reused existing identity",
				code: nil,
				detail: certificate.displayName
			)
			await refresh(force: false)
			guard let stored = Storage.shared.getAllCertificates().first(where: { $0.uuid == identity.certificateUUID }) else {
				throw PACertificateError.invalidSigningIdentity(.localized("The stored signing identity could not be found any more."))
			}
			return stored

		case .certificateWithoutPrivateKey(let certificate):
			// Explain clearly that this certificate cannot be reused, then try
			// a new certificate (Apple decides whether the limit allows it).
			let explanation = PACertificateError.missingPrivateKey(certificateName: certificate.displayName).errorDescription
			reuseExplanation = explanation
			diagnostics.recordCreation(
				outcome: "private key unavailable; requesting a new certificate",
				code: nil,
				detail: explanation
			)

		case .none:
			reuseExplanation = nil
		}

		let pair: CertificatePair
		do {
			pair = try await createNewIdentity(team: team, inventory: fresh)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .create)
		}
		await refresh(force: false)
		return pair
	}

	private func createNewIdentity(team: AppleAccountTeam, inventory: [PADeveloperCertificate]) async throws -> CertificatePair {
		do {
			let box = try await _creationCoalescer.run(key: team.teamID) { [weak self] in
				guard let self else { throw PACertificateError.cancelled }
				return PASendableBox(value: try await self._performCreateNewIdentity(team: team, inventory: inventory))
			}
			return box.value
		} catch let error as PACertificateError {
			throw error
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .create)
		}
	}

	private func _performCreateNewIdentity(team: AppleAccountTeam, inventory: [PADeveloperCertificate]) async throws -> CertificatePair {
		guard let account = _signingManager.account, account.session != nil else {
			throw PACertificateError.authenticationExpired("")
		}

		let udid = (account.deviceUDID ?? AppleAccountSigningManager.deviceUDID() ?? "")
			.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !udid.isEmpty else {
			throw PACertificateError.certificateCreationFailed(
				code: nil,
				message: .localized("Add this device's UDID first. Apple puts it in the provisioning profile.")
			)
		}

		let tag = "portal.appleaccount.\(UUID().uuidString)"
		_ = try CertificateIdentity.generateKey(tag: tag)
		defer { CertificateIdentity.deleteKey(tag: tag) }

		let csr = try CertificateIdentity.certificateRequest(commonName: "Portal Apple Account", tag: tag)

		let created: PADeveloperCertificate
		do {
			created = try await service.createCertificate(
				teamID: team.teamID,
				csrContent: csr,
				machineName: Self._machineName
			)
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .create)
			if mapped.isQuotaError {
				await quota.recordQuotaError(code: mapped.sanitizedCode, teamID: team.teamID, inventory: inventory)
				quotaError = mapped
			}
			diagnostics.recordCreation(
				outcome: mapped.isQuotaError ? "quota reached" : "failed",
				code: mapped.sanitizedCode,
				detail: mapped.errorDescription
			)
			throw mapped
		}

		let keyPEM: String
		do {
			keyPEM = try CertificateIdentity.privateKeyPEM(tag: tag)
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .create)
			// Do not leave a certificate without a key behind.
			try? await service.revokeCertificate(serialNumber: created.serialNumber, teamID: team.teamID)
			diagnostics.recordCreation(outcome: "failed: key unavailable", code: nil, detail: mapped.errorDescription)
			throw mapped
		}

		let profile: Data
		do {
			profile = try await service.provisioningProfile(
				teamID: team.teamID,
				name: "Portal",
				bundleID: Self.bootstrapBundleID,
				certificateSerialNumbers: [created.serialNumber],
				deviceUDIDs: [udid]
			)
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .profile)
			// Roll back only the certificate this operation just created, so it
			// does not hold quota without a stored signing identity.
			try? await service.revokeCertificate(serialNumber: created.serialNumber, teamID: team.teamID)
			diagnostics.recordCreation(outcome: "failed: provisioning profile", code: mapped.sanitizedCode, detail: mapped.errorDescription)
			throw mapped
		}

		let directory = FileManager.default.temporaryDirectory
			.appendingPathComponent("PortalAppleAccount_\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		try? FileManager.default.setAttributes(
			[.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
			ofItemAtPath: directory.path
		)
		defer { try? FileManager.default.removeItem(at: directory) }

		let keyURL = directory.appendingPathComponent("appleaccount.p12")
		let provisionURL = directory.appendingPathComponent("appleaccount.mobileprovision")
		try Data(keyPEM.utf8).write(to: keyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
		try profile.write(to: provisionURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

		let previousUUIDs = Set(Storage.shared.getAllCertificates().compactMap { $0.uuid })
		let nickname = "Apple Account (\(account.appleAccount))"
		do {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				FR.handleCertificateFiles(
					p12URL: keyURL,
					provisionURL: provisionURL,
					p12Password: "",
					certificateName: nickname
				) { error in
					if let error {
						continuation.resume(throwing: error)
					} else {
						continuation.resume()
					}
				}
			}
		} catch {
			try? await service.revokeCertificate(serialNumber: created.serialNumber, teamID: team.teamID)
			let mapped = PACertificateError.certificateCreationFailed(
				code: nil,
				message: .localized("The new certificate could not be saved: %@", arguments: error.localizedDescription)
			)
			diagnostics.recordCreation(outcome: "failed: save", code: nil, detail: mapped.errorDescription)
			throw mapped
		}

		let added = Storage.shared.getAllCertificates().filter { cert in
			guard let uuid = cert.uuid else { return false }
			return !previousUUIDs.contains(uuid)
		}
		guard let stored = added.first(where: { $0.nickname == nickname }) ?? added.first else {
			try? await service.revokeCertificate(serialNumber: created.serialNumber, teamID: team.teamID)
			throw PACertificateError.certificateCreationFailed(
				code: nil,
				message: .localized("The new certificate could not be saved.")
			)
		}

		// Only after the new identity is stored does the account point at it.
		// The previous identity stays in place until now.
		_signingManager.setCurrentCertificateUUID(stored.uuid)
		quotaError = nil
		reuseExplanation = nil
		await quota.clear(teamID: team.teamID)
		diagnostics.recordCreation(outcome: "created", code: nil, detail: nil)
		return stored
	}

	private func _adopt(uuid: String?) {
		_signingManager.setCurrentCertificateUUID(uuid)
	}

	// MARK: - Revocation

	/// Revokes one certificate for the selected team, then refreshes records.
	@discardableResult
	func revoke(_ record: PACertificateRecord) async throws -> PARevocationResult {
		guard let team = currentTeam() else {
			throw PACertificateError.authenticationExpired("")
		}
		do {
			let result = try await revocationManager.revoke(certificate: record.certificate, team: team)
			lastRevocationResult = result
			quotaError = nil
			await quota.clear(teamID: team.teamID)
			await refresh(force: true)
			return result
		} catch {
			let mapped = PACertificateErrorHandler.classify(error, operation: .revoke)
			actionError = mapped
			await refresh(force: true)
			throw mapped
		}
	}

	/// Updates local signing identity records after Apple confirmed a
	/// revocation. Local files are kept; they are not the source of truth.
	func applyLocalRevocation(for certificate: PADeveloperCertificate) async -> PARemoteRevocationLocalImpact {
		await loadLocalIdentities()
		guard
			let identity = await store.identity(for: certificate),
			let pair = Storage.shared.getAllCertificates().first(where: { $0.uuid == identity.certificateUUID })
		else {
			diagnostics.recordRevocation(outcome: "confirmed; no local identity matched", code: nil, detail: nil)
			return .empty
		}

		pair.revoked = true
		Storage.shared.saveContext()

		var impact = PARemoteRevocationLocalImpact.empty
		impact.markedIdentityUUID = pair.uuid
		impact.affectedApps = identity.signedApps
		if _signingManager.account?.certificateUUID == pair.uuid {
			_signingManager.setCurrentCertificateUUID(nil)
			impact.wasCurrentCertificate = true
		}
		return impact
	}

	// MARK: - Automatic renewal

	/// Runs the renewal evaluation. The caller decides about the toggle; this
	/// method also checks it for automatic triggers.
	func performAutomaticRenewal(trigger: PARenewalTrigger = .manual, now: Date = Date()) async -> PARenewalOutcome {
		if trigger != .manual, !AppleAccountSigningManager.automaticCertificatesEnabled {
			return PARenewalOutcome(kind: .skipped("automatic certificates disabled"), date: now)
		}

		let outcome = await renewalManager.performRenewal(
			trigger: trigger,
			actions: _renewalActions(),
			now: now
		)

		switch outcome.kind {
		case .quotaBlocked(let error):
			quotaError = error
		case .renewed, .profileRefreshed, .upToDate:
			quotaError = nil
		default:
			break
		}

		await refresh(force: false)
		return outcome
	}

	private func _renewalActions() -> PARenewalActions {
		PARenewalActions(
			isSignedIn: { [weak self] in
				await MainActor.run { self?._signingManager.isSignedIn ?? false }
			},
			selectedTeam: { [weak self] in
				await MainActor.run { self?.currentTeam() }
			},
			currentCertificateUUID: { [weak self] in
				await MainActor.run { self?._signingManager.account?.certificateUUID }
			},
			loadLocalIdentities: { [weak self] in
				guard let self else { return [] }
				return await self.loadLocalIdentities()
			},
			refreshProfile: { [weak self] certificateUUID, teamID in
				guard let self else { throw PACertificateError.cancelled }
				try await self.refreshProvisioningProfile(certificateUUID: certificateUUID, teamID: teamID)
			},
			createReplacement: { [weak self] teamID in
				guard let self else { throw PACertificateError.cancelled }
				return try await self.renewalEnsureReplacement(teamID: teamID)
			},
			revokeAuthorized: { [weak self] identity, team in
				guard let self else { throw PACertificateError.cancelled }
				try await self.renewalRevokeAuthorized(identity: identity, team: team)
			},
			adopt: { [weak self] certificateUUID in
				await MainActor.run { self?._adopt(uuid: certificateUUID) }
			},
			authorizedRevocationIdentity: { [weak self] teamID, currentUUID in
				await MainActor.run { self?.authorizedRevocationIdentity(teamID: teamID, excluding: currentUUID) }
			}
		)
	}

	/// Refreshes only the provisioning profile for an existing identity. No new
	/// certificate is requested.
	func refreshProvisioningProfile(certificateUUID: String, teamID: String) async throws {
		guard let pair = Storage.shared.getAllCertificates().first(where: { $0.uuid == certificateUUID }) else {
			throw PACertificateError.invalidSigningIdentity(.localized("The signing identity could not be found."))
		}
		guard let profileURL = Storage.shared.getFile(.provision, from: pair) else {
			throw PACertificateError.provisioningProfileFailed(
				code: nil,
				message: .localized("The certificate has no provisioning profile to replace.")
			)
		}

		let decoded = CertificateReader(profileURL).decoded
		var bundleID = Self.bootstrapBundleID
		if let appIdentifier = decoded?.Entitlements?["application-identifier"]?.value as? String, !appIdentifier.isEmpty {
			var identifier = appIdentifier
			let prefix = teamID + "."
			if identifier.hasPrefix(prefix) {
				identifier.removeFirst(prefix.count)
			}
			if !identifier.isEmpty {
				bundleID = identifier
			}
		}

		guard let account = _signingManager.account else {
			throw PACertificateError.authenticationExpired("")
		}
		let udid = (account.deviceUDID ?? AppleAccountSigningManager.deviceUDID() ?? "")
			.trimmingCharacters(in: .whitespacesAndNewlines)

		let profile = try await service.provisioningProfile(
			teamID: teamID,
			name: "Portal",
			bundleID: bundleID,
			certificateSerialNumbers: [],
			deviceUDIDs: udid.isEmpty ? [] : [udid]
		)

		try profile.write(to: profileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
		if let fresh = CertificateReader(profileURL).decoded {
			pair.expiration = fresh.ExpirationDate
			Storage.shared.saveContext()
		}
		diagnostics.recordCreation(outcome: "provisioning profile refreshed", code: nil, detail: nil)
	}

	// MARK: - Authorized revocation for automatic renewal

	/// The user can explicitly allow automatic renewal to revoke one specific
	/// Portal-managed identity. Renewal ignores every other certificate.
	func isAutomaticRevocationAuthorized(localIdentityUUID: String) -> Bool {
		authorizedRevocationUUIDs.contains(localIdentityUUID)
	}

	func setAutomaticRevocationAuthorized(_ authorized: Bool, localIdentityUUID: String) {
		var set = authorizedRevocationUUIDs
		if authorized {
			set.insert(localIdentityUUID)
		} else {
			set.remove(localIdentityUUID)
		}
		authorizedRevocationUUIDs = set
		UserDefaults.standard.set(Array(set), forKey: Self.authorizedRevocationKey)
	}

	func authorizedRevocationIdentity(teamID: String, excluding currentUUID: String?) -> PALocalSigningIdentity? {
		_identities.first { identity in
			authorizedRevocationUUIDs.contains(identity.certificateUUID)
				&& identity.certificateUUID != currentUUID
				&& identity.teamID == teamID
				&& identity.isUsable
		}
	}

	private func renewalRevokeAuthorized(identity: PALocalSigningIdentity, team: AppleAccountTeam) async throws {
		let fresh: [PADeveloperCertificate]
		do {
			fresh = try await service.inventory(teamID: team.teamID, forceRefresh: true)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .list)
		}
		let freshRecords = await store.makeRecords(
			inventory: fresh,
			teamID: team.teamID,
			teamName: team.name,
			currentCertificateUUID: _signingManager.account?.certificateUUID,
			now: Date()
		)
		guard let record = freshRecords.first(where: { $0.localIdentity?.certificateUUID == identity.certificateUUID }) else {
			throw PACertificateError.certificateRevocationFailed(
				code: nil,
				message: .localized("The certificate for this identity is not in Apple's list.")
			)
		}
		_ = try await revocationManager.revoke(certificate: record.certificate, team: team)
		setAutomaticRevocationAuthorized(false, localIdentityUUID: identity.certificateUUID)
	}

	// MARK: - Import and export

	/// Validates and stores a password-protected .p12 identity for the
	/// selected team.
	func importIdentity(data: Data, fileName: String, password: String) async throws -> CertificatePair {
		guard let team = currentTeam(), let account = _signingManager.account else {
			throw PACertificateError.authenticationExpired("")
		}
		let udid = (account.deviceUDID ?? AppleAccountSigningManager.deviceUDID() ?? "")
			.trimmingCharacters(in: .whitespacesAndNewlines)

		do {
			let prepared = try await importExport.prepareImport(
				data: data,
				password: password,
				team: team,
				deviceUDID: udid
			)

			let directory = FileManager.default.temporaryDirectory
				.appendingPathComponent("PortalImport_\(UUID().uuidString)", isDirectory: true)
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			try? FileManager.default.setAttributes(
				[.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
				ofItemAtPath: directory.path
			)
			defer { try? FileManager.default.removeItem(at: directory) }

			let p12URL = directory.appendingPathComponent("identity.p12")
			let provisionURL = directory.appendingPathComponent("identity.mobileprovision")
			try data.write(to: p12URL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
			try prepared.provisioningProfileData.write(to: provisionURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

			let previous = Set(Storage.shared.getAllCertificates().compactMap { $0.uuid })
			let nickname = prepared.validation.commonName ?? "Imported (\(prepared.validation.teamName))"
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				FR.handleCertificateFiles(
					p12URL: p12URL,
					provisionURL: provisionURL,
					p12Password: password,
					certificateName: nickname
				) { error in
					if let error {
						continuation.resume(throwing: error)
					} else {
						continuation.resume()
					}
				}
			}

			guard let stored = Storage.shared.getAllCertificates().first(where: { !previous.contains($0.uuid ?? "") }) else {
				throw PACertificateError.importFailed(.localized("The certificate was imported but could not be saved."))
			}

			if _signingManager.certificate == nil || _signingManager.certificate?.revoked == true {
				_signingManager.setCurrentCertificateUUID(stored.uuid)
			}
			await refresh(force: true)
			return stored
		} catch let error as PACertificateError {
			throw error
		} catch {
			throw PACertificateError.importFailed(error.localizedDescription)
		}
	}

	/// Exports a Portal-managed identity that has a usable private key as a
	/// password-protected .p12 file in a protected temporary directory.
	func exportIdentity(for record: PACertificateRecord, password: String) async throws -> URL {
		guard
			let identity = record.localIdentity,
			identity.isUsable,
			let keyPath = identity.keyFilePath,
			let pair = Storage.shared.getAllCertificates().first(where: { $0.uuid == identity.certificateUUID })
		else {
			throw PACertificateError.missingPrivateKey(certificateName: record.certificate.displayName)
		}

		do {
			let data = try await importExport.exportPKCS12(
				certificate: record.certificate,
				keyFileURL: URL(fileURLWithPath: keyPath),
				keyPassword: pair.password ?? "",
				exportPassword: password
			)

			let directory = FileManager.default.temporaryDirectory
				.appendingPathComponent("PortalExport_\(UUID().uuidString)", isDirectory: true)
			try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
			try? FileManager.default.setAttributes(
				[.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
				ofItemAtPath: directory.path
			)

			let serial = record.certificate.serialNumber.filter { $0.isLetter || $0.isNumber }.prefix(16)
			let name = "Portal-Identity-\(serial.isEmpty ? "certificate" : String(serial)).p12"
			let url = directory.appendingPathComponent(name)
			try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
			diagnostics.recordCreation(outcome: "exported identity", code: nil, detail: nil)
			return url
		} catch let error as PACertificateError {
			throw error
		} catch {
			throw PACertificateError.exportFailed(error.localizedDescription)
		}
	}

	/// Removes the protected temporary export directory after sharing.
	func cleanupExport(at url: URL) {
		try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
	}

	// MARK: - Diagnostics

	func makeDiagnosticsSnapshot() async -> PACertificateDiagnosticsSnapshot {
		let team = currentTeam()
		let identities = await loadLocalIdentities()
		let snapshots = _localSnapshots()
		let account = _signingManager.account

		let sessionStatus: String
		if let session = account?.session {
			if let expiry = session.tokenExpiry {
				sessionStatus = expiry > Date()
					? .localized("Signed in (developer token valid until %@)", arguments: expiry.formatted(date: .abbreviated, time: .shortened))
					: .localized("Signed in (developer token expired; Portal will renew it)")
			} else {
				sessionStatus = .localized("Signed in")
			}
		} else {
			sessionStatus = .localized("Not signed in")
		}

		let identityRows = identities.map { identity in
			PACertificateDiagnosticsSnapshot.IdentityRow(
				name: identity.nickname ?? identity.certificateUUID,
				uuid: identity.certificateUUID,
				teamID: identity.teamID,
				hasPrivateKey: identity.hasPrivateKey,
				isValidKeyPair: identity.isValidKeyPair,
				isRevoked: identity.isRevoked,
				certificateExpiration: identity.certificateExpiration,
				profileExpiration: identity.profileExpiration
			)
		}

		let profileRows = snapshots.map { snapshot in
			PACertificateDiagnosticsSnapshot.ProfileRow(
				name: snapshot.nickname ?? snapshot.uuid,
				expiration: snapshot.profileExpiration,
				isValid: (snapshot.profileExpiration ?? .distantPast) > Date()
			)
		}.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

		let state = diagnostics.snapshot()
		return PACertificateDiagnosticsSnapshot(
			teamName: team?.name,
			teamID: team?.teamID,
			accountType: team.map { PACertificateAccountType.resolve(team: $0) } ?? .unknown(nil),
			sessionStatus: sessionStatus,
			sessionExpiry: account?.session?.tokenExpiry,
			lastInventoryRefresh: lastRefresh ?? state.lastInventoryRefresh,
			inventoryCount: inventory.count,
			identities: identityRows,
			profiles: profileRows,
			state: state
		)
	}

	private static var _machineName: String {
		UIDevice.current.name.isEmpty ? "Portal" : UIDevice.current.name
	}
}
