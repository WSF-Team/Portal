import XCTest
import UniversalSigningKit
import USKZsignEngine
import IOSSigningKit
import WatchSigningKit
import TVSigningKit
import VisionSigningKit

final class ZsignEngineTests: XCTestCase {
    private func appInfo(platforms: [String], bundleID: String, executable: String = "App", minimumOS: String = "16.0") -> [String: Any] {
        [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": executable,
            "CFBundleName": "Test",
            "CFBundleDisplayName": "Test",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "CFBundleSupportedPlatforms": platforms,
            "MinimumOSVersion": minimumOS
        ]
    }

    func testCapabilitiesAreHonest() {
        let caps = USKZsignCapabilities.current
        XCTAssertTrue(caps.supportsAdHocSigning)
        XCTAssertTrue(caps.supportsCertificateSigning)
        XCTAssertFalse(caps.supportsMultipleProvisioningProfiles)
        XCTAssertFalse(caps.providesInstallation)
        XCTAssertTrue(caps.notes.contains { $0.contains("one provisioning profile") })
        XCTAssertTrue(caps.notes.contains { $0.contains("never installs") })
    }

    func testPreflightRejectsMissingBundle() {
        let missing = URL(fileURLWithPath: "/tmp/does-not-exist-\(UUID().uuidString).app")
        let report = USKZsignPreflight.inspect(applicationURL: missing)
        XCTAssertFalse(report.isReady)
        XCTAssertEqual(report.errors.count, 1)
        XCTAssertThrowsError(try USKZsignEngineMissingProbe.sign(applicationURL: missing)) { error in
            XCTAssertNotNil(error as? USKZsignError)
        }
    }

    func testPreflightRejectsIncompleteCertificateCredential() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignPreflight")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("App.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: appInfo(platforms: ["iPhoneOS"], bundleID: "com.example.zstest"),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .iOS)
        )
        let credential = USKZsignCredential.pkcs12(
            certificateURL: dir.appendingPathComponent("missing.p12"),
            password: "secret",
            provisioningProfileURL: dir.appendingPathComponent("missing.mobileprovision")
        )
        let report = USKZsignPreflight.inspect(applicationURL: app, credential: credential)
        XCTAssertFalse(report.isReady)
        XCTAssertTrue(report.errors.contains { $0.message.contains("PKCS#12") })
    }

    private func profilePlistData(
        applicationIdentifier: String = "ABCDE12345.com.example.zsignprofile",
        platforms: [String] = ["iOS"],
        expiration: Date = Date().addingTimeInterval(86_400),
        entitlements: [String: Any]? = nil
    ) throws -> Data {
        var ent: [String: Any] = [
            "application-identifier": applicationIdentifier,
            "com.apple.developer.team-identifier": "ABCDE12345",
            "get-task-allow": true
        ]
        if let entitlements { ent.merge(entitlements) { _, new in new } }
        let info: [String: Any] = [
            "UUID": UUID().uuidString,
            "Name": "Zsign Test Profile",
            "TeamIdentifier": ["ABCDE12345"],
            "ApplicationIdentifierPrefix": ["ABCDE12345"],
            "CreationDate": Date().addingTimeInterval(-3600),
            "ExpirationDate": expiration,
            "Platform": platforms,
            "ProvisionedDevices": ["00008110-000123456789ABCD"],
            "ProvisionsAllDevices": false,
            "DeveloperCertificates": [Data("CERT".utf8)],
            "Entitlements": ent,
            "IsXcodeManaged": false,
            "Version": 1
        ]
        return try Fixtures.profilePlistData(info)
    }

    private func makeCertificateCredential(
        in dir: URL,
        profileData: Data,
        entitlements: [String: Any]? = nil
    ) throws -> USKZsignCredential {
        let p12 = dir.appendingPathComponent("cert.p12")
        try Data("dummy-p12".utf8).write(to: p12)
        let profile = dir.appendingPathComponent("profile.mobileprovision")
        try profileData.write(to: profile)
        var entitlementsURL: URL?
        if let entitlements {
            let url = dir.appendingPathComponent("entitlements.plist")
            let data = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
            try data.write(to: url)
            entitlementsURL = url
        }
        return .pkcs12(
            certificateURL: p12,
            password: "secret",
            provisioningProfileURL: profile,
            entitlementsURL: entitlementsURL
        )
    }

    private func makeProfileTestApp(in dir: URL, platforms: [String], executablePlatform: USKPlatform, minimumOS: String = "16.0", bundleID: String = "com.example.zsignprofile") throws -> URL {
        let app = dir.appendingPathComponent("ProfileApp.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: appInfo(platforms: platforms, bundleID: bundleID, minimumOS: minimumOS),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: executablePlatform)
        )
        return app
    }

    func testPreflightAcceptsMatchingProvisioningProfile() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignProfileOK")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try makeProfileTestApp(in: dir, platforms: ["iPhoneOS"], executablePlatform: .iOS)
        let credential = try makeCertificateCredential(
            in: dir,
            profileData: try profilePlistData(applicationIdentifier: "ABCDE12345.com.example.zsignprofile")
        )
        let report = USKZsignPreflight.inspect(applicationURL: app, credential: credential)
        XCTAssertTrue(report.errors.isEmpty, "Unexpected errors: \(report.errors.map(\.message))")
        XCTAssertTrue(report.warnings.contains { $0.message.contains("CMS") })
    }

    func testPreflightRejectsProfilesWithMismatchedBundleIDExpiryOrPlatform() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignProfileBad")
        defer { try? FileManager.default.removeItem(at: dir) }
        let iosApp = try makeProfileTestApp(in: dir, platforms: ["iPhoneOS"], executablePlatform: .iOS)

        let mismatch = try makeCertificateCredential(
            in: dir,
            profileData: try profilePlistData(applicationIdentifier: "ABCDE12345.com.example.other")
        )
        let mismatchReport = USKZsignPreflight.inspect(applicationURL: iosApp, credential: mismatch)
        XCTAssertTrue(mismatchReport.errors.contains { $0.message.contains("does not match the bundle identifier") })

        let expired = try makeCertificateCredential(
            in: dir,
            profileData: try profilePlistData(expiration: Date().addingTimeInterval(-60))
        )
        let expiredReport = USKZsignPreflight.inspect(applicationURL: iosApp, credential: expired)
        XCTAssertTrue(expiredReport.errors.contains { $0.message.contains("expired") })

        let tvDir = dir.appendingPathComponent("TV", isDirectory: true)
        try FileManager.default.createDirectory(at: tvDir, withIntermediateDirectories: true)
        let tvApp = try makeProfileTestApp(in: tvDir, platforms: ["AppleTVOS"], executablePlatform: .tvOS)
        let wrongPlatform = try makeCertificateCredential(in: tvDir, profileData: try profilePlistData(platforms: ["iOS"]))
        let platformReport = USKZsignPreflight.inspect(applicationURL: tvApp, credential: wrongPlatform)
        XCTAssertTrue(platformReport.errors.contains { $0.message.contains("does not match the app platform") })
    }

    func testPreflightRejectsEntitlementNotAllowedByProfile() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignProfileEnt")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try makeProfileTestApp(in: dir, platforms: ["iPhoneOS"], executablePlatform: .iOS)
        let credential = try makeCertificateCredential(
            in: dir,
            profileData: try profilePlistData(),
            entitlements: [
                "application-identifier": "ABCDE12345.com.example.zsignprofile",
                "get-task-allow": true,
                "com.apple.developer.healthkit": true
            ]
        )
        let report = USKZsignPreflight.inspect(applicationURL: app, credential: credential)
        XCTAssertTrue(report.errors.contains { $0.message.contains("does not allow the requested entitlement 'com.apple.developer.healthkit'") })
    }

    func testIOSSimulatorPackageAcceptedByIOSKit() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignIISim")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Sim.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: appInfo(platforms: ["iPhoneSimulator"], bundleID: "com.example.issim"),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .iOSSimulator)
        )
        let issues = try ISKZsignEngine.preflight(applicationURL: app)
        XCTAssertTrue(issues.filter { $0.severity == "error" }.isEmpty)
    }

    func testWatchSimulatorPackageAcceptedByWatchKit() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignWatchSim")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("WatchSim.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: appInfo(platforms: ["WatchSimulator"], bundleID: "com.example.watchsim", minimumOS: "9.0"),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .watchOSSimulator)
        )
        let blockers = try WSKZsignEngine.preflight(applicationURL: app)
        XCTAssertTrue(blockers.isEmpty)
        let graph = try USKBundleInspector.inspectPackage(at: app)
        XCTAssertTrue(WSKSimulatorSupport.isWatchSimulator(graph))
        XCTAssertEqual(WSKDiagnostics.summary(for: graph).bundleIdentifier, "com.example.watchsim")
    }

    func testTVSimulatorPackageAcceptedByTVKit() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignTVSim")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("TVSim.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: appInfo(platforms: ["AppleTVSimulator"], bundleID: "com.example.tvsim", minimumOS: "16.0"),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .tvOSSimulator)
        )
        let issues = try TSKZsignEngine.preflight(applicationURL: app)
        XCTAssertTrue(issues.filter { $0.severity == "error" }.isEmpty)
    }

    func testVisionSimulatorPackageAcceptedByVisionKit() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignVisionSim")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("VisionSim.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: appInfo(platforms: ["XRSimulator"], bundleID: "com.example.visionsim", minimumOS: "1.0"),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .visionOSSimulator)
        )
        let graph = try USKBundleInspector.inspectPackage(at: app)
        XCTAssertEqual(graph.packageKind, .simulatorApplication)
        XCTAssertEqual(graph.nodes[graph.rootID]?.platform, .visionOSSimulator)
        XCTAssertTrue(VSKSimulatorSupport.isVisionOSSimulator(graph))
        let issues = try VSKZsignEngine.preflight(applicationURL: app)
        XCTAssertTrue(issues.filter { $0.severity == "error" }.isEmpty)
    }

    func testCrossPlatformSignerRejectsWrongSimulatorSlice() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignCross")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("TVSim.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: appInfo(platforms: ["AppleTVSimulator"], bundleID: "com.example.tvsim", minimumOS: "16.0"),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .tvOSSimulator)
        )
        let iosIssues = try ISKZsignEngine.preflight(applicationURL: app)
        XCTAssertTrue(iosIssues.contains { $0.severity == "error" })
        let visionIssues = try VSKZsignEngine.preflight(applicationURL: app)
        XCTAssertTrue(visionIssues.contains { $0.severity == "error" })
    }

    func testProfilePlannersUsePlatformCorrectProfiles() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignPlanner")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("App.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: appInfo(platforms: ["iPhoneOS"], bundleID: "com.example.app"),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .iOS)
        )
        let watch = app.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: watch,
            info: Fixtures.watchInfo(bundleID: "com.example.app.watchkitapp", companion: "com.example.app"),
            executableName: "WatchApp",
            executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32)
        )
        let graph = try USKBundleInspector.inspectPackage(at: app)
        let requirements = WSKPackagingPlanner.profileRequirements(for: graph)
        XCTAssertTrue(requirements.contains { $0.bundleIdentifier == "com.example.app" && $0.profilePlatform == "iOS" })
        XCTAssertTrue(requirements.contains { $0.bundleIdentifier == "com.example.app.watchkitapp" && $0.profilePlatform == "watchOS" })
    }

    func testWatchExporterBuildsIPA() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignExport")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("WatchApp.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: Fixtures.watchInfo(bundleID: "com.example.watchonly", watchOnly: true),
            executableName: "WatchApp",
            executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32)
        )
        let destination = dir.appendingPathComponent("Out/WatchApp.ipa")
        let result = try await WSKExporter.export(applicationURL: app, format: .ipa, to: destination)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.url.path))
        XCTAssertGreaterThan(result.byteCount, 0)
        XCTAssertEqual(result.profileRequirementCount, 1)
    }

    func testDeviceInstallGuidesArePlatformSpecific() {
        XCTAssertTrue(TSKInstaller.deviceInstallSteps.contains { $0.contains("Remotes and Devices") })
        XCTAssertTrue(VSKInstaller.deviceInstallSteps.contains { $0.contains("Developer Mode") })
        XCTAssertTrue(WSKInstaller.deviceInstallSteps.contains { $0.contains("Available Apps") })
        XCTAssertTrue(ISKInstaller.deviceInstallSteps.contains { $0.contains("VPN & Device Management") })
        let command = VSKInstaller.coreDeviceInstallCommand(ipaURL: URL(fileURLWithPath: "/tmp/My App.ipa"), deviceUDID: "00008112-000000000000001E")
        XCTAssertTrue(command.hasPrefix("xcrun devicectl device install app --device"))
        XCTAssertTrue(command.contains("'/tmp/My App.ipa'"))
    }

    #if os(macOS)
    /// Signs a real Mach-O executable inside an app bundle with Zsign ad-hoc
    /// signing and confirms the signature is present afterwards.
    func testAdHocSignRealMachOBundleWithZsign() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKZsignReal")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Real.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let sourceBinary = URL(fileURLWithPath: "/usr/bin/true")
        let executable = app.appendingPathComponent("Real") // CFBundleExecutable below matches this name
        if FileManager.default.isExecutableFile(atPath: sourceBinary.path) {
            try FileManager.default.copyItem(at: sourceBinary, to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        } else {
            try Fixtures.makeMachO(platform: .iOS).write(to: executable)
        }
        let info = appInfo(platforms: ["iPhoneOS"], bundleID: "com.example.zsignreal", executable: "Real")
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Info.plist"))

        let outcome = try ISKZsignEngine.sign(applicationURL: app)
        XCTAssertTrue(outcome.result.isAdHoc)
        XCTAssertEqual(outcome.result.bundleIdentifier, "com.example.zsignreal")
        XCTAssertTrue(try USKZsignInspector.hasEmbeddedSignature(appURL: app))
        XCTAssertTrue(outcome.result.notes.contains { $0.contains("Ad-hoc") })
    }
    #endif
}

/// Small helper that routes through the shared preflight without Zsign's C call.
private enum USKZsignEngineMissingProbe {
    static func sign(applicationURL: URL) throws -> USKZsignResult {
        let report = USKZsignPreflight.inspect(applicationURL: applicationURL)
        guard report.errors.isEmpty else {
            throw USKZsignError.preflightFailed(report.errors.map(\.message))
        }
        throw USKZsignError.signingFailed(applicationURL.lastPathComponent, "probe")
    }
}
