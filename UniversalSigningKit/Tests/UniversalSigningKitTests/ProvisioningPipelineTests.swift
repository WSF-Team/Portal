import XCTest
@testable import UniversalSigningKit

/// End-to-end tests for the provisioning pipeline: parsed profiles carry the
/// CMS verification result, and validation + profile matching use the
/// signature result and the typed device registration checks.
final class ProvisioningPipelineTests: XCTestCase {

    private func makeProfileInfo(
        name: String = "USK Pipeline Profile",
        certificates: [Data] = [Data("CERT".utf8)],
        devices: [String] = ["00008110-000123456789ABCD"]
    ) -> [String: Any] {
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
            "ProvisionedDevices": devices,
            "ProvisionsAllDevices": false,
            "DeveloperCertificates": certificates,
            "Entitlements": [
                "application-identifier": "ABCDE12345.com.example.app",
                "get-task-allow": true
            ],
            "IsXcodeManaged": false,
            "Version": 1
        ]
    }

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
                        "-days", "30", "-nodes", "-subj", "/CN=USK Pipeline Signer/O=Test Team/OU=ABCDE12345"])
        try runOpenSSL(["pkcs12", "-export", "-out", p12.path, "-inkey", key.path, "-in", cert.path, "-passout", "pass:usk-test"])
        do {
            return try USKCertificateImporter.importPKCS12(data: try Data(contentsOf: p12), password: "usk-test")
        } catch {
            throw XCTSkip("System PKCS#12 import is unavailable in this test host: \(error.localizedDescription)")
        }
        #endif
    }

    func testUnsignedParsedProfileIsAttachedAndRejected() throws {
        let plist = try Fixtures.profilePlistData(makeProfileInfo())
        let profile = try USKProvisioningParser.parse(data: plist)
        XCTAssertEqual(profile.signatureVerification?.status, .unsigned)

        XCTAssertThrowsError(try USKProvisioningValidator.validate(profile)) { error in
            let usk = error as? USKError
            XCTAssertEqual(usk?.category, .invalidProvisioningProfile)
            XCTAssertTrue(usk?.message.contains("not signed") == true)
        }

        let identity = try makeTestIdentity(prefix: "USKPipelineUnsigned")
        XCTAssertThrowsError(try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.example.app",
            platform: .iOS,
            certificate: identity,
            profiles: [profile]
        )) { error in
            let usk = error as? USKError
            XCTAssertEqual(usk?.category, .invalidProvisioningProfile)
            XCTAssertTrue(usk?.diagnosticDetail?.contains("not signed") == true, usk?.diagnosticDetail ?? "")
        }
    }

    func testSignedProfilePassesValidationAndMatchingButStaysUntrusted() throws {
        let identity = try makeTestIdentity(prefix: "USKPipelineSigned")
        let plist = try Fixtures.profilePlistData(makeProfileInfo(certificates: [identity.certificateData]))
        let cms = try USKCMS.signDetached(content: plist, identity: identity.identity)
        let profile = try USKProvisioningParser.parse(data: cms + plist)

        XCTAssertEqual(profile.signatureVerification?.status, .validUntrusted)
        XCTAssertTrue(profile.signatureVerification?.signatureValid == true)
        XCTAssertFalse(profile.signatureVerification?.chainTrusted == true)
        XCTAssertNoThrow(try USKProvisioningValidator.validate(profile))

        // Lower-case UDID with surrounding whitespace still matches.
        let match = try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.example.app",
            platform: .iOS,
            certificate: identity,
            profiles: [profile],
            requiredDeviceIDs: ["  00008110-000123456789abcd  "]
        )
        XCTAssertEqual(match.profile.uuid, profile.uuid)

        // An Apple TV device check against an iOS-only profile is rejected by
        // the typed registration check.
        XCTAssertThrowsError(try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.example.app",
            platform: .tvOS,
            certificate: identity,
            profiles: [profile],
            requiredDeviceIDs: ["00008110-000123456789ABCD"]
        ))
    }

    func testTamperedProfileIsRejectedByValidationAndMatching() throws {
        let identity = try makeTestIdentity(prefix: "USKPipelineTamper")
        let originalPlist = try Fixtures.profilePlistData(makeProfileInfo(name: "Original", certificates: [identity.certificateData]))
        let tamperedPlist = try Fixtures.profilePlistData(makeProfileInfo(name: "Tampered", certificates: [identity.certificateData]))
        let cms = try USKCMS.signDetached(content: originalPlist, identity: identity.identity)
        let profile = try USKProvisioningParser.parse(data: cms + tamperedPlist)

        XCTAssertEqual(profile.signatureVerification?.status, .invalidSignature)
        XCTAssertThrowsError(try USKProvisioningValidator.validate(profile)) { error in
            let usk = error as? USKError
            XCTAssertEqual(usk?.category, .invalidProvisioningProfile)
            XCTAssertTrue(usk?.message.contains("signature is invalid") == true)
        }
        XCTAssertThrowsError(try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.example.app",
            platform: .iOS,
            certificate: identity,
            profiles: [profile]
        )) { error in
            XCTAssertTrue((error as? USKError)?.diagnosticDetail?.contains("signature invalid") == true)
        }
    }

    func testDeviceRegistrationCoverageAndNormalization() throws {
        let profile = Fixtures.makeProfile(devices: ["00008110-000123456789ABCD"])
        XCTAssertTrue(profile.containsDevice("  00008110-000123456789abcd "))
        XCTAssertTrue(profile.containsDevice("00008110000123456789ABCD"))
        XCTAssertFalse(profile.containsDevice("00008110-FFFFFFFFFFFFFFFF"))

        let registration = try USKDeviceRegistration(kind: .iOS, rawIdentifier: "00008110-000123456789abcd")
        XCTAssertEqual(registration.identifier, "00008110-000123456789ABCD")
        XCTAssertTrue(registration.isCovered(by: profile))
        // The fixture profile is iOS-only, so a tvOS registration must fail.
        let tvRegistration = try USKDeviceRegistration(kind: .tvOS, rawIdentifier: "00008110-000123456789ABCD")
        XCTAssertFalse(tvRegistration.isCovered(by: profile))
        XCTAssertThrowsError(try USKDeviceAuthorizationValidator.validate(profile: profile, registration: tvRegistration))
    }
}
