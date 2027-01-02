import Foundation
import UniversalSigningKit

public enum TSKInstallationMechanism: String, Codable, Sendable {
    case macCoreDevice
    case exportOnly
    case computerFreeFromIOS
}

public struct TSKCapabilities: Codable, Sendable, Equatable {
    public let platform: String
    public let supportsInspection: Bool
    public let supportsSigning: Bool
    public let supportsExport: Bool
    public let installationMechanisms: [TSKInstallationMechanism]
    public let computerFreeInstallationVerified: Bool
    public let notes: [String]
}

public struct TSKCompatibilityIssue: Codable, Sendable, Equatable {
    public let severity: String
    public let message: String
}

public final class TSKManager: @unchecked Sendable {
    public let engine: USKManager

    public init(engine: USKManager = USKManager()) {
        self.engine = engine
    }

    public static func capabilities() -> TSKCapabilities {
        TSKCapabilities(
            platform: "tvOS",
            supportsInspection: true,
            supportsSigning: true,
            supportsExport: true,
            installationMechanisms: [.exportOnly, .macCoreDevice],
            computerFreeInstallationVerified: false,
            notes: [
                "tvOS packages use the shared signing engine with tvOS provisioning profiles.",
                "Bonjour/AirPlay discovery of an Apple TV does not give an installable developer session.",
                "Apple TV installation needs Xcode or CoreDevice (xcrun devicectl) on a Mac after developer pairing. Portal has not verified iPhone-only tvOS installation.",
                "Re-signing an iOS binary does not make it run on tvOS."
            ]
        )
    }

    public func importPackage(at url: URL) async throws -> USKImportedPackage {
        let package = try await engine.importPackage(at: url)
        guard package.metadata.packageKind == .tvosApplication else {
            throw USKError(
                .incorrectExecutablePlatform,
                "This package is \(package.metadata.packageKind.displayName), not a tvOS application.",
                affectedBundle: package.metadata.bundleIdentifier,
                failedOperation: "Import tvOS package",
                recoverySuggestion: "Import a tvOS app built for Apple TV (CFBundleSupportedPlatforms = AppleTVOS)."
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

public enum TSKBundleInspector {
    /// Inspects a package and returns the graph when it is a tvOS application.
    public static func inspect(at url: URL) throws -> USKBundleGraph {
        let graph = try USKBundleInspector.inspectPackage(at: url)
        guard graph.packageKind == .tvosApplication else {
            throw USKError(
                .incorrectExecutablePlatform,
                "This package is \(graph.packageKind.displayName), not a tvOS application.",
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Inspect tvOS package"
            )
        }
        return graph
    }
}

public enum TSKCompatibilityEngine {
    public static func issues(for graph: USKBundleGraph) -> [TSKCompatibilityIssue] {
        var issues: [TSKCompatibilityIssue] = []
        guard let root = graph.nodes[graph.rootID] else {
            return [TSKCompatibilityIssue(severity: "error", message: "The package has no root application.")]
        }
        if graph.packageKind != .tvosApplication {
            issues.append(TSKCompatibilityIssue(
                severity: "error",
                message: "This package is \(graph.packageKind.displayName). Re-signing does not change the target platform."
            ))
        }
        if !USKWatchMetadata.isTVOSPlatform(root.info ?? [:]) && root.platform != .tvOS {
            issues.append(TSKCompatibilityIssue(
                severity: "error",
                message: "CFBundleSupportedPlatforms does not list AppleTVOS."
            ))
        }
        if root.architectures.contains(where: { !["arm64", "arm64e", "x86_64"].contains($0.name) }) {
            issues.append(TSKCompatibilityIssue(severity: "warning", message: "The executable contains an architecture unusual for tvOS."))
        }
        if root.info?["MinimumOSVersion"] == nil {
            issues.append(TSKCompatibilityIssue(severity: "warning", message: "MinimumOSVersion is missing from Info.plist."))
        }
        for node in graph.nodes.values where node.platform == .iOS {
            issues.append(TSKCompatibilityIssue(
                severity: "warning",
                message: "\(node.relativePath): binary targets iOS, not tvOS."
            ))
        }
        return issues
    }
}

public enum TSKTopShelfValidator {
    /// Top Shelf extensions use the `com.apple.tv-top-shelf` extension point.
    public static func topShelfExtensions(in graph: USKBundleGraph) -> [USKBundleNode] {
        graph.nodes.values.filter { node in
            node.kind == .applicationExtension && USKWatchMetadata.extensionPoint(node.info ?? [:]) == "com.apple.tv-top-shelf"
        }
    }

    public static func issues(in graph: USKBundleGraph) -> [TSKCompatibilityIssue] {
        var issues: [TSKCompatibilityIssue] = []
        for node in topShelfExtensions(in: graph) {
            if node.executableRelativePath == nil {
                issues.append(TSKCompatibilityIssue(severity: "error", message: "\(node.relativePath): Top Shelf extension has no executable."))
            }
            if node.bundleIdentifier == nil {
                issues.append(TSKCompatibilityIssue(severity: "error", message: "\(node.relativePath): Top Shelf extension has no bundle identifier."))
            }
        }
        return issues
    }
}

public enum TSKResourceValidator {
    /// Checks the resources that tvOS apps commonly rely on. Signing preserves
    /// resource files; this validator only reports structure problems.
    public static func issues(for graph: USKBundleGraph, workspaceRoot: URL) -> [TSKCompatibilityIssue] {
        var issues: [TSKCompatibilityIssue] = []
        guard let root = graph.nodes[graph.rootID] else { return [] }
        let appURL = workspaceRoot.appendingPathComponent(root.relativePath)
        let info = root.info ?? [:]
        if info["CFBundleIcons"] == nil && info["CFBundleIconName"] == nil {
            issues.append(TSKCompatibilityIssue(severity: "warning", message: "The tvOS app declares no app icon."))
        }
        for node in graph.nodes.values where node.kind == .resourceBundle {
            let url = workspaceRoot.appendingPathComponent(node.relativePath)
            if !USKFile.isDirectory(url) {
                issues.append(TSKCompatibilityIssue(severity: "error", message: "Resource bundle \(node.relativePath) is missing."))
            }
        }
        if !USKFile.isDirectory(appURL) {
            issues.append(TSKCompatibilityIssue(severity: "error", message: "The application bundle is missing."))
        }
        return issues
    }
}

public enum TSKSigningProvider {
    public static func sign(
        manager: TSKManager,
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

public struct TSKInstallationProvider: USKInstallationProvider {
    public let id = "tsk.tv"
    public let displayName = "Apple TV Installation"

    public init() {}

    public func capabilities() -> USKInstallationCapabilities {
        let hasMacTools = FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun")
        return USKInstallationCapabilities(
            canInstallIOSCompanionApp: false,
            canInstallWatchAppDirectly: false,
            canVerifyWatchInstallation: false,
            requiresMac: true,
            requiresUserInteractionOnWatch: false,
            requiresDeveloperMode: true,
            notes: hasMacTools
                ? ["Transfer the signed package to a Mac and install with Xcode or CoreDevice after pairing the Apple TV.", "iPhone-only tvOS installation is not supported or verified."]
                : ["Apple TV installation needs Xcode or CoreDevice on a Mac. This device has no xcrun.", "Export the signed package and install it from a Mac."]
        )
    }

    public func canInstall(_ request: USKInstallationRequest) -> Bool {
        // Direct installation from Portal is not implemented for tvOS.
        false
    }

    public func install(_ request: USKInstallationRequest, progress: USKProgressReporter?) async throws -> USKInstallationResult {
        progress?.report(1.0, "Installation unavailable")
        throw USKError(
            .installationProviderUnavailable,
            "Portal cannot install a tvOS app directly. Export the signed package and use Xcode or CoreDevice (xcrun devicectl) on a Mac with a paired Apple TV.",
            affectedBundle: request.bundleIdentifier,
            failedOperation: "Install tvOS package",
            recoverySuggestion: "Export the signed package, then install it from a Mac."
        )
    }
}
