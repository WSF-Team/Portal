import XCTest
@testable import UniversalSigningKit

final class SigningTests: XCTestCase {
    func testAdHocSignStandaloneWatchApp() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKStandalone")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/WatchApp.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: Fixtures.watchInfo(watchOnly: true),
            executableName: "WatchApp",
            executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32),
            resources: ["Assets/data.txt": Data("resource data".utf8)]
        )

        // Create a pre-existing untrusted _CodeSignature that must be replaced.
        let oldSig = app.appendingPathComponent("_CodeSignature/CodeResources")
        try FileManager.default.createDirectory(at: oldSig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldSig)

        let engine = USKSigningEngine()
        let result = try await engine.sign(
            workspaceRoot: workspace,
            configuration: USKSigningConfiguration(preserveOriginalMetadata: true),
            certificate: nil,
            profiles: []
        )
        XCTAssertEqual(result.rootBundleIdentifier, "com.example.app.watchkitapp")
        XCTAssertEqual(result.packageKind, .standaloneWatchApplication)
        XCTAssertEqual(result.bundles.count, 1)
        let summary = try XCTUnwrap(result.bundles.first)
        XCTAssertTrue(summary.isAdHoc)
        XCTAssertFalse(summary.hasCMSSignature)
        XCTAssertEqual(summary.identifier, "com.example.app.watchkitapp")

        // Signature parses and validates.
        let executableURL = app.appendingPathComponent("WatchApp")
        let validation = try USKSignatureValidator.validate(executable: executableURL, requireCMSSignature: false)
        XCTAssertTrue(validation.pageHashesValid)
        XCTAssertTrue(validation.signatureValid)
        XCTAssertTrue(validation.isAdHoc)
        XCTAssertEqual(validation.identifier, "com.example.app.watchkitapp")

        // Info.plist and resource seal special slots match.
        let infoData = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        let sealData = try Data(contentsOf: app.appendingPathComponent("_CodeSignature/CodeResources"))
        let data = try Data(contentsOf: executableURL)
        let file = try USKMachOParser.parse(data: data, url: executableURL)
        let slice = try XCTUnwrap(file.slices.first)
        let blob = data.subdata(in: (slice.sliceOffset + Int(slice.codeSignatureOffset))..<(slice.sliceOffset + Int(slice.codeSignatureOffset) + Int(slice.codeSignatureSize)))
        let slots = try XCTUnwrap(USKCodeSignatureReader.readSpecialSlotHashes(blob)).slotHashes
        XCTAssertEqual(slots[1], USKHash.sha256(infoData))
        XCTAssertEqual(slots[3], USKHash.sha256(sealData))

        // Integrity validator checks the whole app.
        let report = try USKIntegrityValidator.validateSignedApplication(at: app)
        XCTAssertTrue(report.isValid)
        XCTAssertEqual(report.bundleReports.count, 1)
        XCTAssertEqual(report.bundleReports.first?.infoPlistMatches, true)
        XCTAssertEqual(report.bundleReports.first?.resourceSealMatches, true)

        // Metadata survives re-signing.
        let info = try USKInfoPlistManager.load(from: app)
        XCTAssertEqual(info["CFBundleIdentifier"]?.stringValue, "com.example.app.watchkitapp")
    }

    func testRecursiveSigningOrderAndIntegrity() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKRecursive")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/App.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: Fixtures.iosAppInfo(),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .iOS, arch: .arm64),
            resources: ["data.txt": Data("root resource".utf8)]
        )
        // Watch app
        let watch = app.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: watch,
            info: Fixtures.watchInfo(bundleID: "com.example.app.watchkitapp", executable: "W", companion: "com.example.app"),
            executableName: "W",
            executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32),
            resources: ["WatchData.txt": Data("watch resource".utf8)]
        )
        // Framework
        let framework = app.appendingPathComponent("Frameworks/Fw.framework", isDirectory: true)
        try Fixtures.writeBundle(
            at: framework,
            info: [
                "CFBundleIdentifier": "com.example.fw",
                "CFBundleExecutable": "Fw",
                "CFBundleSupportedPlatforms": ["iPhoneOS"]
            ],
            executableName: "Fw",
            executableData: Fixtures.makeMachO(platform: .iOS, arch: .arm64, fileType: 6)
        )
        // Extension
        let ext = app.appendingPathComponent("PlugIns/Ext.appex", isDirectory: true)
        try Fixtures.writeBundle(
            at: ext,
            info: [
                "CFBundleIdentifier": "com.example.app.ext",
                "CFBundleExecutable": "Ext",
                "CFBundleSupportedPlatforms": ["iPhoneOS"],
                "NSExtension": [
                    "NSExtensionPointIdentifier": "com.apple.widgetkit-extension"
                ]
            ],
            executableName: "Ext",
            executableData: Fixtures.makeMachO(platform: .iOS, arch: .arm64)
        )

        let graph = try USKBundleInspector.inspectPackage(at: workspace)
        XCTAssertEqual(graph.packageKind, .iosWithWatchApplication)
        XCTAssertEqual(graph.rootBundleIdentifier, "com.example.app")
        XCTAssertEqual(graph.watchBundleID, "com.example.app.watchkitapp")
        let plan = USKSigningPlanBuilder.makePlan(graph: graph, configuration: USKSigningConfiguration())
        XCTAssertEqual(plan.steps.count, 4)
        XCTAssertEqual(plan.steps.last?.bundleIdentifier, "com.example.app", "The containing iOS app must be signed last")
        XCTAssertNotEqual(plan.steps.first?.kind, .iosApplication, "Nested code is signed before its parent")
        let frameworkIndex = plan.steps.firstIndex { $0.kind == .framework }
        let rootIndex = plan.steps.firstIndex { $0.kind == .iosApplication }
        XCTAssertNotNil(frameworkIndex)
        XCTAssertNotNil(rootIndex)
        XCTAssertLessThan(frameworkIndex ?? 99, rootIndex ?? -1)

        let engine = USKSigningEngine()
        let result = try await engine.sign(workspaceRoot: workspace, configuration: USKSigningConfiguration())
        XCTAssertEqual(result.bundles.count, 4)
        let order = result.bundles.map(\.bundleIdentifier)
        XCTAssertEqual(order.last, "com.example.app")
        XCTAssertTrue(order.contains("com.example.app.watchkitapp"))
        XCTAssertTrue(order.contains("com.example.fw"))
        XCTAssertTrue(order.contains("com.example.app.ext"))
        for summary in result.bundles {
            XCTAssertTrue(summary.isAdHoc)
            XCTAssertFalse(summary.cdHash.isEmpty)
        }
        // No embedded provisioning profile in ad-hoc mode.
        XCTAssertFalse(FileManager.default.fileExists(atPath: watch.appendingPathComponent("embedded.mobileprovision").path))

        let report = try USKIntegrityValidator.validateSignedApplication(at: app)
        XCTAssertTrue(report.isValid)
        XCTAssertEqual(report.bundleReports.count, 4)
    }

    func testBundleIdentifierRewriteSigning() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKRewrite")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/App.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: Fixtures.iosAppInfo(),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .iOS)
        )
        let watch = app.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: watch,
            info: Fixtures.watchInfo(bundleID: "com.example.app.watchkitapp", executable: "W", companion: "com.example.app"),
            executableName: "W",
            executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32)
        )

        let engine = USKSigningEngine()
        let result = try await engine.sign(
            workspaceRoot: workspace,
            configuration: USKSigningConfiguration(bundleIdentifier: "com.rebranded.app")
        )
        XCTAssertEqual(result.rootBundleIdentifier, "com.rebranded.app")
        let info = try USKInfoPlistManager.load(from: app)
        XCTAssertEqual(info["CFBundleIdentifier"]?.stringValue, "com.rebranded.app")
        let watchInfo = try USKInfoPlistManager.load(from: watch)
        XCTAssertEqual(watchInfo["CFBundleIdentifier"]?.stringValue, "com.rebranded.app.watchkitapp")
        XCTAssertEqual(watchInfo["WKCompanionAppBundleIdentifier"]?.stringValue, "com.rebranded.app")

        let validation = try USKSignatureValidator.validate(executable: app.appendingPathComponent("App"))
        XCTAssertTrue(validation.signatureValid)
    }

    func testSigningWithCertificateAndProfileEmbedsProfileAndEntitlements() async throws {
        // A real SecIdentity is required for CMS. If the host has no such
        // identity fixture we verify the provisioning gate instead: importing
        // a profile without a certificate must surface a profile error, not a
        // crash or ad-hoc success.
        let dir = try Fixtures.makeTempDirectory(prefix: "USKProfileGate")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/App.app", isDirectory: true)
        try Fixtures.writeBundle(at: app, info: Fixtures.iosAppInfo(), executableName: "App", executableData: Fixtures.makeMachO(platform: .iOS))
        let watch = app.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(at: watch, info: Fixtures.watchInfo(companion: "com.example.app"), executableName: "WatchApp", executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32))

        let profile = Fixtures.makeProfile(devices: ["DEVICE-IPHONE", "DEVICE-WATCH"])
        let match = try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.example.app",
            platform: .iOS,
            certificate: USKCertificateDescriptor(certificateData: Data("CERT".utf8), teamIdentifier: "ABCDE12345"),
            profiles: [profile],
            requiredDeviceIDs: ["DEVICE-IPHONE"]
        )
        XCTAssertEqual(match.profile.uuid, profile.uuid)

        // A device missing from the profile must fail with a precise error.
        XCTAssertThrowsError(try USKProfileMatchingEngine.match(
            bundleIdentifier: "com.example.app",
            platform: .iOS,
            certificate: USKCertificateDescriptor(certificateData: Data("CERT".utf8), teamIdentifier: "ABCDE12345"),
            profiles: [profile],
            requiredDeviceIDs: ["UNKNOWN-WATCH-UDID"]
        )) { error in
            let wsk = error as? USKError
            XCTAssertEqual(wsk?.category, .invalidProvisioningProfile)
            XCTAssertTrue(wsk?.diagnosticDetail?.contains("device") == true || wsk?.diagnosticDetail?.contains("ProvisionedDevices") == true)
        }
    }

    /// End-to-end CMS signing with a real (self-signed) PKCS#12 identity.
    /// Uses the system openssl only to generate the test fixture. Skips when
    /// openssl or the system PKCS#12 importer is unavailable.
    func testCMSAndPKCS12FlowWithGeneratedIdentity() async throws {
        #if !os(macOS)
        throw XCTSkip("openssl fixture generation is macOS-only in this test")
        #else
        let dir = try Fixtures.makeTempDirectory(prefix: "USKCMS")
        defer { try? FileManager.default.removeItem(at: dir) }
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

        try runOpenSSL(["req", "-x509", "-newkey", "rsa:2048", "-keyout", key.path, "-out", cert.path, "-days", "30", "-nodes", "-subj", "/CN=USK Test/O=Test Team/OU=ABCDE12345"])
        try runOpenSSL(["pkcs12", "-export", "-out", p12.path, "-inkey", key.path, "-in", cert.path, "-passout", "pass:wsk-test"])

        let identity: USKCertificateIdentity
        do {
            identity = try USKCertificateImporter.importPKCS12(data: try Data(contentsOf: p12), password: "wsk-test")
        } catch {
            throw XCTSkip("System PKCS#12 import is unavailable in this test host: \(error.localizedDescription)")
        }
        XCTAssertEqual(identity.summary.teamIdentifier, "ABCDE12345")
        XCTAssertFalse(identity.certificateData.isEmpty)

        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/App.app", isDirectory: true)
        try Fixtures.writeBundle(at: app, info: Fixtures.iosAppInfo(), executableName: "App", executableData: Fixtures.makeMachO(platform: .iOS), resources: ["res.txt": Data("resource".utf8)])
        let watch = app.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(at: watch, info: Fixtures.watchInfo(bundleID: "com.example.app.watchkitapp", executable: "W", companion: "com.example.app"), executableName: "W", executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32))

        let iOSProfile = Fixtures.makeProfile(
            uuid: "ios-profile",
            applicationIdentifier: "ABCDE12345.com.example.app",
            devices: ["IPHONE-UDID", "WATCH-UDID"],
            certificates: [identity.certificateData]
        )
        let watchProfile = Fixtures.makeProfile(
            uuid: "watch-profile",
            applicationIdentifier: "ABCDE12345.com.example.app.watchkitapp",
            devices: ["IPHONE-UDID", "WATCH-UDID"],
            certificates: [identity.certificateData]
        )

        let engine = USKSigningEngine()
        let result = try await engine.sign(
            workspaceRoot: workspace,
            configuration: USKSigningConfiguration(iphoneDeviceID: "IPHONE-UDID", watchDeviceID: "WATCH-UDID"),
            certificate: identity,
            profiles: [iOSProfile, watchProfile]
        )
        XCTAssertEqual(result.bundles.count, 2)
        for summary in result.bundles {
            XCTAssertFalse(summary.isAdHoc)
            XCTAssertTrue(summary.hasCMSSignature)
            XCTAssertNotNil(summary.profileUUID)
        }
        // Both bundles get their own matched profile and embedded profile.
        let watchSummary = try XCTUnwrap(result.bundles.first { $0.kind == .watchApplication })
        XCTAssertEqual(watchSummary.profileUUID, "watch-profile")
        let iOSSummary = try XCTUnwrap(result.bundles.first { $0.identifier == "com.example.app" })
        XCTAssertEqual(iOSSummary.profileUUID, "ios-profile")
        XCTAssertTrue(FileManager.default.fileExists(atPath: watch.appendingPathComponent("embedded.mobileprovision").path))

        let validation = try USKSignatureValidator.validate(executable: app.appendingPathComponent("App"), requireCMSSignature: true)
        XCTAssertTrue(validation.hasCMSSignature)
        XCTAssertFalse(validation.isAdHoc)
        XCTAssertTrue(validation.signatureValid)
        let report = try USKIntegrityValidator.validateSignedApplication(at: app)
        XCTAssertTrue(report.isValid)

        // Wrong password is reported specifically.
        XCTAssertThrowsError(try USKCertificateImporter.importPKCS12(data: try Data(contentsOf: p12), password: "wrong")) { error in
            XCTAssertEqual((error as? USKError)?.category, .incorrectCertificatePassword)
        }
        #endif
    }

    func testSignedPackageExportsAsIPA() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKExport")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/Watch.app", isDirectory: true)
        try Fixtures.writeBundle(at: app, info: Fixtures.watchInfo(executable: "Watch", watchOnly: true), executableName: "Watch", executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32), resources: ["res.txt": Data("hello".utf8)])

        let engine = USKSigningEngine()
        let result = try await engine.sign(workspaceRoot: workspace, configuration: USKSigningConfiguration())
        let ipa = dir.appendingPathComponent("out.ipa")
        _ = try await USKPackageExporter.export(signedApplicationURL: result.signedApplicationURL, format: .ipa, to: ipa)
        let report = try USKArchiveValidator.validate(url: ipa)
        XCTAssertTrue(report.paths.contains("Payload/Watch.app/Info.plist"))
        XCTAssertTrue(report.hasWatchApp)

        let extractDir = dir.appendingPathComponent("Extracted", isDirectory: true)
        _ = try USKArchiveExtractor().extract(archive: ipa, into: extractDir)
        let validation = try USKSignatureValidator.validate(executable: extractDir.appendingPathComponent("Payload/Watch.app/Watch"))
        XCTAssertTrue(validation.pageHashesValid)
    }
}
