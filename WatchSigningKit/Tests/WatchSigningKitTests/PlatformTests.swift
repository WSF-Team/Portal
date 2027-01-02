import XCTest
@testable import WatchSigningKit

final class PlatformTests: XCTestCase {
    func testCapabilityRegistryMarksWatchInstallationBlocked() {
        let registry = WSKCapabilityRegistry()
        let capabilities = registry.allCapabilities()
        XCTAssertEqual(registry.status(of: "Computer-free watchOS app installation"), .blocked)
        XCTAssertEqual(registry.status(of: "Local signing (ad-hoc)"), .verified)
        XCTAssertEqual(registry.status(of: "Companion wrapping of standalone watch apps"), .unsupported)
        XCTAssertFalse(capabilities.isEmpty)
    }

    func testFeatureFlagDefaultsOff() {
        let key = WSKConfiguration.featureFlagKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        defer {
            if let original { UserDefaults.standard.set(original, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        XCTAssertFalse(WSKConfiguration.isEnabled)
        WSKConfiguration.setEnabled(true)
        XCTAssertTrue(WSKConfiguration.isEnabled)
    }

    func testDiagnosticsSanitizesSecrets() {
        let diagnostics = WSKDiagnostics()
        let sanitized = diagnostics.sanitize("password=supersecret Authorization: Bearer abc.def -----BEGIN PRIVATE KEY-----")
        XCTAssertFalse(sanitized.contains("supersecret"))
        XCTAssertFalse(sanitized.contains("Bearer"))
        XCTAssertFalse(sanitized.contains("BEGIN PRIVATE KEY"))
        XCTAssertTrue(sanitized.contains("[redacted]"))
    }

    func testErrorSanitizedReport() {
        let error = WSKError(.missingDeviceAuthorization, "Device is not authorized.", diagnosticDetail: "WATCH-UDID missing", affectedBundle: "com.example.watch", failedOperation: "Validate", recoverySuggestion: "Add the device.", isRetryable: false)
        let report = error.sanitizedReport
        XCTAssertTrue(report.contains("missingDeviceAuthorization"))
        XCTAssertTrue(report.contains("com.example.watch"))
        XCTAssertTrue(report.contains("Add the device."))
        XCTAssertFalse(error.isRetryable)
        XCTAssertFalse(WSKErrorRecoveryEngine.recoveryActions(for: error).isEmpty)
    }

    func testInstallationManifestAndCapabilities() throws {
        let manifest = try WSKInstallationManifestBuilder.buildManifest(
            bundleIdentifier: "com.example.app",
            version: "2.0",
            title: "Example",
            payloadURL: URL(string: "https://127.0.0.1:4000/app.ipa")!
        )
        let plist = try PropertyListSerialization.propertyList(from: manifest, format: nil) as? [String: Any]
        let items = plist?["items"] as? [[String: Any]]
        let metadata = items?.first?["metadata"] as? [String: Any]
        XCTAssertEqual(metadata?["bundle-identifier"] as? String, "com.example.app")
        XCTAssertEqual(metadata?["kind"] as? String, "software")
        XCTAssertTrue(WSKInstallationManifestBuilder.installationLink(manifestURL: URL(string: "https://127.0.0.1:4000/app.plist")!).hasPrefix("itms-services://?action=download-manifest&url="))

        let ota = WSKOTAInstallationProvider()
        let caps = ota.capabilities()
        XCTAssertTrue(caps.canInstallIOSCompanionApp)
        XCTAssertFalse(caps.canInstallWatchAppDirectly)
        XCTAssertFalse(caps.canVerifyWatchInstallation)

        let manager = WSKInstallationManager()
        let capabilities = manager.capabilitiesByProvider()
        XCTAssertTrue(capabilities.contains { $0.id == "wsk.ota" })
        XCTAssertTrue(capabilities.contains { $0.id == "wsk.companion" })
    }

    func testOTASubmissionDoesNotClaimWatchVerified() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKOTA")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ipa = dir.appendingPathComponent("app.ipa")
        try Data("fake".utf8).write(to: ipa)
        let request = WSKInstallationRequest(
            signedApplicationURL: dir.appendingPathComponent("App.app"),
            signedIPAURL: ipa,
            bundleIdentifier: "com.example.app",
            displayName: "App",
            version: "1.0",
            packageKind: .iosWithWatchApplication,
            deviceID: nil
        )
        let provider = WSKOTAInstallationProvider()
        let result = try await provider.install(request, progress: nil)
        XCTAssertEqual(result.outcome, .submitted)
        XCTAssertFalse(result.isWatchInstallationVerified)
        XCTAssertFalse(result.message.isEmpty)

        let companion = WSKCompanionInstallationProvider()
        let guide = try await companion.install(request, progress: nil)
        XCTAssertEqual(guide.outcome, .watchInstallSubmitted)
        XCTAssertFalse(guide.isWatchInstallationVerified)
        XCTAssertTrue(guide.message.contains("Watch"))
    }

    func testDeviceCompatibility() {
        let device = WSKDeviceDescriptor(
            id: "watch",
            name: "Apple Watch SE (2nd generation)",
            model: "Apple Watch SE (2nd generation)",
            osVersion: "10.0",
            isWatch: true,
            deviceIdentifier: "WATCH-UDID",
            pairingState: .paired,
            reachability: .reachable,
            source: "manual",
            isManuallyProvided: true
        )
        let metadata = WSKApplicationMetadata(
            name: "App",
            bundleIdentifier: "com.example.app",
            version: "1.0",
            buildVersion: "1",
            minimumOSVersion: "16.0",
            packageKind: .iosWithWatchApplication,
            watchBundleIdentifier: "com.example.app.watchkitapp",
            watchMinimumOSVersion: "9.0",
            architectures: ["arm64"],
            watchArchitectures: ["arm64_32"],
            embeddedFrameworks: [],
            embeddedExtensions: [],
            existingSigningStatus: "",
            requiresCompanionApplication: false,
            iconPath: nil
        )
        let profile = Fixtures.makeProfile(devices: ["WATCH-UDID"])
        let report = WSKDeviceCompatibilityEngine.evaluate(device: device, metadata: metadata, profile: profile)
        XCTAssertEqual(report.overallStatus, .passed)
        XCTAssertTrue(report.installationMethods.contains("iOS OTA companion installation"))

        let sim = WSKApplicationMetadata(
            name: "App", bundleIdentifier: "x", version: nil, buildVersion: nil, minimumOSVersion: nil,
            packageKind: .simulatorApplication, watchBundleIdentifier: nil, watchMinimumOSVersion: nil,
            architectures: ["x86_64"], watchArchitectures: ["x86_64"], embeddedFrameworks: [], embeddedExtensions: [],
            existingSigningStatus: "", requiresCompanionApplication: false, iconPath: nil
        )
        let failed = WSKDeviceCompatibilityEngine.evaluate(device: device, metadata: sim, profile: nil)
        XCTAssertEqual(failed.overallStatus, .failed)
    }

    func testPairedDeviceResolverNotesMissingUDID() {
        let discovered = WSKDeviceDescriptor(id: "wc", name: "Paired Apple Watch", isWatch: true, deviceIdentifier: nil, pairingState: .paired, reachability: .notReachable, source: "WatchConnectivity")
        let resolution = WSKPairedDeviceResolver.resolve(from: [discovered])
        XCTAssertEqual(resolution.watch?.pairingState, .paired)
        XCTAssertTrue(resolution.notes.contains { $0.contains("UDID") })
    }

    func testLibraryPersistence() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKLibrary")
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = WSKApplicationLibrary(directory: dir)
        let entry = WSKLibraryEntry(name: "Watch App", bundleIdentifier: "com.example.app", version: "1.0", packageKind: .iosWithWatchApplication)
        library.upsert(entry)
        XCTAssertEqual(library.entries().count, 1)
        library.update(id: entry.id) { $0.status = .signed; $0.signingDate = Date() }
        XCTAssertEqual(library.entries().first?.status, .signed)
        library.remove(id: entry.id)
        XCTAssertTrue(library.entries().isEmpty)
    }

    func testCompanionBuilderRejectsStandaloneWatchApp() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKCompanion")
        defer { try? FileManager.default.removeItem(at: dir) }
        let watch = dir.appendingPathComponent("Watch.app", isDirectory: true)
        try Fixtures.writeBundle(at: watch, info: Fixtures.watchInfo(watchOnly: true), executableName: "WatchApp", executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32))
        let templateURL = dir.appendingPathComponent("Template.app", isDirectory: true)
        try Fixtures.writeBundle(at: templateURL, info: Fixtures.iosAppInfo(bundleID: "com.template.companion", executable: "Template"), executableName: "Template", executableData: Fixtures.makeMachO(platform: .iOS))
        let template = WSKCompanionTemplate(name: "Template", applicationURL: templateURL, bundleIdentifier: "com.template.companion", watchDirectoryName: "Watch")
        let builder = WSKCompanionBuilder()
        XCTAssertThrowsError(try builder.build(watchApplicationURL: watch, template: template, workspaceRoot: dir)) { error in
            XCTAssertEqual((error as? WSKError)?.category, .companionRelationshipMismatch)
        }
    }

    func testSecureCleanupRemovesWorkspace() throws {
        let workspace = try WSKTemporaryWorkspace(prefix: "WSKCleanupTest")
        let file = workspace.root.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace.root.path))
        workspace.clean()
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.root.path))
    }
}
