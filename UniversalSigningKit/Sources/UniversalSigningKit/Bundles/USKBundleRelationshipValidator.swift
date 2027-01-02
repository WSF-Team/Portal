import Foundation

// MARK: - Relationship validator

public enum USKBundleRelationshipValidator {
    public struct Finding: Sendable, Equatable {
        public let key: String
        public let message: String
        public let bundleID: String?
    }

    public static func validate(graph: USKBundleGraph) -> [Finding] {
        var findings: [Finding] = []
        if let root = graph.nodes[graph.rootID] {
            for id in root.childIDs {
                guard let child = graph.nodes[id] else { continue }
                if child.kind == .watchApplication || child.kind == .watchKitApplication {
                    let expectedCompanion = USKWatchMetadata.companionBundleIdentifier(child.info ?? [:])
                    if let expectedCompanion, expectedCompanion != root.bundleIdentifier {
                        findings.append(Finding(
                            key: "WKCompanionAppBundleIdentifier",
                            message: "Watch app companion identifier \(expectedCompanion) does not match iOS bundle identifier \(root.bundleIdentifier ?? "unknown").",
                            bundleID: child.bundleIdentifier
                        ))
                    }
                }
            }
        }
        for node in graph.nodes.values where node.kind == .watchExtension {
            if let watchAppID = USKWatchMetadata.watchExtensionAppBundleIdentifier(node.info ?? [:]) {
                let parentWatch = graph.nodes.values.first { ($0.kind == .watchApplication || $0.kind == .watchKitApplication) && $0.bundleIdentifier == watchAppID }
                if parentWatch == nil {
                    findings.append(Finding(
                        key: "WKAppBundleIdentifier",
                        message: "Watch extension references a watch app that is not in this package: \(watchAppID).",
                        bundleID: node.bundleIdentifier
                    ))
                }
            }
        }
        return findings
    }

    /// Validates a candidate companion-wrap operation. Returns the reasons a
    /// standalone watch app cannot be converted, based on its metadata.
    public static func companionConversionBlockers(root: USKBundleNode) -> [String] {
        var blockers: [String] = []
        guard let info = root.info else { return ["The bundle has no readable Info.plist."] }
        if USKWatchMetadata.isWatchOnly(info) {
            blockers.append("The app declares WKWatchOnly and has no companion relationship; changing metadata does not make it a companion app.")
        }
        if root.kind == .watchApplication && root.platform == .watchOS && USKWatchMetadata.companionBundleIdentifier(info) == nil {
            blockers.append("The standalone watch app has no WKCompanionAppBundleIdentifier and cannot be wrapped without rebuilding it in Xcode with a companion target.")
        }
        return blockers
    }
}
