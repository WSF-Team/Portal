import Foundation
import UniversalSigningKit

public enum WSKSimulatorSupport {
    /// True when the inspected package is a watchOS simulator build.
    public static func isWatchSimulator(_ graph: USKBundleGraph) -> Bool {
        guard let root = graph.nodes[graph.rootID] else { return false }
        if root.platform == .watchOSSimulator { return true }
        if graph.packageKind == .simulatorApplication, let info = root.info, USKWatchMetadata.isWatchOSPlatform(info) {
            return true
        }
        return false
    }
}

public struct WSKPackageSummary: Codable, Sendable, Equatable {
    public let bundleIdentifier: String?
    public let packageKind: USKPackageKind
    public let watchBundleIdentifiers: [String]
    public let requiresCompanionApplication: Bool
    public let isSimulatorBuild: Bool
}

public enum WSKDiagnostics {
    /// Blockers for signing or installing a watchOS package. Simulator builds
    /// skip the device-platform checks because their Mach-Os target the watch
    /// simulator, not a physical Apple Watch.
    public static func signingBlockers(for graph: USKBundleGraph) -> [String] {
        guard let root = graph.nodes[graph.rootID] else { return ["The package has no root application."] }
        if WSKSimulatorSupport.isWatchSimulator(graph) {
            var blockers: [String] = []
            let watchNodes = graph.nodes.values.filter {
                $0.kind == .watchApplication || $0.kind == .watchKitApplication || $0.kind == .watchExtension
            }
            if watchNodes.isEmpty && root.kind != .watchApplication && root.kind != .watchKitApplication {
                blockers.append("No watchOS application was found in the package.")
            }
            for node in watchNodes where node.architectures.isEmpty {
                blockers.append("\(node.relativePath): no executable architecture was found.")
            }
            return blockers
        }
        return WSKCompatibilityEngine.blockers(for: graph)
    }

    public static func summary(for graph: USKBundleGraph) -> WSKPackageSummary {
        let watchBundleIdentifiers = graph.nodes.values.compactMap { node -> String? in
            guard node.kind == .watchApplication || node.kind == .watchKitApplication || node.kind == .watchExtension else {
                return nil
            }
            return node.bundleIdentifier
        }.sorted()
        return WSKPackageSummary(
            bundleIdentifier: graph.rootBundleIdentifier,
            packageKind: graph.packageKind,
            watchBundleIdentifiers: watchBundleIdentifiers,
            requiresCompanionApplication: graph.packageKind == .iosWithWatchApplication || graph.packageKind == .legacyWatchKitApplication,
            isSimulatorBuild: WSKSimulatorSupport.isWatchSimulator(graph)
        )
    }
}
