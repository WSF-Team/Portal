import XCTest
@testable import UniversalSigningKit

final class ProvisioningAndEntitlementTests: XCTestCase {
    func testParseProvisioningProfileFromPlist() throws {
        let info: [String: Any] = [
            "UUID": "11111111-2222-3333-4444-555555555555",
            "Name": "My Profile",
            "AppIDName": "Example",
            "TeamIdentifier": ["ABCDE12345"],
            "TeamName": "Example Team",
            "ApplicationIdentifierPrefix": ["ABCDE12345"],
            "CreationDate": Date(timeIntervalSince1970: 1_700_000_000),
            "ExpirationDate": Date(timeIntervalSince1970: 1_800_000_000),
            "Platform": ["iOS"],
            "ProvisionedDevices": ["IPHONE-UDID", "WATCH-UDID"],
            "ProvisionsAllDevices": false,
            "DeveloperCertificates": [Data("CERT".utf8)],
            "Entitlements": [
                "application-identifier": "ABCDE12345.com.example.app",
                "get-task-allow": true,
                "keychain-access-groups": ["ABCDE12345.*"]
            ],
            "IsXcodeManaged": false,
            "TimeToLive": 30,
            "Version": 1
        ]
        let data = try Fixtures.profilePlistData(info)
        let profile = try USKProvisioningParser.parse(data: data)
        XCTAssertEqual(profile.uuid, "11111111-2222-3333-4444-555555555555")
        XCTAssertEqual(profile.name, "My Profile")
        XCTAssertEqual(profile.teamIdentifiers, ["ABCDE12345"])
        XCTAssertEqual(profile.applicationIdentifier, "ABCDE12345.com.example.app")
        XCTAssertEqual(profile.provisionedDevices, ["IPHONE-UDID", "WATCH-UDID"])
        XCTAssertFalse(profile.isWildcard)
        XCTAssertTrue(profile.matchesBundleIdentifier("com.example.app"))
        XCTAssertFalse(profile.matchesBundleIdentifier("com.other.app"))
        XCTAssertTrue(profile.includesCertificate(Data("CERT".utf8)))
        XCTAssertEqual(profile.entitlements["get-task-allow"]?.boolValue, true)
    }

    func testWildcardMatchingAndExpiration() throws {
        let wildcard = Fixtures.makeProfile(applicationIdentifier: "ABCDE12345.com.example.*")
        XCTAssertTrue(wildcard.isWildcard)
        XCTAssertTrue(wildcard.matchesBundleIdentifier("com.example.app"))
        XCTAssertTrue(wildcard.matchesBundleIdentifier("com.example.app.watchkitapp"))
        XCTAssertFalse(wildcard.matchesBundleIdentifier("com.other.app"))

        let expired = Fixtures.makeProfile(expiration: Date().addingTimeInterval(-60))
        XCTAssertTrue(expired.isExpired)
        XCTAssertThrowsError(try USKProvisioningValidator.validate(expired)) { error in
            XCTAssertEqual((error as? USKError)?.category, .expiredProvisioningProfile)
        }
    }

    func testDeviceAuthorization() throws {
        let profile = Fixtures.makeProfile(devices: ["IPHONE-UDID", "WATCH-UDID"])
        try USKDeviceAuthorizationValidator.validate(profile: profile, requiredDeviceIDs: ["WATCH-UDID"])
        XCTAssertThrowsError(try USKDeviceAuthorizationValidator.validate(profile: profile, requiredDeviceIDs: ["OTHER-WATCH"], bundleIdentifier: "com.example.app.watchkitapp")) { error in
            let wsk = error as? USKError
            XCTAssertEqual(wsk?.category, .missingDeviceAuthorization)
            XCTAssertTrue(wsk?.message.contains("does not authorize") == true)
        }
        let allDevices = Fixtures.makeProfile(devices: nil, provisionsAllDevices: true)
        try USKDeviceAuthorizationValidator.validate(profile: allDevices, requiredDeviceIDs: ["ANYTHING"])
    }

    func testProfileMatchingPrefersExactAndRejectsMismatches() throws {
        let exact = Fixtures.makeProfile(uuid: "exact", applicationIdentifier: "ABCDE12345.com.example.app")
        let wildcard = Fixtures.makeProfile(uuid: "wildcard", applicationIdentifier: "ABCDE12345.com.example.*")
        let wrongTeam = Fixtures.makeProfile(uuid: "other", team: "ZZZZZ99999", applicationIdentifier: "ZZZZZ99999.com.example.app")
        let expired = Fixtures.makeProfile(uuid: "expired", expiration: Date().addingTimeInterval(-10))
        let descriptor = USKCertificateDescriptor(certificateData: Data("CERT".utf8), teamIdentifier: "ABCDE12345")

        let match = try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.example.app",
            platform: .iOS,
            certificate: descriptor,
            profiles: [wildcard, wrongTeam, expired, exact]
        )
        XCTAssertEqual(match.profile.uuid, "exact")

        let wildcardMatch = try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.example.other",
            platform: .iOS,
            certificate: descriptor,
            profiles: [wildcard, wrongTeam, expired]
        )
        XCTAssertEqual(wildcardMatch.profile.uuid, "wildcard")

        XCTAssertThrowsError(try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.unrelated.app",
            platform: .iOS,
            certificate: descriptor,
            profiles: [exact]
        )) { error in
            XCTAssertEqual((error as? USKError)?.category, .invalidProvisioningProfile)
        }

        // Certificate not present in the profile is rejected.
        let otherCert = USKCertificateDescriptor(certificateData: Data("OTHER".utf8), teamIdentifier: "ABCDE12345")
        XCTAssertThrowsError(try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.example.app",
            platform: .iOS,
            certificate: otherCert,
            profiles: [exact]
        ))
    }

    func testEntitlementNormalizationAndResolution() throws {
        let profile = Fixtures.makeProfile(applicationIdentifier: "ABCDE12345.com.example.app")
        let requested: USKEntitlementDictionary = [
            "get-task-allow": .bool(true),
            "aps-environment": .string("development"),
            "com.apple.developer.healthkit": .bool(true),
            "keychain-access-groups": .array([.string("ABCDE12345.*")])
        ]
        let resolution = try USKEntitlementResolver.resolve(
            bundleIdentifier: "com.example.app",
            teamIdentifier: "ABCDE12345",
            profile: profile,
            requested: requested
        )
        XCTAssertEqual(resolution.finalEntitlements["application-identifier"]?.stringValue, "ABCDE12345.com.example.app")
        XCTAssertEqual(resolution.finalEntitlements["aps-environment"]?.stringValue, "development")
        XCTAssertTrue(resolution.authorized.contains("get-task-allow"))
        // HealthKit is not in the profile, so it must be removed and reported.
        XCTAssertTrue(resolution.removed.contains("com.apple.developer.healthkit"))
        XCTAssertNil(resolution.finalEntitlements["com.apple.developer.healthkit"])

        let engine = USKCapabilityCompatibilityEngine()
        let issues = engine.issues(resolution: resolution)
        XCTAssertTrue(issues.contains { $0.key == "com.apple.developer.healthkit" })

        // Bundle identifier mismatch fails hard.
        XCTAssertThrowsError(try USKEntitlementResolver.resolve(
            bundleIdentifier: "com.example.other",
            teamIdentifier: "ABCDE12345",
            profile: profile,
            requested: [:]
        )) { error in
            XCTAssertEqual((error as? USKError)?.category, .bundleIdentifierMismatch)
        }
    }

    func testEntitlementPlistRoundTrip() throws {
        let entitlements: USKEntitlementDictionary = [
            "application-identifier": .string("TEAM.bundle"),
            "get-task-allow": .bool(true),
            "com.apple.security.application-groups": .array([.string("group.com.example")])
        ]
        let data = try USKEntitlementParser.plistData(from: entitlements)
        let parsed = try USKEntitlementParser.parse(plistData: data)
        XCTAssertEqual(parsed["get-task-allow"]?.boolValue, true)
        XCTAssertEqual(parsed["com.apple.security.application-groups"]?.arrayValue?.first?.stringValue, "group.com.example")
    }

    func testCertificateImporterRejectsBadData() {
        XCTAssertThrowsError(try USKCertificateImporter.importPKCS12(data: Data(), password: "x")) { error in
            XCTAssertEqual((error as? USKError)?.category, .invalidCertificate)
        }
        XCTAssertThrowsError(try USKCertificateImporter.importPKCS12(data: Data("not pkcs12".utf8), password: "x")) { error in
            XCTAssertEqual((error as? USKError)?.category, .invalidCertificate)
        }
    }

    func testExpirationMonitor() {
        let monitor = USKCertificateExpirationMonitor()
        let soon = Date().addingTimeInterval(3 * 86_400)
        let summary = USKCertificateSummary(id: "id", commonName: "Cert", teamIdentifier: "TEAM", organization: nil, serialNumber: "01", notBefore: nil, notAfter: soon, isImported: true)
        let warnings = monitor.warnings(for: [summary], withinDays: 30)
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue((2...3).contains(warnings.first?.daysRemaining ?? -1))
    }
}
