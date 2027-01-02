import Foundation

// MARK: - Capabilities / request / result

public struct USKInstallationCapabilities: Codable, Sendable, Equatable {
    public let canInstallIOSCompanionApp: Bool
    public let canInstallWatchAppDirectly: Bool
    public let canVerifyWatchInstallation: Bool
    public let requiresMac: Bool
    public let requiresUserInteractionOnWatch: Bool
    public let requiresDeveloperMode: Bool
    public let notes: [String]

    public init(
        canInstallIOSCompanionApp: Bool,
        canInstallWatchAppDirectly: Bool,
        canVerifyWatchInstallation: Bool,
        requiresMac: Bool,
        requiresUserInteractionOnWatch: Bool,
        requiresDeveloperMode: Bool,
        notes: [String] = []
    ) {
        self.canInstallIOSCompanionApp = canInstallIOSCompanionApp
        self.canInstallWatchAppDirectly = canInstallWatchAppDirectly
        self.canVerifyWatchInstallation = canVerifyWatchInstallation
        self.requiresMac = requiresMac
        self.requiresUserInteractionOnWatch = requiresUserInteractionOnWatch
        self.requiresDeveloperMode = requiresDeveloperMode
        self.notes = notes
    }
}

public struct USKInstallationRequest: Sendable {
    public let signedApplicationURL: URL
    public let signedIPAURL: URL?
    public let bundleIdentifier: String
    public let displayName: String
    public let version: String
    public let packageKind: USKPackageKind
    public let deviceID: String?
    public let payloadURLProvider: (@Sendable () -> URL?)?

    public init(
        signedApplicationURL: URL,
        signedIPAURL: URL? = nil,
        bundleIdentifier: String,
        displayName: String,
        version: String,
        packageKind: USKPackageKind,
        deviceID: String? = nil,
        payloadURLProvider: (@Sendable () -> URL?)? = nil
    ) {
        self.signedApplicationURL = signedApplicationURL
        self.signedIPAURL = signedIPAURL
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.packageKind = packageKind
        self.deviceID = deviceID
        self.payloadURLProvider = payloadURLProvider
    }
}

public enum USKInstallationOutcome: String, Codable, Sendable {
    case submitted
    case iosCompanionInstalled
    case watchInstallSubmitted
    case watchInstalledVerified
    case installationUnverified
    case failed
    case unavailable
}

public struct USKInstallationResult: Sendable {
    public let providerID: String
    public let outcome: USKInstallationOutcome
    public let message: String
    public let diagnostics: [String]
    public let isWatchInstallationVerified: Bool
    /// OTA manifest plist bytes, when the provider prepared one. The host app
    /// (Portal) serves this file through its own installation server; no
    /// network server or automatic handoff is started by UniversalSigningKit.
    public let manifest: Data?

    public init(providerID: String, outcome: USKInstallationOutcome, message: String, diagnostics: [String] = [], isWatchInstallationVerified: Bool = false, manifest: Data? = nil) {
        self.providerID = providerID
        self.outcome = outcome
        self.message = message
        self.diagnostics = diagnostics
        self.isWatchInstallationVerified = isWatchInstallationVerified
        self.manifest = manifest
    }
}

// MARK: - Manifest builder

public enum USKInstallationManifestBuilder {
    /// Builds an OTA installation manifest (itms-services). This manifest only
    /// describes the iOS package; it does not claim that a watchOS app is
    /// installed.
    public static func buildManifest(
        bundleIdentifier: String,
        version: String,
        title: String,
        payloadURL: URL,
        displayImageURL: URL? = nil,
        fullSizeImageURL: URL? = nil
    ) throws -> Data {
        var assets: [[String: String]] = [
            ["kind": "software-package", "url": payloadURL.absoluteString]
        ]
        if let displayImageURL {
            assets.append(["kind": "display-image", "url": displayImageURL.absoluteString])
        }
        if let fullSizeImageURL {
            assets.append(["kind": "full-size-image", "url": fullSizeImageURL.absoluteString])
        }
        let manifest: [String: Any] = [
            "items": [[
                "assets": assets,
                "metadata": [
                    "bundle-identifier": bundleIdentifier,
                    "bundle-version": version,
                    "kind": "software",
                    "title": title
                ]
            ]]
        ]
        return try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)
    }

    public static func installationLink(manifestURL: URL) -> String {
        "itms-services://?action=download-manifest&url=\(manifestURL.absoluteString)"
    }
}

// MARK: - Provider protocol

public protocol USKInstallationProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    func capabilities() -> USKInstallationCapabilities
    func canInstall(_ request: USKInstallationRequest) -> Bool
    func install(_ request: USKInstallationRequest, progress: USKProgressReporter?) async throws -> USKInstallationResult
}

// MARK: - Provider A: OTA companion installation

/// Delivers a signed iOS package through Portal's existing local OTA server.
/// The provider never claims the embedded watch app was installed.
public struct USKOTAInstallationProvider: USKInstallationProvider {
    public let id = "wsk.ota"
    public let displayName = "iOS OTA Installation"

    public init() {}

    public func capabilities() -> USKInstallationCapabilities {
        USKInstallationCapabilities(
            canInstallIOSCompanionApp: true,
            canInstallWatchAppDirectly: false,
            canVerifyWatchInstallation: false,
            requiresMac: false,
            requiresUserInteractionOnWatch: true,
            requiresDeveloperMode: false,
            notes: [
                "Installs the signed iOS application that contains the watch app.",
                "The iOS application may install its embedded watch app only when the paired Watch, system settings and a valid profile allow it. Portal cannot verify or trigger this.",
                "Enable Automatic App Install in the Watch app, or install manually from Watch > Available Apps."
            ]
        )
    }

    public func canInstall(_ request: USKInstallationRequest) -> Bool {
        request.packageKind == .iosWithWatchApplication || request.packageKind == .iosApplication
    }

    public func install(_ request: USKInstallationRequest, progress: USKProgressReporter?) async throws -> USKInstallationResult {
        progress?.report(0.1, "Preparing manifest")
        guard canInstall(request) else {
            throw USKError(
                .installationProviderUnavailable,
                "OTA installation needs an iOS companion application containing the watch app.",
                affectedBundle: request.bundleIdentifier,
                failedOperation: "Prepare OTA installation"
            )
        }
        guard let payloadURL = request.payloadURLProvider?() ?? request.signedIPAURL else {
            throw USKError(
                .installationProviderUnavailable,
                "No signed IPA URL was provided for OTA installation.",
                affectedBundle: request.bundleIdentifier,
                failedOperation: "Prepare OTA installation"
            )
        }
        let manifest = try USKInstallationManifestBuilder.buildManifest(
            bundleIdentifier: request.bundleIdentifier,
            version: request.version,
            title: request.displayName,
            payloadURL: payloadURL
        )
        progress?.report(1.0, "Manifest ready")
        return USKInstallationResult(
            providerID: id,
            outcome: .submittedForOTA,
            message: "The manifest is ready (returned in `manifest`). The host app (Portal) must serve it through its own installation server and open the itms-services link. Watch app installation is managed by the system and is not verified.",
            diagnostics: [
                "payload=\(payloadURL.lastPathComponent)",
                "manifestBytes=\(manifest.count)",
                "watchInstallation=unverified"
            ],
            isWatchInstallationVerified: false,
            manifest: manifest
        )
    }
}

private extension USKInstallationOutcome {
    static var submittedForOTA: USKInstallationOutcome { .submitted }
}

// MARK: - Provider B: System-managed Watch installation

/// Guides the user through the system's legitimate Watch installation flow.
/// There is no public iOS API for a third-party app to install a watchOS app.
public struct USKCompanionInstallationProvider: USKInstallationProvider {
    public let id = "wsk.companion"
    public let displayName = "System Watch App Installation"

    public init() {}

    public func capabilities() -> USKInstallationCapabilities {
        USKInstallationCapabilities(
            canInstallIOSCompanionApp: false,
            canInstallWatchAppDirectly: false,
            canVerifyWatchInstallation: false,
            requiresMac: false,
            requiresUserInteractionOnWatch: true,
            requiresDeveloperMode: true,
            notes: [
                "iOS does not expose a public API that lets a third-party app install a watchOS app directly.",
                "After the signed iOS app is installed, open the Watch app on iPhone, choose the app under Available Apps and tap Install.",
                "Developer Mode on Apple Watch is required for development-signed builds.",
                "Portal cannot control the system Watch app UI."
            ]
        )
    }

    public func canInstall(_ request: USKInstallationRequest) -> Bool {
        request.packageKind == .iosWithWatchApplication
    }

    public func install(_ request: USKInstallationRequest, progress: USKProgressReporter?) async throws -> USKInstallationResult {
        progress?.report(1.0, "Instructions ready")
        return USKInstallationResult(
            providerID: id,
            outcome: .watchInstallSubmitted,
            message: "Follow the system flow: install the signed iOS app, then open Watch > Available Apps > \(request.displayName) > Install. Enabling Automatic App Install can start this automatically when the system allows it.",
            diagnostics: ["watchInstallation=requiresSystemUI"],
            isWatchInstallationVerified: false
        )
    }
}

// MARK: - Provider C: macOS CoreDevice (devicectl)

#if os(macOS)
public struct USKCoreDeviceInstallationProvider: USKInstallationProvider {
    public let id = "wsk.coredevice"
    public let displayName = "CoreDevice (devicectl)"

    public init() {}

    public func capabilities() -> USKInstallationCapabilities {
        let available = FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun")
        return USKInstallationCapabilities(
            canInstallIOSCompanionApp: available,
            canInstallWatchAppDirectly: false,
            canVerifyWatchInstallation: false,
            requiresMac: true,
            requiresUserInteractionOnWatch: true,
            requiresDeveloperMode: true,
            notes: available
                ? ["Uses xcrun devicectl on macOS. It installs the iOS package; watch app installation remains system-managed."]
                : ["Xcode command line tools were not found at /usr/bin/xcrun."]
        )
    }

    public func canInstall(_ request: USKInstallationRequest) -> Bool {
        FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun") && request.deviceID != nil
    }

    public func install(_ request: USKInstallationRequest, progress: USKProgressReporter?) async throws -> USKInstallationResult {
        guard let deviceID = request.deviceID, !deviceID.isEmpty else {
            throw USKError(.deviceUnavailable, "Select a connected device first.", failedOperation: "CoreDevice installation")
        }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun") else {
            throw USKError(.installationProviderUnavailable, "devicectl is not available on this Mac.", failedOperation: "CoreDevice installation")
        }
        let target = request.signedIPAURL ?? request.signedApplicationURL
        progress?.report(0.2, "Starting devicectl")
        let result = try USKProcessRunner.run(
            executable: "/usr/bin/xcrun",
            arguments: ["devicectl", "device", "install", "app", "--device", deviceID, target.path],
            timeout: 600
        )
        progress?.report(1.0, "devicectl finished")
        if result.exitCode != 0 {
            throw USKError(
                .installationRejected,
                "devicectl could not install the application.",
                diagnosticDetail: result.combinedOutput.suffix(800).description,
                affectedBundle: request.bundleIdentifier,
                failedOperation: "CoreDevice installation",
                isRetryable: true
            )
        }
        return USKInstallationResult(
            providerID: id,
            outcome: .iosCompanionInstalled,
            message: "devicectl reported a successful iOS installation. Watch app installation was not verified.",
            diagnostics: [result.combinedOutput.suffix(500).description],
            isWatchInstallationVerified: false
        )
    }
}
#endif

// MARK: - Process runner (macOS)

#if os(macOS)
enum USKProcessRunner {
    struct Output: Sendable {
        let exitCode: Int32
        let combinedOutput: String
    }

    static func run(executable: String, arguments: [String], timeout: TimeInterval = 120) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            process.terminate()
            throw USKError(.installationRejected, "The device tool timed out.", failedOperation: "Run device tool", isRetryable: true)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        return Output(exitCode: process.terminationStatus, combinedOutput: output)
    }
}
#endif

// MARK: - Installation manager

public final class USKInstallationManager: @unchecked Sendable {
    private let lock = NSLock()
    private var _providers: [USKInstallationProvider]
    private let statusMonitor = USKInstallationStatusMonitor()

    public init(providers: [USKInstallationProvider]? = nil) {
        if let providers {
            _providers = providers
        } else {
            var defaults: [USKInstallationProvider] = [
                USKOTAInstallationProvider(),
                USKCompanionInstallationProvider()
            ]
            #if os(macOS)
            defaults.append(USKCoreDeviceInstallationProvider())
            #endif
            _providers = defaults
        }
    }

    public func register(_ provider: USKInstallationProvider) {
        lock.lock()
        _providers.removeAll { $0.id == provider.id }
        _providers.append(provider)
        lock.unlock()
    }

    public func providers() -> [USKInstallationProvider] {
        lock.lock()
        defer { lock.unlock() }
        return _providers
    }

    public func provider(id: String) -> USKInstallationProvider? {
        providers().first { $0.id == id }
    }

    public func capabilitiesByProvider() -> [(id: String, name: String, capabilities: USKInstallationCapabilities)] {
        providers().map { ($0.id, $0.displayName, $0.capabilities()) }
    }

    public func install(
        _ request: USKInstallationRequest,
        providerID: String? = nil,
        progress: USKProgressReporter? = nil
    ) async throws -> USKInstallationResult {
        let candidates = providers()
        let selected: USKInstallationProvider?
        if let providerID {
            selected = candidates.first { $0.id == providerID }
        } else {
            selected = candidates.first { $0.canInstall(request) && $0.capabilities().canInstallIOSCompanionApp }
        }
        guard let provider = selected else {
            throw USKError(
                .installationProviderUnavailable,
                "No installation provider can install this package.",
                affectedBundle: request.bundleIdentifier,
                failedOperation: "Select installation provider",
                recoverySuggestion: "Install a signed iOS companion application containing the watch app, or use the macOS fallback."
            )
        }
        let result: USKInstallationResult
        do {
            result = try await provider.install(request, progress: progress)
        } catch {
            statusMonitor.record(.failed)
            throw error
        }
        statusMonitor.record(result.outcome)
        return result
    }
}

public final class USKInstallationStatusMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var _latest: USKInstallationOutcome = .unavailable
    private var _history: [USKInstallationOutcome] = []

    public init() {}

    public func record(_ outcome: USKInstallationOutcome) {
        lock.lock()
        _latest = outcome
        _history.append(outcome)
        lock.unlock()
    }

    public var latest: USKInstallationOutcome {
        lock.lock()
        defer { lock.unlock() }
        return _latest
    }

    public var history: [USKInstallationOutcome] {
        lock.lock()
        defer { lock.unlock() }
        return _history
    }

    /// Only a verified result counts as installed.
    public var isWatchInstallationVerified: Bool { latest == .watchInstalledVerified }
}
