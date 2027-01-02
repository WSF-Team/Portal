import Foundation
import UniversalSigningKit

public enum VSKInstallationMechanism: String, Codable, Sendable {
    case macCoreDevice
    case exportOnly
    case computerFreeFromIOS
}

public struct VSKCapabilities: Codable, Sendable, Equatable {
    public let platform: String
    public let supportsInspection: Bool
    public let supportsSigning: Bool
    public let supportsExport: Bool
    public let preservesSpatialResources: Bool
    public let installationMechanisms: [VSKInstallationMechanism]
    public let computerFreeInstallationVerified: Bool
    public let notes: [String]
}

public struct VSKCompatibilityIssue: Codable, Sendable, Equatable {
    public let severity: String
    public let message: String
}

public final class VSKManager: @unchecked Sendable {
    public let engine: USKManager

    public init(engine: USKManager = USKManager()) {
        self.engine = engine
    }

    public static func capabilities() -> VSKCapabilities {
        VSKCapabilities(
            platform: "visionOS",
            supportsInspection: true,
            supportsSigning: true,
            supportsExport: true,
            preservesSpatialResources: true,
            installationMechanisms: [.exportOnly, .macCoreDevice],
            computerFreeInstallationVerified: false,
            notes: [
                "Native visionOS apps and compatible iPad apps are detected separately.",
                "RealityKit, USD/USDZ and Reality Composer Pro resources are sealed and copied unchanged.",
                "visionOS installation needs Xcode or CoreDevice on a Mac. Portal has not verified iPhone-only Vision Pro installation."
            ]
        )
    }

    public func importPackage(at url: URL) async throws -> USKImportedPackage {
        let package = try await engine.importPackage(at: url)
        guard package.metadata.packageKind == .visionOSApplication || package.metadata.packageKind == .iosApplication else {
            throw USKError(
                .incorrectExecutablePlatform,
                "This package is \(package.metadata.packageKind.displayName), not a visionOS or compatible iPad application.",
                affectedBundle: package.metadata.bundleIdentifier,
                failedOperation: "Import visionOS package"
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

public enum VSKBundleInspector {
    public static func inspect(at url: URL) throws -> USKBundleGraph {
        let graph = try USKBundleInspector.inspectPackage(at: url)
        guard graph.packageKind == .visionOSApplication || graph.packageKind == .iosApplication else {
            throw USKError(
                .incorrectExecutablePlatform,
                "This package is \(graph.packageKind.displayName), not a visionOS or compatible iPad application.",
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Inspect visionOS package"
            )
        }
        return graph
    }

    /// A compatible iPad app runs in visionOS compatibility mode. A native app
    /// has CFBundleSupportedPlatforms = visionOS or a visionOS Mach-O platform.
    public static func isNativeVisionOS(_ root: USKBundleNode) -> Bool {
        USKWatchMetadata.isVisionOSPlatform(root.info ?? [:])
            || root.platform == .visionOS
            || root.kind == .visionOSApplication
    }
}

public enum VSKCompatibilityEngine {
    public static func issues(for graph: USKBundleGraph) -> [VSKCompatibilityIssue] {
        var issues: [VSKCompatibilityIssue] = []
        guard let root = graph.nodes[graph.rootID] else {
            return [VSKCompatibilityIssue(severity: "error", message: "The package has no root application.")]
        }
        if graph.packageKind == .visionOSApplication {
            if !USKWatchMetadata.isVisionOSPlatform(root.info ?? [:]) && root.platform != .visionOS {
                issues.append(VSKCompatibilityIssue(severity: "error", message: "CFBundleSupportedPlatforms does not list visionOS."))
            }
        } else if graph.packageKind == .iosApplication {
            issues.append(VSKCompatibilityIssue(
                severity: "info",
                message: "This is an iOS/iPadOS app. It can run on Apple Vision Pro in compatibility mode, not as a native spatial app."
            ))
        } else {
            issues.append(VSKCompatibilityIssue(
                severity: "error",
                message: "This package is \(graph.packageKind.displayName). Re-signing does not change the target platform."
            ))
        }
        if root.architectures.contains(where: { !["arm64", "arm64e"].contains($0.name) }) {
            issues.append(VSKCompatibilityIssue(severity: "warning", message: "The executable contains an architecture unusual for visionOS."))
        }
        return issues
    }
}

public enum VSKSpatialResourceValidator {
    public static let spatialExtensions: Set<String> = [
        "reality", "usdz", "usda", "usdc", "usd", "rcproject", "rkassets"
    ]

    /// Lists spatial resources relative to the workspace. The signer seals all
    /// files in the bundle, so these resources stay intact and verified.
    public static func spatialResources(in graph: USKBundleGraph, workspaceRoot: URL) -> [String] {
        guard let root = graph.nodes[graph.rootID] else { return [] }
        let appURL = workspaceRoot.appendingPathComponent(root.relativePath)
        let base = appURL.resolvingSymlinksInPath().standardizedFileURL.path
        var result: [String] = []
        if let enumerator = FileManager.default.enumerator(at: appURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                let ext = url.pathExtension.lowercased()
                let name = url.lastPathComponent.lowercased()
                if spatialExtensions.contains(ext) || name == "realitykitcontent" || name.hasSuffix(".rkassets") {
                    let full = url.resolvingSymlinksInPath().standardizedFileURL.path
                    let rel: String
                    if full.hasPrefix(base + "/") {
                        rel = String(full.dropFirst(base.count + 1))
                    } else {
                        rel = url.lastPathComponent
                    }
                    result.append(rel)
                }
            }
        }
        return result.sorted()
    }

    public static func issues(for graph: USKBundleGraph, workspaceRoot: URL) -> [VSKCompatibilityIssue] {
        var issues: [VSKCompatibilityIssue] = []
        guard let root = graph.nodes[graph.rootID] else { return [] }
        let appURL = workspaceRoot.appendingPathComponent(root.relativePath)
        for resource in spatialResources(in: graph, workspaceRoot: workspaceRoot) {
            let url = appURL.appendingPathComponent(resource)
            if USKFile.fileSize(url) == 0 {
                issues.append(VSKCompatibilityIssue(severity: "warning", message: "\(resource): spatial resource is empty."))
            }
        }
        for node in graph.nodes.values where node.kind == .framework {
            if node.relativePath.lowercased().contains("realitykit") && node.executableRelativePath == nil {
                issues.append(VSKCompatibilityIssue(severity: "error", message: "\(node.relativePath): framework has no executable."))
            }
        }
        return issues
    }
}

public enum VSKSceneMetadataValidator {
    /// Checks UIApplicationSceneManifest for scene roles. Vision Pro immersive
    /// spaces use the `ImmersiveSpace` scene role.
    public static func sceneRoles(in info: USKEntitlementDictionary) -> [String] {
        guard let manifest = info["UIApplicationSceneManifest"]?.anyValue as? [String: Any],
              let configs = manifest["UISceneConfigurations"] as? [String: Any] else { return [] }
        return configs.keys.sorted()
    }

    public static func hasImmersiveSpace(in info: USKEntitlementDictionary) -> Bool {
        sceneRoles(in: info).contains("ImmersiveSpace")
    }

    public static func issues(for graph: USKBundleGraph) -> [VSKCompatibilityIssue] {
        var issues: [VSKCompatibilityIssue] = []
        guard let root = graph.nodes[graph.rootID] else { return [] }
        let info = root.info ?? [:]
        if graph.packageKind == .visionOSApplication, sceneRoles(in: info).isEmpty {
            issues.append(VSKCompatibilityIssue(severity: "warning", message: "UIApplicationSceneManifest lists no scene configurations."))
        }
        return issues
    }
}

public enum VSKSigningProvider {
    public static func sign(
        manager: VSKManager,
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

public struct VSKInstallationProvider: USKInstallationProvider {
    public let id = "vsk.vision"
    public let displayName = "Apple Vision Pro Installation"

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
                ? ["Transfer the signed package to a Mac and install with Xcode or CoreDevice after developer pairing.", "iPhone-only visionOS installation is not supported or verified."]
                : ["visionOS installation needs Xcode or CoreDevice on a Mac. This device has no xcrun.", "Export the signed package and install it from a Mac."]
        )
    }

    public func canInstall(_ request: USKInstallationRequest) -> Bool {
        false
    }

    public func install(_ request: USKInstallationRequest, progress: USKProgressReporter?) async throws -> USKInstallationResult {
        progress?.report(1.0, "Installation unavailable")
        throw USKError(
            .installationProviderUnavailable,
            "Portal cannot install a visionOS app directly. Export the signed package and use Xcode or CoreDevice (xcrun devicectl) on a Mac with a paired Apple Vision Pro.",
            affectedBundle: request.bundleIdentifier,
            failedOperation: "Install visionOS package",
            recoverySuggestion: "Export the signed package, then install it from a Mac."
        )
    }
}
