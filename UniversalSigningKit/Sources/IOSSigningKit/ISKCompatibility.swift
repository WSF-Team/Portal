import Foundation
import UniversalSigningKit

public struct ISKCompatibilityIssue: Codable, Sendable, Equatable {
    public let severity: String
    public let message: String

    public init(severity: String, message: String) {
        self.severity = severity
        self.message = message
    }
}

public enum ISKSimulatorSupport {
    /// True when the inspected package is a simulator build for iPhone/iPad.
    public static func isIOSSimulator(_ graph: USKBundleGraph) -> Bool {
        guard graph.packageKind == .simulatorApplication, let root = graph.nodes[graph.rootID] else { return false }
        if root.platform == .iOSSimulator { return true }
        if let info = root.info, USKWatchMetadata.isIOSPlatform(info) { return true }
        return false
    }
}

/// Structural checks for iOS packages before signing or exporting with the
/// Zsign engine. It never claims that a signature authorizes a device.
public enum ISKCompatibilityEngine {
    public static func issues(for graph: USKBundleGraph) -> [ISKCompatibilityIssue] {
        var issues: [ISKCompatibilityIssue] = []
        guard let root = graph.nodes[graph.rootID] else {
            return [ISKCompatibilityIssue(severity: "error", message: "The package has no root application.")]
        }
        if graph.packageKind == .simulatorApplication {
            if !ISKSimulatorSupport.isIOSSimulator(graph) {
                issues.append(ISKCompatibilityIssue(severity: "error", message: "This simulator app does not target the iOS Simulator."))
            }
            for node in graph.nodes.values where node.executableRelativePath != nil && node.architectures.isEmpty {
                issues.append(ISKCompatibilityIssue(severity: "warning", message: "\(node.relativePath): no executable architecture was found."))
            }
            return issues
        }

        let supported: Set<USKPackageKind> = [
            .iosApplication, .iosWithWatchApplication, .standaloneWatchApplication,
            .legacyWatchKitApplication, .watchOnlyContainer
        ]
        if !supported.contains(graph.packageKind) {
            issues.append(ISKCompatibilityIssue(
                severity: "error",
                message: "This package is \(graph.packageKind.displayName), not an iOS or watchOS package."
            ))
        }
        if root.info?["MinimumOSVersion"] == nil {
            issues.append(ISKCompatibilityIssue(severity: "warning", message: "MinimumOSVersion is missing from Info.plist."))
        }
        for node in graph.nodes.values {
            if node.kind == .applicationExtension || node.kind == .watchExtension
                || node.kind == .widgetExtension || node.kind == .appIntentExtension {
                if node.bundleIdentifier == nil {
                    issues.append(ISKCompatibilityIssue(severity: "error", message: "\(node.relativePath): extension has no bundle identifier."))
                }
                if node.executableRelativePath == nil {
                    issues.append(ISKCompatibilityIssue(severity: "error", message: "\(node.relativePath): extension has no executable."))
                }
            }
            if node.platform.isSimulator {
                issues.append(ISKCompatibilityIssue(
                    severity: "error",
                    message: "\(node.relativePath): simulator executables cannot run on a device. Build for the device."
                ))
            }
        }
        return issues
    }
}
