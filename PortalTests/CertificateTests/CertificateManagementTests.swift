//
//  CertificateManagementTests.swift
//  PortalCertificateTests
//
//  Automated tests for the Apple Account certificate management subsystem.
//  All Apple developer service answers come from MockDeveloperBackend.
//

import XCTest
import Security

final class CertificateManagementTests: XCTestCase {

	// MARK: - 1. Free account with no existing certificates

	func test01_FreeAccountWithNoCertificates() async throws {
		let diagnostics = makeDiagnostics()
		let backend = MockDeveloperBackend(certificates: [])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let store = PACertificateStore()

		let capabilities = PADeveloperTeamManager.capabilities(for: freeTeam)
		XCTAssertEqual(capabilities.accountType, .free)
		XCTAssertTrue(capabilities.canListCertificates)
		XCTAssertTrue(capabilities.canCreateDevelopmentCertificate)
		XCTAssertTrue(capabilities.canRevokeDevelopmentCertificate)
		XCTAssertTrue(capabilities.canManageProvisioningProfiles)
		// A Personal Team cannot use the paid developer website, so Portal must
		// never send the user there as the primary recovery path.
		XCTAssertFalse(capabilities.canUseDeveloperWebsite)
		XCTAssertNotNil(capabilities.limitationNote)

		let inventory = try await service.inventory(teamID: freeTeam.teamID, forceRefresh: true)
		XCTAssertTrue(inventory.isEmpty)

		let resolution = await store.resolution(
			inventory: inventory,
			teamID: freeTeam.teamID,
			teamName: freeTeam.name,
			currentCertificateUUID: nil
		)
		guard case .none = resolution else {
			return XCTFail("Expected no reusable identity")
		}

		let recorder = Recorder()
		let actions = makeRenewalActions(
			team: freeTeam,
			currentUUID: nil,
			identities: [],
			recorder: recorder,
			createUUID: "free-first-identity"
		)
		let renewal = PACertificateRenewalManager(
			service: service,
			store: store,
			quota: PACertificateQuotaManager(diagnostics: diagnostics),
			diagnostics: diagnostics,
			defaults: makeIsolatedDefaults()
		)
		let outcome = await renewal.performRenewal(trigger: .manual, actions: actions, now: Date())
		guard case .renewed(let newUUID, let previous) = outcome.kind else {
			return XCTFail("Expected creation of a first identity, got \(outcome.kind)")
		}
		XCTAssertEqual(newUUID, "free-first-identity")
		XCTAssertNil(previous)
		let calls = await recorder.calls
		XCTAssertEqual(calls, ["create"])
	}

	// MARK: - 2. Free account with an existing reusable signing identity

	func test02_FreeAccountReusesExistingIdentity() async throws {
		let diagnostics = makeDiagnostics()
		let now = Date()
		let certificate = makeCert(serial: "REUSABLE1", expiration: now.addingTimeInterval(200 * 24 * 60 * 60))
		let identity = makeIdentity(
			uuid: "reuse-id",
			serial: "REUSABLE1",
			certificateExpiration: now.addingTimeInterval(200 * 24 * 60 * 60),
			profileExpiration: now.addingTimeInterval(200 * 24 * 60 * 60)
		)
		let backend = MockDeveloperBackend(certificates: [certificate])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let store = PACertificateStore(identities: [identity])

		let inventory = try await service.inventory(teamID: freeTeam.teamID, forceRefresh: true)
		let resolution = await store.resolution(
			inventory: inventory,
			teamID: freeTeam.teamID,
			teamName: freeTeam.name,
			currentCertificateUUID: "reuse-id",
			now: now
		)
		guard case .reusable(let matchedCert, let matchedIdentity) = resolution else {
			return XCTFail("Expected the existing identity to be reused")
		}
		XCTAssertEqual(matchedCert.serialNumber, "REUSABLE1")
		XCTAssertEqual(matchedIdentity.certificateUUID, "reuse-id")

		// Automatic renewal with a valid certificate and profile does nothing.
		let recorder = Recorder()
		let actions = makeRenewalActions(
			team: freeTeam,
			currentUUID: "reuse-id",
			identities: [identity],
			recorder: recorder
		)
		let renewal = PACertificateRenewalManager(
			service: service,
			store: store,
			quota: PACertificateQuotaManager(diagnostics: diagnostics),
			diagnostics: diagnostics,
			defaults: makeIsolatedDefaults()
		)
		let outcome = await renewal.performRenewal(trigger: .foreground, actions: actions, now: now)
		guard case .upToDate = outcome.kind else {
			return XCTFail("Expected up to date, got \(outcome.kind)")
		}
		let calls = await recorder.calls
		XCTAssertTrue(calls.isEmpty)
		await assertEqual(await backend.createCalls, 0)
		await assertEqual(await backend.revokeCalls, 0)
	}

	// MARK: - 3. Free account at its certificate quota

	func test03_FreeAccountAtQuota() async throws {
		let diagnostics = makeDiagnostics()
		let now = Date()
		let expired = makeCert(serial: "OLD1", expiration: now.addingTimeInterval(-24 * 60 * 60))
		let identity = makeIdentity(
			uuid: "old-id",
			serial: "OLD1",
			certificateExpiration: now.addingTimeInterval(-24 * 60 * 60),
			profileExpiration: now.addingTimeInterval(-24 * 60 * 60)
		)
		let backend = MockDeveloperBackend(certificates: [expired])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let store = PACertificateStore(identities: [identity])
		let quota = PACertificateQuotaManager(diagnostics: diagnostics)
		let recorder = Recorder()
		let actions = makeRenewalActions(
			team: freeTeam,
			currentUUID: "old-id",
			identities: [identity],
			recorder: recorder,
			createError: AppleAccountError.developer(
				"There is a problem with the request entity. (7460) You already have a current iOS Development certificate."
			)
		)
		let renewal = PACertificateRenewalManager(
			service: service,
			store: store,
			quota: quota,
			diagnostics: diagnostics,
			defaults: makeIsolatedDefaults()
		)

		let outcome = await renewal.performRenewal(trigger: .foreground, actions: actions, now: now)
		guard case .quotaBlocked(let error) = outcome.kind else {
			return XCTFail("Expected quota blocked, got \(outcome.kind)")
		}
		XCTAssertTrue(error.isQuotaError)
		XCTAssertEqual(error.errorTitle, "Certificate Limit Reached")
		XCTAssertEqual(error.errorDescription, PACertificateError.quotaMessage)
		XCTAssertEqual(
			PACertificateError.quotaMessage,
			"Your Apple Account has reached its development certificate limit. Manage your existing certificates to free up space or reuse an available signing identity."
		)
		XCTAssertEqual(error.recoveryAction, .manageCertificates)

		// Apple's answer is remembered for the unchanged inventory, so a second
		// renewal does not send another creation request.
		let second = await renewal.performRenewal(trigger: .foreground, actions: actions, now: now.addingTimeInterval(60))
		guard case .quotaBlocked = second.kind else {
			return XCTFail("Expected the second renewal to stay quota blocked")
		}
		let createCalls = await recorder.calls.filter { $0 == "create" }.count
		XCTAssertEqual(createCalls, 1)
		let history = diagnostics.snapshot().quotaErrorHistory
		XCTAssertEqual(history.count, 1)
		XCTAssertEqual(history.first?.code, "7460")
	}

	// MARK: - 4. Paid developer account

	func test04_PaidDeveloperAccount() async throws {
		let diagnostics = makeDiagnostics()
		let now = Date()
		let backend = MockDeveloperBackend(certificates: [])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let store = PACertificateStore()

		for team in [paidTeam, individualTeam] {
			let capabilities = PADeveloperTeamManager.capabilities(for: team)
			XCTAssertEqual(capabilities.accountType, team == paidTeam ? .organization : .individual)
			XCTAssertTrue(capabilities.canUseDeveloperWebsite)
			XCTAssertNil(capabilities.limitationNote)
			XCTAssertTrue(capabilities.canCreateDevelopmentCertificate)
		}

		let csr = "-----BEGIN CERTIFICATE REQUEST-----\nMOCK\n-----END CERTIFICATE REQUEST-----"
		let created = try await service.createCertificate(teamID: paidTeam.teamID, csrContent: csr, machineName: "Portal Mac")
		XCTAssertEqual(created.teamID, paidTeam.teamID)
		XCTAssertEqual(created.status, "Active")

		// Creation is sent once and then confirmed by a fresh inventory read.
		let createCalls = await backend.createCalls
		let listCalls = await backend.listCalls
		XCTAssertEqual(createCalls, 1)
		XCTAssertGreaterThanOrEqual(listCalls, 1)

		let resolution = await store.resolution(
			inventory: [created],
			teamID: paidTeam.teamID,
			teamName: paidTeam.name,
			currentCertificateUUID: nil,
			now: now
		)
		guard case .certificateWithoutPrivateKey = resolution else {
			return XCTFail("A certificate without a local private key must not be reusable")
		}
	}

	// MARK: - 5. Certificate exists but the private key is unavailable

	func test05_CertificateWithoutPrivateKey() async throws {
		let now = Date()
		let certificate = makeCert(serial: "NOKEY1", expiration: now.addingTimeInterval(100 * 24 * 60 * 60))
		let brokenIdentity = makeIdentity(
			uuid: "broken",
			serial: "NOKEY1",
			certificateExpiration: now.addingTimeInterval(100 * 24 * 60 * 60),
			hasPrivateKey: false,
			isValidKeyPair: false
		)
		let store = PACertificateStore(identities: [brokenIdentity])

		let resolution = await store.resolution(
			inventory: [certificate],
			teamID: freeTeam.teamID,
			teamName: freeTeam.name,
			currentCertificateUUID: "broken",
			now: now
		)
		guard case .certificateWithoutPrivateKey(let matched) = resolution else {
			return XCTFail("Expected certificateWithoutPrivateKey")
		}
		XCTAssertEqual(matched.serialNumber, "NOKEY1")

		let records = await store.makeRecords(
			inventory: [certificate],
			teamID: freeTeam.teamID,
			teamName: freeTeam.name,
			currentCertificateUUID: "broken",
			now: now
		)
		XCTAssertEqual(records.count, 1)
		XCTAssertTrue(records[0].statuses.contains(.privateKeyUnavailable))
		XCTAssertFalse(records[0].hasLocalPrivateKey)
		XCTAssertFalse(records[0].statuses.contains(.inUse))

		let error = PACertificateError.missingPrivateKey(certificateName: matched.displayName)
		XCTAssertEqual(error.errorTitle, "Private Key Unavailable")
		XCTAssertEqual(error.recoveryAction, .manageCertificates)
		let message = try XCTUnwrap(error.errorDescription)
		XCTAssertTrue(message.contains("private key is not available"))
		XCTAssertTrue(message.contains("cannot recover"))
	}

	// MARK: - 6. Certificate revocation succeeds

	func test06_RevocationSucceeds() async throws {
		let diagnostics = makeDiagnostics()
		let certificate = makeCert(serial: "REVOKE-OK")
		let backend = MockDeveloperBackend(certificates: [certificate])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let app = PASignedAppReference(uuid: "app-1", name: "Example App", identifier: "com.example.app")
		let impactBox = ImpactRecorder()
		let manager = PACertificateRevocationManager(
			service: service,
			diagnostics: diagnostics,
			validateSession: {},
			localHandler: { _ in
				return await impactBox.record(.init(markedIdentityUUID: "identity-uuid", affectedApps: [app], wasCurrentCertificate: true))
			}
		)

		let result = try await manager.revoke(certificate: certificate, team: freeTeam, now: Date())
		XCTAssertFalse(result.alreadyRevoked)
		XCTAssertEqual(result.certificate.serialNumber, "REVOKE-OK")
		XCTAssertEqual(result.localImpact.markedIdentityUUID, "identity-uuid")
		XCTAssertEqual(result.localImpact.affectedApps.map(\.name), ["Example App"])
		XCTAssertTrue(result.localImpact.wasCurrentCertificate)

		await assertEqual(await backend.revokeCalls, 1)
		await assertEqual(await backend.revokedSerials, ["REVOKE-OK"])
		XCTAssertEqual(diagnostics.snapshot().lastRevocationResult?.outcome, "Revoked")

		// A second revocation for an already revoked certificate does not send
		// another request to Apple.
		let second = try await manager.revoke(certificate: certificate, team: freeTeam, now: Date())
		XCTAssertTrue(second.alreadyRevoked)
		await assertEqual(await backend.revokeCalls, 1)
		XCTAssertEqual(diagnostics.snapshot().lastRevocationResult?.outcome, "Already revoked")
	}

	// MARK: - 7. Certificate revocation fails

	func test07_RevocationFails() async throws {
		let diagnostics = makeDiagnostics()
		let certificate = makeCert(serial: "REVOKE-FAIL")
		let backend = MockDeveloperBackend(certificates: [certificate])
		await backend.setRevokeError(AppleAccountError.developer("The service is unavailable. (7500)"))
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let impactBox = ImpactRecorder()
		let manager = PACertificateRevocationManager(
			service: service,
			diagnostics: diagnostics,
			validateSession: {},
			localHandler: { _ in
				return await impactBox.record(.init(markedIdentityUUID: "should-not-happen", affectedApps: [], wasCurrentCertificate: false))
			}
		)

		do {
			_ = try await manager.revoke(certificate: certificate, team: freeTeam, now: Date())
			XCTFail("Expected revocation to fail")
		} catch let error as PACertificateError {
			if case .certificateRevocationFailed = error {
				XCTAssertEqual(error.recoveryAction, .retry)
			} else {
				XCTFail("Expected certificateRevocationFailed, got \(error)")
			}
		}

		await assertEqual(await backend.revokeCalls, 1)
		let localCalls = await impactBox.count
		XCTAssertEqual(localCalls, 0)
		// Local state is not changed when Apple did not confirm the revocation.
		let records = await PACertificateStore().makeRecords(
			inventory: try await service.inventory(teamID: freeTeam.teamID, forceRefresh: true),
			teamID: freeTeam.teamID,
			teamName: freeTeam.name,
			currentCertificateUUID: nil
		)
		XCTAssertFalse(records[0].statuses.contains(.revoked))
		XCTAssertNotEqual(diagnostics.snapshot().lastRevocationResult?.outcome, "Revoked")
	}

	// MARK: - 8. Certificate creation succeeds after revocation

	func test08_CreationSucceedsAfterRevocation() async throws {
		let diagnostics = makeDiagnostics()
		let now = Date()
		let certificate = makeCert(serial: "FULL1")
		let backend = MockDeveloperBackend(certificates: [certificate])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let quota = PACertificateQuotaManager(diagnostics: diagnostics)
		let initialInventory = try await service.inventory(teamID: freeTeam.teamID, forceRefresh: true)

		await backend.setCreateError(AppleAccountError.developer("(7460) maximum number of certificates"))
		do {
			_ = try await service.createCertificate(teamID: freeTeam.teamID, csrContent: "csr", machineName: "Portal Mac")
			XCTFail("Expected the first creation to hit the limit")
		} catch let error as PACertificateError {
			XCTAssertTrue(error.isQuotaError)
			await quota.recordQuotaError(code: error.sanitizedCode, teamID: freeTeam.teamID, inventory: initialInventory, at: now)
		}
		await assertTrue(await quota.isBlocked(teamID: freeTeam.teamID, inventory: initialInventory, now: now.addingTimeInterval(30)))

		// The user revokes the old certificate from Manage Certificates.
		var localMarked = false
		let revocation = PACertificateRevocationManager(
			service: service,
			diagnostics: diagnostics,
			validateSession: {},
			localHandler: { _ in
				localMarked = true
				return .init(markedIdentityUUID: "old", affectedApps: [], wasCurrentCertificate: false)
			}
		)
		let result = try await revocation.revoke(certificate: certificate, team: freeTeam, now: now)
		XCTAssertTrue(localMarked)
		XCTAssertFalse(result.alreadyRevoked)

		let afterRevocation = try await service.inventory(teamID: freeTeam.teamID, forceRefresh: true)
		// The changed inventory lifts the recent quota block, so the retry can
		// reach Apple again.
		await assertFalse(await quota.isBlocked(teamID: freeTeam.teamID, inventory: afterRevocation, now: now.addingTimeInterval(60)))

		await backend.setCreateError(nil)
		let created = try await service.createCertificate(teamID: freeTeam.teamID, csrContent: "csr-2", machineName: "Portal Mac")
		XCTAssertEqual(created.teamID, freeTeam.teamID)
		XCTAssertTrue(created.serialNumber.hasPrefix("NEWCERT"))
		await assertEqual(await backend.createCalls, 2)
		await assertEqual(await backend.revokeCalls, 1)
		XCTAssertTrue(afterRevocation.first(where: { $0.serialNumber == "FULL1" })?.isServerRevoked == true)
	}

	// MARK: - 9. Authentication expires during certificate management

	func test09_AuthenticationExpiresDuringManagement() async throws {
		let diagnostics = makeDiagnostics()
		let certificate = makeCert(serial: "AUTH1")

		// Session check fails before any revocation request is sent.
		let backend = MockDeveloperBackend(certificates: [certificate])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let manager = PACertificateRevocationManager(
			service: service,
			diagnostics: diagnostics,
			validateSession: { throw AppleAccountError.notSignedIn },
			localHandler: { _ in .empty }
		)
		do {
			_ = try await manager.revoke(certificate: certificate, team: freeTeam, now: Date())
			XCTFail("Expected an authentication error")
		} catch let error as PACertificateError {
			if case .authenticationExpired = error {
				XCTAssertEqual(error.recoveryAction, .signInAgain)
			} else {
				XCTFail("Expected authenticationExpired, got \(error)")
			}
		}
		await assertEqual(await backend.revokeCalls, 0)

		// A listing request with Apple's expired-session answer.
		await backend.setListError(AppleAccountError.developer("Your session has expired. Please sign in again. (1100)"))
		let recorder = Recorder()
		let actions = makeRenewalActions(team: freeTeam, currentUUID: nil, identities: [], recorder: recorder)
		let renewal = PACertificateRenewalManager(
			service: service,
			store: PACertificateStore(),
			quota: PACertificateQuotaManager(diagnostics: diagnostics),
			diagnostics: diagnostics,
			defaults: makeIsolatedDefaults()
		)
		let outcome = await renewal.performRenewal(trigger: .foreground, actions: actions, now: Date())
		guard case .failed(let error) = outcome.kind else {
			return XCTFail("Expected renewal to fail with an authentication error")
		}
		XCTAssertTrue(error.isAuthenticationError)
		XCTAssertEqual(error.recoveryAction, .signInAgain)
		let calls = await recorder.calls
		XCTAssertTrue(calls.isEmpty)
	}

	// MARK: - 10. Internet connection is interrupted

	func test10_NetworkInterruption() async throws {
		let diagnostics = makeDiagnostics()
		let backend = MockDeveloperBackend(certificates: [])
		await backend.setListError(URLError(.notConnectedToInternet))
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)

		do {
			_ = try await service.inventory(teamID: freeTeam.teamID, forceRefresh: true)
			XCTFail("Expected a network failure")
		} catch let error as PACertificateError {
			if case .networkFailure = error {
				XCTAssertEqual(error.recoveryAction, .retry)
			} else {
				XCTFail("Expected networkFailure, got \(error)")
			}
		}

		let recorder = Recorder()
		let actions = makeRenewalActions(team: freeTeam, currentUUID: nil, identities: [], recorder: recorder)
		let renewal = PACertificateRenewalManager(
			service: service,
			store: PACertificateStore(),
			quota: PACertificateQuotaManager(diagnostics: diagnostics),
			diagnostics: diagnostics,
			defaults: makeIsolatedDefaults()
		)
		let outcome = await renewal.performRenewal(trigger: .foreground, actions: actions, now: Date())
		guard case .failed(let error) = outcome.kind else {
			return XCTFail("Expected renewal to fail while offline")
		}
		if case .networkFailure = error {} else {
			XCTFail("Expected networkFailure, got \(error)")
		}
		let calls = await recorder.calls
		XCTAssertTrue(calls.isEmpty)

		// A creation request also classifies a dropped connection and is sent once.
		await backend.setListError(nil)
		await backend.setCreateError(URLError(.networkConnectionLost))
		do {
			_ = try await service.createCertificate(teamID: freeTeam.teamID, csrContent: "csr", machineName: "Portal Mac")
			XCTFail("Expected a network failure")
		} catch let error as PACertificateError {
			if case .networkFailure = error {} else {
				XCTFail("Expected networkFailure, got \(error)")
			}
		}
		await assertEqual(await backend.createCalls, 1)
	}

	// MARK: - 11. Provisioning profile expires before the certificate

	func test11_ProfileExpiresBeforeCertificate() async throws {
		let diagnostics = makeDiagnostics()
		let now = Date()
		let certificateExpiry = now.addingTimeInterval(10 * 24 * 60 * 60)
		let certificate = makeCert(serial: "PROFILE1", expiration: certificateExpiry)
		let identity = makeIdentity(
			uuid: "profile-id",
			serial: "PROFILE1",
			certificateExpiration: certificateExpiry,
			profileExpiration: now.addingTimeInterval(-60 * 60)
		)
		let backend = MockDeveloperBackend(certificates: [certificate])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let store = PACertificateStore(identities: [identity])
		let recorder = Recorder()
		let actions = makeRenewalActions(
			team: freeTeam,
			currentUUID: "profile-id",
			identities: [identity],
			recorder: recorder
		)
		let renewal = PACertificateRenewalManager(
			service: service,
			store: store,
			quota: PACertificateQuotaManager(diagnostics: diagnostics),
			diagnostics: diagnostics,
			defaults: makeIsolatedDefaults()
		)

		let outcome = await renewal.performRenewal(trigger: .foreground, actions: actions, now: now)
		guard case .profileRefreshed(let uuid) = outcome.kind else {
			return XCTFail("Expected only the profile to be refreshed, got \(outcome.kind)")
		}
		XCTAssertEqual(uuid, "profile-id")
		let calls = await recorder.calls
		XCTAssertEqual(calls, ["refreshProfile"])
		await assertEqual(await backend.createCalls, 0)
		await assertEqual(await backend.revokeCalls, 0)
	}

	// MARK: - 12. Automatic renewal encounters a certificate quota

	func test12_AutomaticRenewalHitsQuota() async throws {
		let diagnostics = makeDiagnostics()
		let now = Date()
		let expiring = makeCert(serial: "EXPIRING", expiration: now.addingTimeInterval(60 * 60))
		let identity = makeIdentity(
			uuid: "expiring-id",
			serial: "EXPIRING",
			certificateExpiration: now.addingTimeInterval(60 * 60),
			profileExpiration: now.addingTimeInterval(30 * 24 * 60 * 60)
		)
		let backend = MockDeveloperBackend(certificates: [expiring])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let store = PACertificateStore(identities: [identity])
		let quota = PACertificateQuotaManager(diagnostics: diagnostics)
		let recorder = Recorder()
		let actions = makeRenewalActions(
			team: freeTeam,
			currentUUID: "expiring-id",
			identities: [identity],
			recorder: recorder,
			createError: AppleAccountError.developer("(7460) maximum number of certificates")
		)
		let renewal = PACertificateRenewalManager(
			service: service,
			store: store,
			quota: quota,
			diagnostics: diagnostics,
			defaults: makeIsolatedDefaults()
		)

		let outcome = await renewal.performRenewal(trigger: .background, actions: actions, now: now)
		guard case .quotaBlocked(let error) = outcome.kind else {
			return XCTFail("Expected quota blocked during automatic renewal")
		}
		XCTAssertTrue(error.isQuotaError)
		XCTAssertEqual(error.recoveryAction, .manageCertificates)
		// No unrelated certificate is revoked automatically.
		await assertEqual(await backend.revokeCalls, 0)
		let calls = await recorder.calls
		XCTAssertEqual(calls, ["create"])

		let state = diagnostics.snapshot()
		XCTAssertEqual(state.lastRenewalAttempt?.code, "7460")
		XCTAssertTrue(state.lastRenewalAttempt?.outcome.contains("quota reached") == true)
		XCTAssertEqual(state.quotaErrorHistory.count, 1)

		// Concurrent renewal requests do not start a second operation.
		async let a = renewal.performRenewal(trigger: .background, actions: actions, now: now)
		async let b = renewal.performRenewal(trigger: .foreground, actions: actions, now: now)
		let outcomes = await [a, b]
		let skipped = outcomes.filter {
			if case .skipped = $0.kind { return true }
			return false
		}
		XCTAssertEqual(skipped.count, 1)
	}

	// MARK: - 13. Multiple signing operations request a certificate together

	func test13_ConcurrentSigningRequestsCoalesce() async throws {
		let coalescer = PAOperationCoalescer<Int>()
		let counter = Recorder()
		let values = try await withThrowingTaskGroup(of: Int.self) { group -> [Int] in
			for _ in 0..<10 {
				group.addTask {
					try await coalescer.run(key: freeTeam.teamID) {
						await counter.record("create")
						try await Task.sleep(nanoseconds: 150_000_000)
						return 7
					}
				}
			}
			var results: [Int] = []
			for try await value in group {
				results.append(value)
			}
			return results
		}
		XCTAssertEqual(values.count, 10)
		XCTAssertTrue(values.allSatisfy { $0 == 7 })
		let calls = await counter.calls
		XCTAssertEqual(calls.count, 1)

		// Certificate inventory reads for the same team are shared too.
		let diagnostics = makeDiagnostics()
		let backend = MockDeveloperBackend(certificates: [makeCert(serial: "SHARED")])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		async let first = service.inventory(teamID: freeTeam.teamID, forceRefresh: false)
		async let second = service.inventory(teamID: freeTeam.teamID, forceRefresh: false)
		let (one, two) = try await (first, second)
		XCTAssertEqual(one.map(\.serialNumber), ["SHARED"])
		XCTAssertEqual(two.map(\.serialNumber), ["SHARED"])
	}

	// MARK: - 14. Signed applications are affected by a revocation

	func test14_RevocationAffectsSignedApplications() async throws {
		let diagnostics = makeDiagnostics()
		let now = Date()
		let appOne = PASignedAppReference(uuid: "app-1", name: "One", identifier: "com.example.one")
		let appTwo = PASignedAppReference(uuid: "app-2", name: "Two", identifier: "com.example.two")
		let certificate = makeCert(serial: "APPS1")
		let identity = makeIdentity(uuid: "apps-id", serial: "APPS1", signedApps: [appOne, appTwo])
		let store = PACertificateStore(identities: [identity])

		let before = await store.makeRecords(
			inventory: [certificate],
			teamID: freeTeam.teamID,
			teamName: freeTeam.name,
			currentCertificateUUID: "apps-id",
			now: now
		)
		XCTAssertEqual(before[0].signedApps.map(\.name), ["One", "Two"])
		XCTAssertTrue(before[0].statuses.contains(.inUse))
		XCTAssertTrue(before[0].statuses.contains(.active))

		// Apple confirms the revocation; local handling marks the identity
		// revoked and reports the affected apps.
		let backend = MockDeveloperBackend(certificates: [certificate])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let localIdentityBox = LocalIdentityBox(identity: identity)
		let manager = PACertificateRevocationManager(
			service: service,
			diagnostics: diagnostics,
			validateSession: {},
			localHandler: { _ in
				let updated = await localIdentityBox.markRevoked()
				return .init(markedIdentityUUID: updated.certificateUUID, affectedApps: updated.signedApps, wasCurrentCertificate: true)
			}
		)
		let result = try await manager.revoke(certificate: certificate, team: freeTeam, now: now)
		XCTAssertEqual(Set(result.localImpact.affectedApps.map(\.identifier)), ["com.example.one", "com.example.two"])

		let updatedIdentity = await localIdentityBox.current()
		await store.setIdentities([updatedIdentity])
		let revokedInventory = try await service.inventory(teamID: freeTeam.teamID, forceRefresh: true)
		let after = await store.makeRecords(
			inventory: revokedInventory,
			teamID: freeTeam.teamID,
			teamName: freeTeam.name,
			currentCertificateUUID: "apps-id",
			now: now
		)
		XCTAssertTrue(after[0].statuses.contains(.revoked))
		XCTAssertFalse(after[0].statuses.contains(.inUse))
		XCTAssertFalse(after[0].statuses.contains(.active))
		// The apps are still linked to the revoked identity so the library can
		// show that they are affected.
		XCTAssertEqual(after[0].signedApps.count, 2)
	}

	// MARK: - 15. Diagnostics never include credentials

	func test15_DiagnosticsCopyRedactsSensitiveData() throws {
		let diagnostics = makeDiagnostics()
		diagnostics.recordCreation(
			outcome: "failed",
			code: "7460",
			detail: "user@example.com password=hunter2 X-Apple-GS-Token: SECRETTOKEN"
		)
		diagnostics.recordQuotaError(
			code: "7460",
			message: "maximum number of certificates",
			teamID: freeTeam.teamID,
			fingerprint: "fp",
			at: Date()
		)
		let snapshot = PACertificateDiagnosticsSnapshot(
			teamName: freeTeam.name,
			teamID: freeTeam.teamID,
			accountType: .free,
			sessionStatus: "Signed in",
			sessionExpiry: nil,
			lastInventoryRefresh: nil,
			inventoryCount: 2,
			identities: [],
			profiles: [],
			state: diagnostics.snapshot()
		)
		let report = PACertificateDiagnosticsReport.make(from: snapshot)
		XCTAssertFalse(report.contains("user@example.com"))
		XCTAssertFalse(report.contains("hunter2"))
		XCTAssertFalse(report.contains("SECRETTOKEN"))
		XCTAssertTrue(report.contains("[redacted]"))
		XCTAssertTrue(report.contains("7460"))
		XCTAssertTrue(report.contains("Personal Team"))

		// Sanitization also strips long blobs that could be tokens.
		let blob = String(repeating: "A", count: 64)
		XCTAssertFalse(PACertificateErrorHandler.sanitize("token \(blob)").contains(blob))
	}

	// MARK: - 16. .p12 export and import validation round trip

	func test16_PKCS12ExportAndImportValidation() async throws {
		guard FileManager.default.isExecutableFile(atPath: "/usr/bin/openssl") else {
			throw XCTSkip("openssl is not available")
		}

		// A real RSA key from Security.framework, wrapped as PKCS#8 for openssl.
		var keyError: Unmanaged<CFError>?
		let attributes: [String: Any] = [
			kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
			kSecAttrKeySizeInBits as String: 2048,
			kSecAttrIsPermanent as String: false
		]
		let privateKey = try XCTUnwrap(
			SecKeyCreateRandomKey(attributes as CFDictionary, &keyError) as SecKey?,
			"Could not create a test RSA key: \(String(describing: keyError))"
		)
		let pkcs1 = try XCTUnwrap(SecKeyCopyExternalRepresentation(privateKey, &keyError) as Data?)
		let pkcs8 = TestDER.pkcs8(fromPKCS1: pkcs1)
		let keyPEM = "-----BEGIN PRIVATE KEY-----\n\(pkcs8.base64EncodedString(options: [.lineLength64Characters]))\n-----END PRIVATE KEY-----\n"

		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PortalP12Test-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }

		let keyURL = directory.appendingPathComponent("key.pem")
		let certURL = directory.appendingPathComponent("cert.der")
		try Data(keyPEM.utf8).write(to: keyURL)

		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
		process.arguments = [
			"req", "-x509", "-new", "-key", keyURL.path,
			"-outform", "DER", "-out", certURL.path,
			"-subj", "/CN=Portal Test Certificate", "-days", "30"
		]
		let errorPipe = Pipe()
		process.standardError = errorPipe
		process.standardOutput = Pipe()
		try process.run()
		process.waitUntilExit()
		let stderr = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
		XCTAssertEqual(process.terminationStatus, 0, "openssl failed: \(stderr)")

		let certDER = try Data(contentsOf: certURL)
		let serial = try XCTUnwrap(PACertificateIdentityResolver.certificateSerialNumber(certificateData: certDER))
		let validity = try XCTUnwrap(PACertificateIdentityResolver.certificateValidity(certificateData: certDER))
		let notBefore = try XCTUnwrap(validity.notBefore)
		let notAfter = try XCTUnwrap(validity.notAfter)
		XCTAssertLessThan(notBefore, Date())
		XCTAssertGreaterThan(notAfter, Date().addingTimeInterval(20 * 24 * 60 * 60))
		XCTAssertLessThan(notAfter, Date().addingTimeInterval(40 * 24 * 60 * 60))

		// Export with the hand-written PKCS#12 writer.
		let exportPassword = "StrongExportPass123"
		let p12 = try PAPKCS12Writer.makePKCS12(
			certificateDER: certDER,
			privateKeyPKCS1: pkcs1,
			password: exportPassword,
			friendlyName: "Portal Test Certificate"
		)
		XCTAssertGreaterThan(p12.count, 500)

		// The system PKCS#12 importer accepts the file and finds a usable
		// identity. A wrong password is rejected.
		func importItems(password: String) -> (OSStatus, [[String: Any]]) {
			var items: CFArray?
			let options: [String: Any] = [kSecImportExportPassphrase as String: password]
			let status = SecPKCS12Import(p12 as CFData, options as CFDictionary, &items)
			return (status, (items as? [[String: Any]]) ?? [])
		}
		let wrong = importItems(password: "wrong-password")
		XCTAssertNotEqual(wrong.0, errSecSuccess)
		let (status, items) = importItems(password: exportPassword)
		XCTAssertEqual(status, errSecSuccess)
		let identityRef = try XCTUnwrap(items.first?[kSecImportItemIdentity as String])
		let secIdentity = identityRef as! SecIdentity
		var exportedKey: SecKey?
		XCTAssertEqual(SecIdentityCopyPrivateKey(secIdentity, &exportedKey), errSecSuccess)
		let key = try XCTUnwrap(exportedKey)
		XCTAssertTrue(PACertificateIdentityResolver.verifyKeyPair(privateKey: key, certificateDER: certDER))
		XCTAssertEqual(PACertificateIdentityResolver.publicKeyFingerprint(privateKey: privateKey),
		               PACertificateIdentityResolver.publicKeyFingerprint(certificateData: certDER))

		// Import validation against the selected team's Apple certificate list.
		let diagnostics = makeDiagnostics()
		let listed = makeCert(
			serial: serial,
			expiration: notAfter,
			certificateData: certDER
		)
		let backend = MockDeveloperBackend(certificates: [listed])
		let service = PACertificateService(backend: backend, diagnostics: diagnostics)
		let importExport = PACertificateIdentityImportExport(service: service, diagnostics: diagnostics)
		let validated = try await importExport.validate(data: p12, password: exportPassword, team: freeTeam)
		XCTAssertEqual(validated.validation.certificateSerialNumber, serial)
		XCTAssertEqual(validated.validation.teamID, freeTeam.teamID)
		XCTAssertFalse(validated.validation.publicKeyFingerprint.isEmpty)

		// Wrong password through the import validation path.
		do {
			_ = try await importExport.validate(data: p12, password: "incorrect", team: freeTeam)
			XCTFail("Expected the wrong password to fail")
		} catch let error as PACertificateError {
			if case .importFailed = error {} else {
				XCTFail("Expected importFailed, got \(error)")
			}
		}

		// A certificate that is not in the selected team's list is refused.
		await backend.setCertificates([])
		do {
			_ = try await importExport.validate(data: p12, password: exportPassword, team: freeTeam)
			XCTFail("Expected a team mismatch to fail")
		} catch let error as PACertificateError {
			if case .invalidSigningIdentity = error {} else {
				XCTFail("Expected invalidSigningIdentity, got \(error)")
			}
		}

		// A short export password is refused before any key is exported.
		do {
			_ = try await importExport.exportPKCS12(
				certificate: listed,
				keyFileURL: keyURL,
				keyPassword: "",
				exportPassword: "short"
			)
			XCTFail("Expected a short export password to fail")
		} catch let error as PACertificateError {
			if case .exportFailed = error {} else {
				XCTFail("Expected exportFailed, got \(error)")
			}
		}
	}
}

// MARK: - Test helpers

private actor ImpactRecorder {
	private(set) var impact: PARemoteRevocationLocalImpact?
	private(set) var count = 0

	@discardableResult
	func record(_ value: PARemoteRevocationLocalImpact) -> PARemoteRevocationLocalImpact {
		impact = value
		count += 1
		return value
	}
}

private actor LocalIdentityBox {
	private var identity: PALocalSigningIdentity

	init(identity: PALocalSigningIdentity) {
		self.identity = identity
	}

	func markRevoked() -> PALocalSigningIdentity {
		identity.isRevoked = true
		return identity
	}

	func current() -> PALocalSigningIdentity {
		identity
	}
}
