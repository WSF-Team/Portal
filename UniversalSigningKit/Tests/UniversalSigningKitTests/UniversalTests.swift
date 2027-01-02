import XCTest
import UniversalSigningKit
import IOSSigningKit
import WatchSigningKit
import TVSigningKit
import VisionSigningKit
import DeviceConnectKit
import GuidedTutorialKit

private extension Fixtures {
    static func tvInfo(bundleID: String = "com.example.tvapp", executable: String = "App") -> [String: Any] {
        [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": executable,
            "CFBundleName": "TVApp",
            "CFBundleDisplayName": "TVApp",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "CFBundleSupportedPlatforms": ["AppleTVOS"],
            "MinimumOSVersion": "16.0"
        ]
    }

    static func visionInfo(bundleID: String = "com.example.visionapp", executable: String = "App", immersive: Bool = true) -> [String: Any] {
        var info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": executable,
            "CFBundleName": "VisionApp",
            "CFBundleDisplayName": "VisionApp",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "CFBundleSupportedPlatforms": ["visionOS"],
            "MinimumOSVersion": "1.0",
            "UIApplicationSceneManifest": [
                "UIApplicationSupportsMultipleScenes": true,
                "UISceneConfigurations": immersive
                    ? ["ImmersiveSpace": [[String: Any]()], "WindowGroup": [[String: Any]()]]
                    : ["WindowGroup": [[String: Any]()]]
            ]
        ]
        info["UIApplicationSceneManifest"] = info["UIApplicationSceneManifest"]
        return info
    }
}

final class UniversalPlatformTests: XCTestCase {
    func testTVOSClassificationAndAdHocSigning() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKTVOS")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/TVApp.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: Fixtures.tvInfo(),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .tvOS, arch: .arm64)
        )

        let graph = try TSKBundleInspector.inspect(at: workspace)
        XCTAssertEqual(graph.packageKind, .tvosApplication)
        XCTAssertEqual(graph.packageKind.platform, .tvOS)
        let tskIssues = TSKCompatibilityEngine.issues(for: graph).filter { $0.severity == "error" }
        XCTAssertTrue(tskIssues.isEmpty, "\(tskIssues)")
        XCTAssertTrue(TSKTopShelfValidator.issues(in: graph).isEmpty)

        let result = try await USKSigningEngine().sign(
            workspaceRoot: workspace,
            configuration: USKSigningConfiguration(preserveOriginalMetadata: true),
            certificate: nil,
            profiles: []
        )
        XCTAssertEqual(result.packageKind, .tvosApplication)
        XCTAssertEqual(result.rootBundleIdentifier, "com.example.tvapp")
        let validation = try USKSignatureValidator.validate(executable: app.appendingPathComponent("App"), requireCMSSignature: false)
        XCTAssertTrue(validation.signatureValid)
        XCTAssertTrue(validation.isAdHoc)
        let report = try USKIntegrityValidator.validateSignedApplication(at: app)
        XCTAssertTrue(report.isValid)
        let plan = USKSigningPlanBuilder.makePlan(graph: graph, configuration: USKSigningConfiguration())
        XCTAssertEqual(plan.steps.first?.profilePlatform, .tvOS)
    }

    func testVisionOSClassificationAdHocSigningAndSpatialResourcesPreserved() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKVision")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/VisionApp.app", isDirectory: true)
        let usdz = Data("usdz-placeholder".utf8)
        try Fixtures.writeBundle(
            at: app,
            info: Fixtures.visionInfo(),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .visionOS, arch: .arm64),
            resources: ["Reality/Scene.usdz": usdz, "Reality/Environment.reality": Data("reality".utf8)]
        )

        let graph = try VSKBundleInspector.inspect(at: workspace)
        XCTAssertEqual(graph.packageKind, .visionOSApplication)
        XCTAssertTrue(VSKBundleInspector.isNativeVisionOS(try XCTUnwrap(graph.nodes[graph.rootID])))
        XCTAssertTrue(VSKCompatibilityEngine.issues(for: graph).filter { $0.severity == "error" }.isEmpty)
        let rootInfo = try XCTUnwrap(graph.nodes[graph.rootID]?.info)
        XCTAssertTrue(VSKSceneMetadataValidator.hasImmersiveSpace(in: rootInfo))
        XCTAssertEqual(
            VSKSpatialResourceValidator.spatialResources(in: graph, workspaceRoot: workspace),
            ["Reality/Environment.reality", "Reality/Scene.usdz"]
        )
        XCTAssertTrue(VSKSpatialResourceValidator.issues(for: graph, workspaceRoot: workspace).isEmpty)
        XCTAssertTrue(VSKSceneMetadataValidator.issues(for: graph).isEmpty)

        let result = try await USKSigningEngine().sign(
            workspaceRoot: workspace,
            configuration: USKSigningConfiguration(preserveOriginalMetadata: true),
            certificate: nil,
            profiles: []
        )
        XCTAssertEqual(result.packageKind, .visionOSApplication)
        let validation = try USKSignatureValidator.validate(executable: app.appendingPathComponent("App"), requireCMSSignature: false)
        XCTAssertTrue(validation.signatureValid)
        XCTAssertTrue(validation.isAdHoc)
        XCTAssertTrue(try USKIntegrityValidator.validateSignedApplication(at: app).isValid)
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Reality/Scene.usdz")), usdz)
        let plan = USKSigningPlanBuilder.makePlan(graph: graph, configuration: USKSigningConfiguration())
        XCTAssertEqual(plan.steps.first?.profilePlatform, .visionOS)
    }

    func testPlatformModulesRejectOtherPlatformsAndReportHonestCapabilities() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKCross")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Payload/Plain.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: Fixtures.iosAppInfo(),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .iOS, arch: .arm64)
        )
        let ipa = dir.appendingPathComponent("plain.ipa")
        _ = try USKArchiveWriter.write(rootDirectory: dir.appendingPathComponent("Payload"), archivePrefix: "Payload", to: ipa)

        let tsk = TSKManager()
        do {
            _ = try await tsk.importPackage(at: ipa)
            XCTFail("TSKManager must reject an iOS package")
        } catch {
            XCTAssertEqual((error as? USKError)?.category, .incorrectExecutablePlatform)
        }
        let isk = ISKManager()
        let imported = try await isk.importPackage(at: ipa)
        XCTAssertEqual(imported.metadata.packageKind, .iosApplication)
        XCTAssertFalse(ISKManager.capabilities().computerFreeInstallationVerified)
        XCTAssertTrue(ISKManager.capabilities().supportsSigning)

        let tskCaps = TSKManager.capabilities()
        XCTAssertFalse(tskCaps.computerFreeInstallationVerified)
        XCTAssertTrue(tskCaps.supportsSigning)
        XCTAssertFalse(tskCaps.installationMechanisms.contains(.computerFreeFromIOS))
        let tskProvider = TSKInstallationProvider()
        let request = USKInstallationRequest(
            signedApplicationURL: app,
            bundleIdentifier: "com.example.tvapp",
            displayName: "TVApp",
            version: "1.0",
            packageKind: .tvosApplication
        )
        XCTAssertFalse(tskProvider.canInstall(request))
        XCTAssertTrue(tskProvider.capabilities().requiresMac)
        do {
            _ = try await tskProvider.install(request, progress: nil)
            XCTFail("tvOS direct installation must be unavailable")
        } catch {
            XCTAssertEqual((error as? USKError)?.category, .installationProviderUnavailable)
        }

        let vskCaps = VSKManager.capabilities()
        XCTAssertFalse(vskCaps.computerFreeInstallationVerified)
        XCTAssertTrue(vskCaps.preservesSpatialResources)
        XCTAssertFalse(vskCaps.installationMechanisms.contains(.computerFreeFromIOS))
        let vskProvider = VSKInstallationProvider()
        let vskRequest = USKInstallationRequest(
            signedApplicationURL: app,
            bundleIdentifier: "com.example.visionapp",
            displayName: "VisionApp",
            version: "1.0",
            packageKind: .visionOSApplication
        )
        XCTAssertFalse(vskProvider.canInstall(vskRequest))
        do {
            _ = try await vskProvider.install(vskRequest, progress: nil)
            XCTFail("visionOS direct installation must be unavailable")
        } catch {
            XCTAssertEqual((error as? USKError)?.category, .installationProviderUnavailable)
        }

        let wskCaps = WSKManager.capabilities()
        XCTAssertFalse(wskCaps.supportsDirectWatchInstallation)
        XCTAssertFalse(wskCaps.computerFreeInstallationVerified)
        XCTAssertTrue(wskCaps.supportsSigning)
    }

    func testFeatureFlagsDefaultOffAndAreIndependent() {
        let keys = [
            USKFeatureFlags.universalKey, USKFeatureFlags.watchKey, USKFeatureFlags.tvKey,
            USKFeatureFlags.visionKey, USKFeatureFlags.deviceConnectKey,
            USKFeatureFlags.guidedTutorialKey, USKFeatureFlags.experimentalInstallationKey
        ]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        for key in keys { XCTAssertFalse(USKFeatureFlags.isEnabled(key), key) }
        UserDefaults.standard.set(true, forKey: USKFeatureFlags.tvKey)
        XCTAssertTrue(USKFeatureFlags.isTVEnabled)
        XCTAssertFalse(USKFeatureFlags.isVisionEnabled)
        XCTAssertFalse(USKFeatureFlags.isExperimentalInstallationEnabled)
    }
}

final class DeviceConnectTests: XCTestCase {
    @MainActor
    func testProductionManagerUsesNoMockProvidersAndNoDevicesAreInstallationCapableByDefault() async {
        let manager = DCKManager.live()
        XCTAssertFalse(manager.usingMockProviders)
        XCTAssertTrue(manager.secureTransport.tlsVerificationEnabled)
        XCTAssertFalse(manager.secureTransport.customPairingProtocol)
        let device = DCKMockDiscoveryProvider.mockDevice(platform: .tvOS)
        XCTAssertFalse(manager.validator.isAuthorizedForInstallation(device))
        if case .notAuthorized = manager.validator.verdict(for: device) {
            // Expected: discovered but not paired.
        } else {
            XCTFail("A discovered, unpaired device must not be authorized")
        }
    }

    @MainActor
    func testMockDiscoveryScenarios() async {
        let none = DCKManager.mock(scenario: .noDevices)
        await none.startDiscovery(for: .tvOS)
        XCTAssertTrue(none.devices(for: .tvOS).isEmpty)

        let multiple = DCKManager.mock(scenario: .multipleDevices)
        await multiple.startDiscovery(for: .tvOS)
        XCTAssertEqual(multiple.devices(for: .tvOS).count, 2)
        await multiple.startDiscovery(for: .visionOS)
        XCTAssertEqual(multiple.devices(for: .visionOS).count, 1)

        let single = DCKManager.mock(scenario: .success)
        await single.startDiscovery(for: .tvOS)
        XCTAssertEqual(single.devices(for: .tvOS).count, 1)
    }

    @MainActor
    func testPairAndConnectSuccessBecomesInstallationCapableInMock() async {
        let manager = DCKManager.mock(scenario: .success)
        await manager.startDiscovery(for: .tvOS)
        let device = try! XCTUnwrap(manager.devices(for: .tvOS).first)
        let pairing = await manager.pair(device)
        XCTAssertEqual(pairing, .paired)
        let refreshed = try! XCTUnwrap(manager.devices.first { $0.id == device.id })
        let connection = await manager.connect(refreshed)
        guard case .connected = connection else {
            return XCTFail("Expected mock connection to succeed, got \(connection)")
        }
        let connected = try! XCTUnwrap(manager.devices.first { $0.id == device.id })
        XCTAssertEqual(connected.state, .installationCapable)
        XCTAssertTrue(manager.validator.isAuthorizedForInstallation(connected))
        XCTAssertEqual(manager.trustedStore.trustedDevices().count, 1)
    }

    @MainActor
    func testAuthorizationRequiredScenario() async {
        let manager = DCKManager.mock(scenario: .authorizationRequired)
        await manager.startDiscovery(for: .tvOS)
        let device = try! XCTUnwrap(manager.devices(for: .tvOS).first)
        let pairing = await manager.pair(device)
        guard case .userConfirmationRequired = pairing else {
            return XCTFail("Expected user confirmation, got \(pairing)")
        }
        XCTAssertFalse(manager.validator.isAuthorizedForInstallation(device))
    }

    @MainActor
    func testUnsupportedInstallationScenarioExplainsFallback() async {
        let manager = DCKManager.mock(scenario: .unsupportedInstallation)
        await manager.startDiscovery(for: .visionOS)
        let device = try! XCTUnwrap(manager.devices(for: .visionOS).first)
        let pairing = await manager.pair(device)
        guard case .unsupported = pairing else {
            return XCTFail("Expected unsupported pairing, got \(pairing)")
        }
        if case .unsupported = manager.connectionState {
            // Expected.
        } else {
            XCTFail("Expected unsupported connection state")
        }
        XCTAssertFalse(manager.diagnosticLog.isEmpty)
    }

    @MainActor
    func testIncorrectPairingCodeAndTimeoutScenarios() async {
        let wrongCode = DCKManager.mock(scenario: .incorrectPairingCode)
        await wrongCode.startDiscovery(for: .tvOS)
        let device = try! XCTUnwrap(wrongCode.devices(for: .tvOS).first)
        guard case .failed = await wrongCode.pair(device) else {
            return XCTFail("Expected failed pairing")
        }

        let showTV = DCKManager.mock(scenario: .connectionTimeout)
        await showTV.startDiscovery(for: .tvOS)
        XCTAssertTrue(showTV.devices.isEmpty)
        if case .discovered(let count) = showTV.connectionState {
            XCTAssertEqual(count, 0)
        } else {
            XCTFail("Expected finished discovery with zero devices")
        }
    }

    @MainActor
    func testForgetDeviceRemovesStoredMetadataOnly() async {
        let manager = DCKManager.mock(scenario: .success)
        await manager.startDiscovery(for: .tvOS)
        let device = try! XCTUnwrap(manager.devices(for: .tvOS).first)
        _ = await manager.pair(device)
        manager.forget(deviceID: device.id)
        XCTAssertTrue(manager.devices.isEmpty)
        XCTAssertTrue(manager.trustedStore.trustedDevices().isEmpty)
    }

    func testMockInstallationProviderNeverReportsVerifiedInstallation() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKMockInstall")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("App.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let request = USKInstallationRequest(
            signedApplicationURL: app,
            bundleIdentifier: "com.example.mock",
            displayName: "Mock",
            version: "1.0",
            packageKind: .iosApplication
        )
        let success = USKMockInstallationProvider(scenario: .simulatedInstallSuccess)
        let result = try await success.install(request, progress: nil)
        XCTAssertEqual(result.providerID, "usk.mock.installation")
        XCTAssertEqual(result.outcome, .installationUnverified)
        XCTAssertFalse(result.isWatchInstallationVerified)
        let failure = USKMockInstallationProvider(scenario: .simulatedInstallFailure)
        let failed = try await failure.install(request, progress: nil)
        XCTAssertEqual(failed.outcome, .failed)
    }
}

final class GuidedTutorialTests: XCTestCase {
    func testManifestLoadsVersionedTutorialsWithHonestStatus() {
        let manager = GTKManager.shared
        XCTAssertGreaterThanOrEqual(manager.manifest.schemaVersion, 1)
        XCTAssertGreaterThanOrEqual(manager.tutorials().count, 4)
        for tutorial in manager.tutorials() {
            XCTAssertFalse(tutorial.title.isEmpty)
            XCTAssertFalse(tutorial.transcript.isEmpty)
            XCTAssertFalse(tutorial.writtenInstructions.isEmpty)
            XCTAssertFalse(tutorial.description.isEmpty)
        }
        XCTAssertEqual(manager.tutorial(forSetupFlow: "watch")?.platform, .watchOS)
        XCTAssertEqual(manager.tutorial(forSetupFlow: "tv")?.platform, .tvOS)
        XCTAssertEqual(manager.tutorial(forSetupFlow: "vision")?.platform, .visionOS)
        XCTAssertEqual(manager.tutorial(forSetupFlow: "installation")?.platform, .iOS)
        XCTAssertEqual(manager.tutorials().map(\.setupFlow).sorted(), ["installation", "tv", "vision", "watch"])
        // Media lives in the repository Assets/ folder, not in the package or
        // the app bundle. The resolver falls back to the repository URL.
        let watchTutorial = manager.tutorial(forSetupFlow: "watch")!
        XCTAssertNil(manager.bundledVideoURL(for: watchTutorial))
        XCTAssertEqual(
            manager.remoteVideoURL(for: watchTutorial)?.absoluteString,
            "https://raw.githubusercontent.com/WSF-Team/Portal/main/assets/Watch/PairAppleWatch.mp4"
        )
        XCTAssertEqual(
            manager.videoURL(for: watchTutorial)?.absoluteString,
            "https://raw.githubusercontent.com/WSF-Team/Portal/main/assets/Watch/PairAppleWatch.mp4"
        )
        for tutorial in manager.tutorials() {
            XCTAssertEqual(tutorial.demonstrationStatus, .recordedFromSimulator)
        }
    }

    func testTutorialMediaResolvesToRepositoryAssets() throws {
        let manager = GTKManager(remoteBaseURL: GTKTutorialResourceResolver.defaultRemoteBaseURL)
        let watch = try XCTUnwrap(manager.tutorial(forSetupFlow: "watch"))
        XCTAssertEqual(
            manager.remotePosterURL(for: watch)?.absoluteString,
            "https://raw.githubusercontent.com/WSF-Team/Portal/main/assets/Watch/PairAppleWatchPoster.png"
        )
        for tutorial in manager.tutorials() {
            let video = try XCTUnwrap(manager.remoteVideoURL(for: tutorial))
            XCTAssertEqual(video.scheme, "https")
            XCTAssertEqual(video.host, "raw.githubusercontent.com")
            XCTAssertTrue(video.path.hasPrefix("/WSF-Team/Portal/main/assets/"))
            let poster = try XCTUnwrap(manager.remotePosterURL(for: tutorial))
            XCTAssertTrue(poster.path.hasPrefix("/WSF-Team/Portal/main/assets/"))
        }
    }

    func testTutorialMediaURLsRejectUnsafePathsAndAllowOverride() throws {
        let manager = GTKManager(remoteBaseURL: GTKTutorialResourceResolver.defaultRemoteBaseURL)
        let watch = try XCTUnwrap(manager.tutorial(forSetupFlow: "watch"))
        let resolver = GTKTutorialResourceResolver(remoteBaseURL: URL(string: "http://127.0.0.1:8080/Assets"))
        XCTAssertEqual(
            resolver.remoteVideoURL(for: watch)?.absoluteString,
            "http://127.0.0.1:8080/Assets/Watch/PairAppleWatch.mp4"
        )
        let unsafe = GTKTutorial(
            id: "unsafe", title: "Unsafe", description: "d", platform: .iOS,
            videoResourceName: "../../etc/passwd", posterResourceName: "../poster.png",
            connectionMethod: "m", demonstrationStatus: .recordedFromSimulator,
            transcript: "t", setupFlow: "unsafe", writtenInstructions: ["s"]
        )
        XCTAssertNil(resolver.remoteVideoURL(for: unsafe))
        XCTAssertNil(resolver.remotePosterURL(for: unsafe))
        XCTAssertNil(resolver.videoURL(for: unsafe))

        let localOnly = GTKTutorialResourceResolver(remoteBaseURL: nil)
        XCTAssertNil(localOnly.videoURL(for: watch))
    }

    func testConfiguredRemoteBaseURLUsesEnvironmentOverride() {
        XCTAssertEqual(
            GTKTutorialResourceResolver.configuredRemoteBaseURL(
                environment: ["GTK_TUTORIAL_ASSETS_BASE_URL": "https://example.com/portal-assets"]
            )?.absoluteString,
            "https://example.com/portal-assets/"
        )
        XCTAssertEqual(
            GTKTutorialResourceResolver.configuredRemoteBaseURL(environment: [:])?.absoluteString,
            "https://raw.githubusercontent.com/WSF-Team/Portal/main/assets/"
        )
        XCTAssertNil(
            GTKTutorialResourceResolver.configuredRemoteBaseURL(
                environment: ["GTK_TUTORIAL_ASSETS_BASE_URL": "file:///tmp/assets"]
            )
        )
    }

    #if os(macOS)
    @MainActor
    func testRemoteVideoFailureFallsBackToWrittenSteps() async throws {
        let manager = GTKManager(
            mainBundle: Bundle(for: GuidedTutorialTests.self),
            remoteBaseURL: URL(string: "http://127.0.0.1:1/assets/")!
        )
        let watch = try XCTUnwrap(manager.tutorial(forSetupFlow: "watch"))
        XCTAssertNotNil(manager.videoURL(for: watch))
        let player = GTKTutorialPlayer(tutorial: watch, manager: manager)
        player.load()
        player.play()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if case .failed = player.state { break }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        guard case .failed(let message) = player.state else {
            XCTFail("Expected failed state for an unreachable video URL, got \(player.state)")
            return
        }
        XCTAssertTrue(message.contains("could not be loaded"))
        player.pause()
    }
    #endif

    func testProgressStoreRoundTripUsesStandardDefaults() {
        let suite = "USKTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GTKTutorialProgressStore(defaults: defaults)
        XCTAssertFalse(store.isCompleted("pair-watch"))
        store.markCompleted("pair-watch")
        XCTAssertTrue(store.isCompleted("pair-watch"))
        XCTAssertEqual(store.completedIDs(), ["pair-watch"])
        store.reset()
        XCTAssertTrue(store.completedIDs().isEmpty)
    }
}
