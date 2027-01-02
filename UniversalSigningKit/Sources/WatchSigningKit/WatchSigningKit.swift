import Foundation
import UniversalSigningKit

// Watch-specific names over the shared engine. No signing logic is duplicated.

public typealias WSKBundleInspector = USKBundleInspector
public typealias WSKRelationshipValidator = USKBundleRelationshipValidator
public typealias WSKCompanionBuilder = USKCompanionBuilder
public typealias WSKInstallationRequest = USKInstallationRequest
public typealias WSKInstallationResult = USKInstallationResult

public struct WSKCapabilities: Codable, Sendable, Equatable {
    public let supportsInspection: Bool
    public let supportsSigning: Bool
    public let supportsExport: Bool
    public let supportsDirectWatchInstallation: Bool
    public let supportsCompanionInstallation: Bool
    public let computerFreeInstallationVerified: Bool
    public let notes: [String]

    public static let current = WSKCapabilities(
        supportsInspection: true,
        supportsSigning: true,
        supportsExport: true,
        supportsDirectWatchInstallation: false,
        supportsCompanionInstallation: true,
        computerFreeInstallationVerified: false,
        notes: [
            "watchOS packages are signed locally with user-owned assets.",
            "No public iOS API installs a watchOS app directly. The system Watch app installs the embedded watch app after the iOS companion app is installed.",
            "Physical watch installation is not verified in this workspace."
        ]
    )
}

public final class WSKManager: @unchecked Sendable {
    public let engine: USKManager
    public let companionManager: WSKCompanionManager

    public init(engine: USKManager = USKManager()) {
        self.engine = engine
        self.companionManager = WSKCompanionManager()
    }

    public static func capabilities() -> WSKCapabilities { .current }

    public func importPackage(at url: URL) async throws -> USKImportedPackage {
        let package = try await engine.importPackage(at: url)
        guard package.metadata.packageKind.platform == .watchOS || package.metadata.packageKind == .iosWithWatchApplication else {
            throw USKError(
                .incorrectExecutablePlatform,
                "This package does not contain a watchOS application.",
                affectedBundle: package.metadata.bundleIdentifier,
                failedOperation: "Import watchOS package"
            )
        }
        return package
    }

    public func sign(
        package: USKImportedPackage,
        certificateID: String?,
        profileUUIDs: [String]?,
        configuration: USKSigningConfiguration,
        progress: USKProgressReporter? = nil
    ) async throws -> USKSigningResult {
        try await engine.sign(
            package: package,
            certificateID: certificateID,
            profileUUIDs: profileUUIDs,
            configuration: configuration,
            progress: progress
        )
    }
}

public enum WSKCompatibilityEngine {
    /// Returns human-readable blockers. An empty list means the package has
    /// the structure that watchOS signing needs.
    public static func blockers(for graph: USKBundleGraph) -> [String] {
        var blockers: [String] = []
        guard graph.packageKind.isSignable else {
            return ["Unsupported package type: \(graph.packageKind.displayName)."]
        }
        let hasWatch = graph.nodes.values.contains { $0.kind == .watchApplication || $0.kind == .watchKitApplication }
        if !hasWatch {
            blockers.append("No watchOS application was found in the package.")
        }
        for node in graph.nodes.values where node.kind == .watchApplication || node.kind == .watchKitApplication {
            if node.architectures.isEmpty {
                blockers.append("\(node.relativePath): no executable architecture was found.")
            }
            if let platform = Optional(node.platform), platform.isSimulator {
                blockers.append("\(node.relativePath): simulator executables cannot run on Apple Watch.")
            }
        }
        return blockers
    }
}

public enum WSKSigningProvider {
    public static func sign(
        manager: WSKManager,
        package: USKImportedPackage,
        certificateID: String?,
        profileUUIDs: [String]?,
        configuration: USKSigningConfiguration = USKSigningConfiguration(),
        progress: USKProgressReporter? = nil
    ) async throws -> USKSigningResult {
        try await manager.sign(
            package: package,
            certificateID: certificateID,
            profileUUIDs: profileUUIDs,
            configuration: configuration,
            progress: progress
        )
    }
}

/// Pairing facts come from public APIs only. Portal does not replace the
/// system Watch pairing flow.
public final class WSKCompanionManager: @unchecked Sendable {
    private let watchProvider = USKWatchConnectivityDiscoveryProvider()

    public init() {}

    public func pairedWatch() async -> USKDeviceDescriptor? {
        let found = await watchProvider.discover()
        return found.first { $0.isWatch && $0.pairingState == .paired }
    }

    public func relationshipIssues(graph: USKBundleGraph) -> [String] {
        USKBundleRelationshipValidator.validate(graph: graph).map(\.message)
    }
}

public struct WSKInstallationProvider: USKInstallationProvider {
    public let id = "wsk.system-guided"
    public let displayName = "System Watch App Installation (guided)"
    private let companion = USKCompanionInstallationProvider()
    private let ota = USKOTAInstallationProvider()

    public init() {}

    public func capabilities() -> USKInstallationCapabilities { companion.capabilities() }
    public func canInstall(_ request: USKInstallationRequest) -> Bool { companion.canInstall(request) }

    public func install(_ request: USKInstallationRequest, progress: USKProgressReporter?) async throws -> USKInstallationResult {
        guard canInstall(request) else {
            throw USKError(
                .installationProviderUnavailable,
                "Guided Watch installation needs an iOS companion app that contains a watchOS app.",
                affectedBundle: request.bundleIdentifier,
                failedOperation: "Prepare Watch installation"
            )
        }
        if request.payloadURLProvider != nil || request.signedIPAURL != nil {
            var result = try await ota.install(request, progress: progress)
            result = USKInstallationResult(
                providerID: id,
                outcome: result.outcome,
                message: result.message + " Then open Watch > Available Apps on iPhone and tap Install. Portal cannot confirm the result.",
                diagnostics: result.diagnostics + ["watchInstallation=unverified"],
                isWatchInstallationVerified: false,
                manifest: result.manifest
            )
            return result
        }
        return try await companion.install(request, progress: progress)
    }
}
