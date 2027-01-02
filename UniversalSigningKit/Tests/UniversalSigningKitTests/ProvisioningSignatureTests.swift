import XCTest
@testable import UniversalSigningKit

final class ProvisioningSignatureTests: XCTestCase {

    // MARK: Fixtures

    private func makeProfileInfo(name: String = "USK Signed Profile") -> [String: Any] {
        [
            "UUID": "11111111-2222-3333-4444-555555555555",
            "Name": name,
            "AppIDName": "Example",
            "TeamIdentifier": ["ABCDE12345"],
            "TeamName": "Example Team",
            "ApplicationIdentifierPrefix": ["ABCDE12345"],
            "CreationDate": Date(timeIntervalSince1970: 1_700_000_000),
            "ExpirationDate": Date(timeIntervalSince1970: 1_800_000_000),
            "Platform": ["iOS"],
            "ProvisionedDevices": ["00008110-000123456789ABCD"],
            "ProvisionsAllDevices": false,
            "DeveloperCertificates": [Data("CERT".utf8)],
            "Entitlements": [
                "application-identifier": "ABCDE12345.com.example.app",
                "get-task-allow": true
            ],
            "IsXcodeManaged": false,
            "Version": 1
        ]
    }

    /// Generates a self-signed SecIdentity with openssl for synthetic CMS tests.
    /// Skips when openssl or the PKCS#12 importer is unavailable.
    private func makeTestIdentity(prefix: String) throws -> USKCertificateIdentity {
        #if !os(macOS)
        throw XCTSkip("openssl fixture generation is macOS-only in this test")
        #else
        let dir = try Fixtures.makeTempDirectory(prefix: prefix)
        let key = dir.appendingPathComponent("key.pem")
        let cert = dir.appendingPathComponent("cert.pem")
        let p12 = dir.appendingPathComponent("cert.p12")
        func runOpenSSL(_ args: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["openssl"] + args
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do { try process.run() } catch { throw XCTSkip("openssl is not available") }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                throw XCTSkip("openssl failed: \(output.prefix(200))")
            }
        }
        try runOpenSSL(["req", "-x509", "-newkey", "rsa:2048", "-keyout", key.path, "-out", cert.path,
                        "-days", "30", "-nodes", "-subj", "/CN=USK Profile Signer/O=Test Team/OU=ABCDE12345"])
        try runOpenSSL(["pkcs12", "-export", "-out", p12.path, "-inkey", key.path, "-in", cert.path, "-passout", "pass:usk-test"])
        do {
            return try USKCertificateImporter.importPKCS12(data: try Data(contentsOf: p12), password: "usk-test")
        } catch {
            throw XCTSkip("System PKCS#12 import is unavailable in this test host: \(error.localizedDescription)")
        }
        #endif
    }

    // MARK: Verifier tests

    func testPlainPropertyListIsReportedUnsigned() throws {
        let plist = try Fixtures.profilePlistData(makeProfileInfo())
        let result = USKProvisioningSignatureVerifier.verify(profileData: plist)
        XCTAssertEqual(result.status, .unsigned)
        XCTAssertFalse(result.signatureValid)
        XCTAssertFalse(result.chainTrusted)
        XCTAssertFalse(result.isTrusted)
        XCTAssertNil(result.signerCommonName)
        XCTAssertFalse(result.reason.isEmpty)
    }

    func testGarbageDataIsReportedInvalidStructureWithoutCrashing() {
        let result = USKProvisioningSignatureVerifier.verify(profileData: Data("this is not a profile".utf8))
        XCTAssertEqual(result.status, .invalidStructure)
        XCTAssertFalse(result.signatureValid)
        XCTAssertFalse(result.chainTrusted)
    }

    func testEmptyDataIsReportedInvalidStructure() {
        let result = USKProvisioningSignatureVerifier.verify(profileData: Data())
        XCTAssertEqual(result.status, .invalidStructure)
        XCTAssertFalse(result.signatureValid)
        XCTAssertFalse(result.chainTrusted)
    }

    func testTruncatedCMSSignatureDoesNotCrash() throws {
        let plist = try Fixtures.profilePlistData(makeProfileInfo())
        let fake = Data([0x30, 0x82, 0x01, 0x00, 0x06, 0x09, 0x2A, 0x86, 0x48]) + plist
        let result = USKProvisioningSignatureVerifier.verify(profileData: fake)
        XCTAssertFalse(result.signatureValid)
        XCTAssertFalse(result.chainTrusted)
        XCTAssertNotEqual(result.status, .validTrusted)
    }

    func testSyntheticCMSIsValidButNotTrusted() throws {
        let identity = try makeTestIdentity(prefix: "USKProfileSigValid")
        let plist = try Fixtures.profilePlistData(makeProfileInfo())
        let cms = try USKCMS.signDetached(content: plist, identity: identity.identity)
        // Detached CMS followed by the plist, as a profile file is stored.
        let profileData = cms + plist

        let result = USKProvisioningSignatureVerifier.verify(profileData: profileData)
        XCTAssertEqual(result.status, .validUntrusted, result.reason)
        XCTAssertTrue(result.signatureValid)
        XCTAssertFalse(result.chainTrusted)
        XCTAssertFalse(result.isTrusted)
        XCTAssertEqual(result.signerCommonName, "USK Profile Signer")
        XCTAssertEqual(result.teamIdentifier, "ABCDE12345")
        XCTAssertTrue(result.reason.contains("not trusted"))

        // The parser can still read the signed file.
        let parsed = try USKProvisioningParser.parse(data: profileData)
        XCTAssertEqual(parsed.uuid, "11111111-2222-3333-4444-555555555555")
        // The profile-level convenience uses rawData.
        XCTAssertEqual(USKProvisioningSignatureVerifier.verify(profile: parsed).status, .validUntrusted)
    }

    func testTamperedPropertyListIsDetected() throws {
        let identity = try makeTestIdentity(prefix: "USKProfileSigTamper")
        let originalPlist = try Fixtures.profilePlistData(makeProfileInfo(name: "Original Profile"))
        let tamperedInfo = makeProfileInfo(name: "Tampered Profile")
        let tamperedPlist = try Fixtures.profilePlistData(tamperedInfo)
        XCTAssertNotEqual(originalPlist, tamperedPlist)

        let cms = try USKCMS.signDetached(content: originalPlist, identity: identity.identity)

        // Valid pair first, to prove the verifier accepts the untampered data.
        let valid = USKProvisioningSignatureVerifier.verify(profileData: cms + originalPlist)
        XCTAssertTrue(valid.signatureValid, valid.reason)

        // Same CMS with an edited plist must fail the digest check.
        let tampered = USKProvisioningSignatureVerifier.verify(profileData: cms + tamperedPlist)
        XCTAssertEqual(tampered.status, .invalidSignature, tampered.reason)
        XCTAssertFalse(tampered.signatureValid)
        XCTAssertFalse(tampered.chainTrusted)
        XCTAssertTrue(tampered.reason.lowercased().contains("modified") || tampered.reason.lowercased().contains("digest"))
        XCTAssertEqual(tampered.signerCommonName, "USK Profile Signer")
    }

    func testAppleTrustStoreHasEmbeddedRoots() {
        let roots = USKAppleTrustStore.rootCertificates
        let intermediates = USKAppleTrustStore.intermediateCertificates
        XCTAssertGreaterThanOrEqual(roots.count, 2)
        XCTAssertGreaterThanOrEqual(intermediates.count, 3)
        let names = roots.compactMap { SecCertificateCopySubjectSummary($0) as String? }
        XCTAssertTrue(names.contains { $0.contains("Apple Root CA") }, "\(names)")
    }

    // MARK: Device registration tests

    func testDeviceRegistrationValidationAndNormalisation() {
        // Modern UDID: lower-case, with surrounding whitespace.
        let modern = USKDeviceRegistration(kind: .iOS, identifier: "  00008110-000123456789abcd\n")
        XCTAssertNotNil(modern)
        XCTAssertEqual(modern?.identifier, "00008110-000123456789ABCD")
        XCTAssertEqual(modern?.compactIdentifier, "00008110000123456789ABCD")
        XCTAssertEqual(modern?.rawIdentifier, "00008110-000123456789abcd")

        // Legacy UDID: 40 hex characters.
        let legacyHex = String(repeating: "a", count: 40)
        let legacy = USKDeviceRegistration(kind: .visionOS, identifier: legacyHex)
        XCTAssertEqual(legacy?.identifier, String(repeating: "A", count: 40))

        // Internal whitespace is removed before validation.
        let spaced = USKDeviceRegistration(kind: .tvOS, identifier: "00008110 - 000123456789ABCD")
        XCTAssertEqual(spaced?.identifier, "00008110-000123456789ABCD")

        // Invalid identifiers are rejected.
        XCTAssertNil(USKDeviceRegistration(kind: .iOS, identifier: ""))
        XCTAssertNil(USKDeviceRegistration(kind: .iOS, identifier: "NOT-A-UDID"))
        XCTAssertNil(USKDeviceRegistration(kind: .watchOS, identifier: String(repeating: "F", count: 39)))
        XCTAssertNil(USKDeviceRegistration(kind: .iOS, identifier: "00008110-000123456789ABCD-EXTRA"))
        XCTAssertNil(USKDeviceRegistration(kind: .iOS, identifier: "0000811-000123456789ABCD"))
        XCTAssertNil(USKDeviceRegistration(kind: .iOS, identifier: "00008110-000123456789ABCG"))

        XCTAssertThrowsError(try USKDeviceRegistration(kind: .iOS, rawIdentifier: "bad")) { error in
            XCTAssertEqual((error as? USKError)?.category, .missingDeviceAuthorization)
        }

        for kind in USKDeviceRegistrationKind.allCases {
            let value = USKDeviceRegistration(kind: kind, identifier: "00008220-001234567890ABCD")
            XCTAssertNotNil(value, "\(kind)")
            XCTAssertEqual(value?.kind, kind)
        }
    }

    func testProfileCoversDeviceForRightPlatform() {
        let registration = USKDeviceRegistration(kind: .iOS, identifier: "00008110-000123456789ABCD")!
        let profile = Fixtures.makeProfile(devices: ["  00008110-000123456789abcd "])
        XCTAssertTrue(profile.coversDevice(registration))
        XCTAssertTrue(registration.isCovered(by: profile))
        // Raw helper accepts mixed case too.
        XCTAssertTrue(profile.coversDevice(identifier: "00008110-000123456789abcd", kind: .iOS))

        // Watch app profiles are iOS-platform profiles that list the watch UDID.
        let watchProfile = Fixtures.makeProfile(devices: ["00008110-000123456789ABCD"])
        let watch = USKDeviceRegistration(kind: .watchOS, identifier: "00008110-000123456789ABCD")!
        XCTAssertTrue(watch.isCovered(by: watchProfile))

        // Not listed.
        let other = USKDeviceRegistration(kind: .iOS, identifier: "00008220-001234567890ABCD")!
        XCTAssertFalse(profile.coversDevice(other))

        // Wrong platform: an iOS-only profile does not cover a tvOS device even
        // when the identifier string matches.
        let tv = USKDeviceRegistration(kind: .tvOS, identifier: "00008110-000123456789ABCD")!
        XCTAssertFalse(tv.isCovered(by: profile))

        // A tvOS profile covers a tvOS device.
        let tvProfile = makeProfile(applicationIdentifier: "ABCDE12345.com.example.tvapp", platforms: ["tvOS"], devices: ["00008110-000123456789ABCD"])
        XCTAssertTrue(tv.isCovered(by: tvProfile))
        XCTAssertFalse(registration.isCovered(by: tvProfile))

        // visionOS profiles may use either visionOS or xrOS platform names.
        let visionProfile = makeProfile(applicationIdentifier: "ABCDE12345.com.example.visionapp", platforms: ["xrOS"], devices: ["00008110-000123456789ABCD"])
        let vision = USKDeviceRegistration(kind: .visionOS, identifier: "00008110-000123456789ABCD")!
        XCTAssertTrue(vision.isCovered(by: visionProfile))

        // ProvisionsAllDevices covers every platform the profile supports.
        let all = Fixtures.makeProfile(devices: nil, provisionsAllDevices: true)
        XCTAssertTrue(registration.isCovered(by: all))
        XCTAssertFalse(tv.isCovered(by: all))

        // Nominal-device profile without a device list covers nothing.
        let distribution = Fixtures.makeProfile(devices: nil, provisionsAllDevices: false, getTaskAllow: false)
        XCTAssertFalse(registration.isCovered(by: distribution))
    }

    func testRegistrationsInProfileAndTypedAuthorization() throws {
        let profile = Fixtures.makeProfile(devices: ["00008110-000123456789ABCD", "not-a-udid"])
        let registrations = USKDeviceRegistration.registrations(in: profile, kind: .iOS)
        XCTAssertEqual(registrations.count, 1)
        XCTAssertEqual(registrations.first?.identifier, "00008110-000123456789ABCD")

        let good = USKDeviceRegistration(kind: .iOS, identifier: "00008110-000123456789ABCD")!
        try USKDeviceAuthorizationValidator.validate(profile: profile, registration: good)

        let missing = USKDeviceRegistration(kind: .iOS, identifier: "00008220-001234567890ABCD")!
        XCTAssertThrowsError(try USKDeviceAuthorizationValidator.validate(profile: profile, registration: missing)) { error in
            let usk = error as? USKError
            XCTAssertEqual(usk?.category, .missingDeviceAuthorization)
            XCTAssertTrue(usk?.message.contains("does not authorize") == true)
        }

        // Platform mismatch reports a platform message.
        let tv = USKDeviceRegistration(kind: .tvOS, identifier: "00008110-000123456789ABCD")!
        XCTAssertThrowsError(try USKDeviceAuthorizationValidator.validate(profile: profile, registration: tv)) { error in
            let usk = error as? USKError
            XCTAssertEqual(usk?.category, .missingDeviceAuthorization)
            XCTAssertTrue(usk?.message.contains("platform") == true)
        }

        // A distribution profile without a device list is rejected with a clear message.
        let distribution = Fixtures.makeProfile(devices: nil)
        XCTAssertThrowsError(try USKDeviceAuthorizationValidator.validate(profile: distribution, registration: good)) { error in
            XCTAssertTrue((error as? USKError)?.message.contains("does not list devices") == true)
        }
    }

    // MARK: Helper

    private func makeProfile(
        applicationIdentifier: String,
        platforms: [String],
        devices: [String]?
    ) -> USKProvisioningProfile {
        USKProvisioningProfile(
            uuid: UUID().uuidString,
            name: "Test Profile",
            appIDName: "Test",
            teamIdentifiers: ["ABCDE12345"],
            teamName: "Test Team",
            applicationIdentifierPrefix: ["ABCDE12345"],
            creationDate: Date().addingTimeInterval(-3600),
            expirationDate: Date().addingTimeInterval(86_400 * 30),
            platforms: platforms,
            provisionedDevices: devices,
            provisionsAllDevices: false,
            developerCertificates: [Data("CERT".utf8)],
            entitlements: ["application-identifier": .string(applicationIdentifier), "get-task-allow": .bool(true)],
            isXcodeManaged: false,
            timeToLive: 30,
            rawData: Data("PROFILE".utf8)
        )
    }
}
