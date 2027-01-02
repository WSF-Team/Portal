import Foundation

// MARK: - Capability registry

public enum USKCapabilityStatus: String, Codable, Sendable {
    case verified
    case documentedNotTested
    case experimental
    case unsupported
    case blocked
}

public struct USKCapability: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let status: USKCapabilityStatus
    public let platform: String
    public let detail: String
}

public final class USKCapabilityRegistry: @unchecked Sendable {
    public init() {}

    public func currentPlatform() -> String {
        #if os(macOS)
        return "macOS"
        #elseif os(iOS)
        return "iOS"
        #else
        return "unknown"
        #endif
    }

    public func allCapabilities() -> [USKCapability] {
        let platform = currentPlatform()
        return [
            USKCapability(name: "Local signing (ad-hoc)", status: .verified, platform: platform, detail: "Generates CodeDirectory, requirements, resource seal and SuperBlob locally. Tested with automated tests."),
            USKCapability(name: "Local CMS signing", status: .verified, platform: platform, detail: "Builds a detached CMS SignedData blob with the user's certificate using Security. Verified end-to-end in automated tests with a generated self-signed PKCS#12 identity; real Apple-issued certificates and codesign comparison are not verified."),
            USKCapability(name: "PKCS#12 certificate import", status: .verified, platform: platform, detail: "Uses Security SecPKCS12Import. Wrong password and malformed data are rejected with specific errors."),
            USKCapability(name: "Provisioning profile parsing and matching", status: .verified, platform: platform, detail: "Parses CMS/XML profiles and matches bundle, team, certificate, platform, expiration and devices."),
            USKCapability(name: "Recursive bundle graph signing", status: .verified, platform: platform, detail: "Builds the containment graph, signs nested executables first, then containing apps."),
            USKCapability(name: "Watch app package classification", status: .verified, platform: platform, detail: "Detects iOS apps with Watch/*.app, standalone watchOS apps, legacy WatchKit apps and simulator builds from Mach-O platform data."),
            USKCapability(name: "iOS OTA companion installation manifest", status: .verified, platform: platform, detail: "Builds a valid OTA manifest for a signed iOS package. Delivery uses Portal's existing local server."),
            USKCapability(name: "Computer-free watchOS app installation", status: .blocked, platform: platform, detail: "iOS exposes no public API for a third-party app to install a watchOS app. The embedded watch app is handed to the system; installation must be confirmed on hardware."),
            USKCapability(name: "Verifying watch app launched on device", status: .blocked, platform: platform, detail: "No public API reports watch app launch state to a third-party iOS app."),
            USKCapability(name: "Companion wrapping of standalone watch apps", status: .unsupported, platform: platform, detail: "Standalone watch apps cannot be converted into companion apps by changing metadata. Only apps built with a companion relationship can be embedded."),
            USKCapability(name: "macOS CoreDevice installation", status: .documentedNotTested, platform: "macOS", detail: "Uses xcrun devicectl when available. Not tested against a physical device in this environment."),
            USKCapability(name: "Direct watchOS installation (experimental)", status: .disabled, platform: platform, detail: "Disabled by default. No legitimate third-party iOS interface is known.")
        ]
    }

    public func status(of name: String) -> USKCapabilityStatus {
        allCapabilities().first { $0.name == name }?.status ?? .unsupported
    }
}

private extension USKCapabilityStatus {
    static var disabled: USKCapabilityStatus { .blocked }
}

// MARK: - Operation state / session

public enum USKOperationState: String, Codable, Sendable {
    case idle
    case validating
    case importing
    case inspecting
    case awaitingSigningAssets
    case signing
    case validatingSignature
    case exporting
    case awaitingInstallation
    case installing
    case completed
    case failed
    case cancelled
    case installationUnverified
}

public final class USKOperationSession: @unchecked Sendable, Identifiable {
    public let id: String
    public let kind: String
    private let lock = NSLock()
    private var _state: USKOperationState = .idle
    private var _progress: Double = 0
    private var _stage: String = ""
    private var _error: USKError?
    private let _startedAt = Date()
    private var _finishedAt: Date?
    private var _cancelled = false

    public init(id: String = UUID().uuidString, kind: String) {
        self.id = id
        self.kind = kind
    }

    public var state: USKOperationState {
        lock.lock(); defer { lock.unlock() }; return _state
    }

    public var progress: Double {
        lock.lock(); defer { lock.unlock() }; return _progress
    }

    public var stage: String {
        lock.lock(); defer { lock.unlock() }; return _stage
    }

    public var error: USKError? {
        lock.lock(); defer { lock.unlock() }; return _error
    }

    public var startedAt: Date { _startedAt }

    public var finishedAt: Date? {
        lock.lock(); defer { lock.unlock() }; return _finishedAt
    }

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }; return _cancelled
    }

    public func update(_ state: USKOperationState, progress: Double? = nil, stage: String? = nil) {
        lock.lock()
        _state = state
        if let progress { _progress = max(0, min(1, progress)) }
        if let stage { _stage = stage }
        if state == .completed || state == .failed || state == .cancelled { _finishedAt = Date() }
        lock.unlock()
    }

    public func fail(_ error: USKError) {
        lock.lock()
        _error = error
        _state = error.category == .cancelled ? .cancelled : .failed
        _finishedAt = Date()
        lock.unlock()
    }

    public func cancel() {
        lock.lock()
        _cancelled = true
        _state = .cancelled
        _finishedAt = Date()
        lock.unlock()
    }

    public func reporter() -> USKProgressReporter {
        USKProgressReporter { [weak self] progress, stage in
            self?.update(.signing, progress: progress, stage: stage)
        }
    }
}

// MARK: - Operation journal / crash recovery

public struct USKJournalEntry: Codable, Sendable {
    public let id: String
    public let kind: String
    public let state: String
    public let workspacePath: String?
    public let timestamp: Date
    public let detail: String?

    public init(id: String = UUID().uuidString, kind: String, state: String, workspacePath: String? = nil, timestamp: Date = Date(), detail: String? = nil) {
        self.id = id
        self.kind = kind
        self.state = state
        self.workspacePath = workspacePath
        self.timestamp = timestamp
        self.detail = detail
    }
}

public final class USKOperationJournal: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("UniversalSigningKit", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.fileURL = folder.appendingPathComponent("operations.json")
    }

    public func append(_ entry: USKJournalEntry) {
        lock.lock()
        defer { lock.unlock() }
        var entries = _read()
        entries.append(entry)
        if entries.count > 500 { entries.removeFirst(entries.count - 500) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    public func entries() -> [USKJournalEntry] {
        lock.lock()
        defer { lock.unlock() }
        return _read()
    }

    private func _read() -> [USKJournalEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([USKJournalEntry].self, from: data)) ?? []
    }
}

public final class USKCrashRecoveryManager: @unchecked Sendable {
    private let journal: USKOperationJournal

    public init(journal: USKOperationJournal = USKOperationJournal()) {
        self.journal = journal
    }

    public func beginOperation(kind: String, workspacePath: URL?) -> String {
        let entry = USKJournalEntry(kind: kind, state: "started", workspacePath: workspacePath?.path)
        journal.append(entry)
        return entry.id
    }

    public func finishOperation(id: String, kind: String, state: String) {
        journal.append(USKJournalEntry(id: id, kind: kind, state: state))
    }

    /// Cleans workspaces left behind by interrupted operations. Only paths
    /// inside the system temporary directory are removed.
    @discardableResult
    public func recoverStaleWorkspaces() -> Int {
        let tempPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let started = journal.entries().filter { $0.state == "started" && $0.workspacePath != nil }
        let finishedIDs = Set(journal.entries().filter { $0.state != "started" }.map(\.id))
        var cleaned = 0
        for entry in started where !finishedIDs.contains(entry.id) {
            guard let path = entry.workspacePath else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.path.hasPrefix(tempPath), url.path.contains("USK") else { continue }
            USKSecureCleanupManager.shared.clean(url)
            journal.append(USKJournalEntry(id: entry.id, kind: entry.kind, state: "recovered"))
            cleaned += 1
        }
        return cleaned
    }
}

// MARK: - Error recovery engine

public enum USKErrorRecoveryEngine {
    public static func recoveryActions(for error: USKError) -> [String] {
        switch error.category {
        case .invalidCertificate:
            return ["Export a valid .p12 with its private key from Keychain Access or Xcode.", "Import the .p12 again with its password."]
        case .incorrectCertificatePassword:
            return ["Check the certificate password.", "Re-export the identity if the password is lost."]
        case .expiredCertificate:
            return ["Create a new development certificate in your Apple Developer account.", "Import the new certificate."]
        case .invalidProvisioningProfile:
            return ["Import a .mobileprovision file that matches this bundle identifier and certificate.", "Regenerate the profile in the Apple Developer portal."]
        case .expiredProvisioningProfile:
            return ["Generate a fresh provisioning profile and import it."]
        case .missingDeviceAuthorization:
            return ["Register the device UDID in your Apple Developer account.", "Edit the profile to include the watch and iPhone devices, then download it again."]
        case .bundleIdentifierMismatch:
            return ["Use a profile with a matching explicit or wildcard App ID.", "Or change the bundle identifier to one the profile authorizes."]
        case .unsupportedArchitecture:
            return ["Use a watchOS app built with a supported Apple Watch architecture (arm64_32, arm64, arm64e or armv7k)."]
        case .incorrectExecutablePlatform:
            return ["Import a device build, not a simulator build."]
        case .unsupportedOperatingSystem:
            return ["Update your devices or use an app with a lower minimum OS version."]
        case .entitlementMismatch:
            return ["Enable the needed capabilities for the App ID and regenerate the provisioning profile."]
        case .invalidApplicationStructure:
            return ["Import a complete .ipa, .app, .xcarchive or .zip exported from Xcode."]
        case .companionRelationshipMismatch:
            return ["Use the original iOS companion application for an embedded watch app.", "Rebuild the watch app with an iOS companion target in Xcode."]
        case .insufficientStorage:
            return ["Free storage space and try again."]
        case .signingFailure, .signatureValidationFailure:
            return ["Review the diagnostics and retry.", "Check that the executable is not encrypted."]
        case .installationProviderUnavailable:
            return ["Use iOS OTA installation of an iOS companion app.", "On macOS, install Xcode command line tools for devicectl."]
        case .installationRejected:
            return ["Check Developer Mode and device trust.", "Confirm the provisioning profile includes the device."]
        case .deviceUnavailable:
            return ["Connect and unlock the device, or pair the Apple Watch."]
        case .installationStatusUnverified:
            return ["Check the Watch app > Available Apps on iPhone to confirm installation."]
        case .unsupportedFeature:
            return ["This capability is not supported for the selected package."]
        case .invalidArchive:
            return ["Re-export the package from Xcode and import it again."]
        case .cancelled:
            return ["Start the operation again."]
        case .internalFailure:
            return ["Export diagnostics and retry."]
        }
    }
}

// MARK: - Signing coordinator / installation coordinator / manager

public final class USKSigningCoordinator: @unchecked Sendable {
    public let signingEngine: USKSigningEngine
    public let packageManager: USKPackageManager
    public let certificateManager: USKCertificateManager
    public let provisioningManager: USKProvisioningManager

    public init(
        signingEngine: USKSigningEngine = USKSigningEngine(),
        packageManager: USKPackageManager = USKPackageManager(),
        certificateManager: USKCertificateManager = USKCertificateManager(),
        provisioningManager: USKProvisioningManager = USKProvisioningManager()
    ) {
        self.signingEngine = signingEngine
        self.packageManager = packageManager
        self.certificateManager = certificateManager
        self.provisioningManager = provisioningManager
    }

    public func sign(
        package: USKImportedPackage,
        certificateID: String? = nil,
        profileUUIDs: [String]? = nil,
        configuration: USKSigningConfiguration = USKSigningConfiguration(),
        session: USKOperationSession? = nil,
        progress: USKProgressReporter? = nil
    ) async throws -> USKSigningResult {
        session?.update(.signing, progress: 0.05, stage: "Preparing signing")
        progress?.report(0.05, "Preparing signing")
        do {
            let certificate = certificateID.flatMap { certificateManager.identity(for: $0) }
            if certificateID != nil && certificate == nil {
                throw USKError(.invalidCertificate, "The selected signing identity is no longer available.", failedOperation: "Start signing")
            }
            let profiles: [USKProvisioningProfile]
            if let profileUUIDs {
                let all = provisioningManager.profiles()
                profiles = all.filter { profileUUIDs.contains($0.uuid) }
            } else {
                profiles = provisioningManager.profiles()
            }
            let result = try await signingEngine.sign(
                workspaceRoot: package.workspaceRoot,
                configuration: configuration,
                certificate: certificate,
                profiles: profiles,
                progress: progress ?? session?.reporter()
            )
            session?.update(.completed, progress: 1, stage: "Signed")
            progress?.report(1.0, "Signed")
            return result
        } catch let error as USKError {
            session?.fail(error)
            throw error
        } catch {
            let mapped = USKError(.signingFailure, "Signing failed.", diagnosticDetail: error.localizedDescription, failedOperation: "Sign package")
            session?.fail(mapped)
            throw mapped
        }
    }
}

public final class USKInstallationCoordinator: @unchecked Sendable {
    public let installationManager: USKInstallationManager
    public let deviceManager: USKDeviceManager

    public init(
        installationManager: USKInstallationManager = USKInstallationManager(),
        deviceManager: USKDeviceManager = USKDeviceManager()
    ) {
        self.installationManager = installationManager
        self.deviceManager = deviceManager
    }

    public func prepareRequest(
        result: USKSigningResult,
        exportedIPA: URL? = nil,
        deviceID: String? = nil,
        payloadURLProvider: (@Sendable () -> URL?)? = nil
    ) -> USKInstallationRequest {
        USKInstallationRequest(
            signedApplicationURL: result.signedApplicationURL,
            signedIPAURL: exportedIPA,
            bundleIdentifier: result.rootBundleIdentifier,
            displayName: result.signedApplicationURL.deletingPathExtension().lastPathComponent,
            version: "1.0",
            packageKind: result.packageKind,
            deviceID: deviceID,
            payloadURLProvider: payloadURLProvider
        )
    }

    public func install(
        request: USKInstallationRequest,
        providerID: String? = nil,
        session: USKOperationSession? = nil
    ) async throws -> USKInstallationResult {
        session?.update(.installing, progress: 0.1, stage: "Installing")
        let result = try await installationManager.install(request, providerID: providerID, progress: session?.reporter())
        if result.outcome == .watchInstalledVerified {
            session?.update(.completed, progress: 1, stage: "Installed")
        } else if result.outcome == .failed {
            session?.update(.failed, progress: 1, stage: "Installation failed")
        } else {
            session?.update(.installationUnverified, progress: 1, stage: "Installation unverified")
        }
        return result
    }
}

/// The main entry point of UniversalSigningKit.
public final class USKManager: @unchecked Sendable {
    public let configuration: USKConfiguration
    public let capabilityRegistry: USKCapabilityRegistry
    public let packageManager: USKPackageManager
    public let certificateManager: USKCertificateManager
    public let provisioningManager: USKProvisioningManager
    public let signingCoordinator: USKSigningCoordinator
    public let installationCoordinator: USKInstallationCoordinator
    public let deviceManager: USKDeviceManager
    public let library: USKApplicationLibrary
    public let journal: USKOperationJournal
    public let crashRecovery: USKCrashRecoveryManager
    public let diagnostics: USKDiagnostics

    public init(configuration: USKConfiguration = USKConfiguration()) {
        self.configuration = configuration
        self.capabilityRegistry = USKCapabilityRegistry()
        self.packageManager = USKPackageManager()
        self.certificateManager = USKCertificateManager()
        self.provisioningManager = USKProvisioningManager()
        self.signingCoordinator = USKSigningCoordinator(
            signingEngine: USKSigningEngine(),
            packageManager: packageManager,
            certificateManager: certificateManager,
            provisioningManager: provisioningManager
        )
        self.installationCoordinator = USKInstallationCoordinator()
        self.deviceManager = USKDeviceManager()
        self.library = USKApplicationLibrary()
        self.journal = USKOperationJournal()
        self.crashRecovery = USKCrashRecoveryManager(journal: journal)
        self.diagnostics = USKDiagnostics.shared
    }

    public func importPackage(at url: URL) async throws -> USKImportedPackage {
        try await packageManager.importPackage(at: url)
    }

    public func sign(
        package: USKImportedPackage,
        certificateID: String?,
        profileUUIDs: [String]?,
        configuration: USKSigningConfiguration,
        progress: USKProgressReporter? = nil
    ) async throws -> USKSigningResult {
        let session = USKOperationSession(kind: "sign")
        let operationID = crashRecovery.beginOperation(kind: "sign", workspacePath: package.workspaceRoot)
        defer { crashRecovery.finishOperation(id: operationID, kind: "sign", state: "finished") }
        do {
            return try await signingCoordinator.sign(
                package: package,
                certificateID: certificateID,
                profileUUIDs: profileUUIDs,
                configuration: configuration,
                session: session,
                progress: progress
            )
        } catch let error as USKError {
            diagnostics.record(error: error)
            if let progress { progress.report(1, "Failed") }
            throw error
        }
    }

    public func export(result: USKSigningResult, format: USKPackageExporter.ExportFormat, to destination: URL) async throws -> URL {
        try await USKPackageExporter.export(signedApplicationURL: result.signedApplicationURL, format: format, to: destination)
    }
}
