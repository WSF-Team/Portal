import Foundation
import Security

// MARK: - Configuration / plan / context

public struct USKSigningConfiguration: Sendable, Codable {
    public var bundleIdentifier: String?
    public var displayName: String?
    public var preserveOriginalMetadata: Bool
    public var exportFormat: USKPackageExporter.ExportFormat
    public var iphoneDeviceID: String?
    public var watchDeviceID: String?
    public var signDate: Date

    public init(
        bundleIdentifier: String? = nil,
        displayName: String? = nil,
        preserveOriginalMetadata: Bool = true,
        exportFormat: USKPackageExporter.ExportFormat = .ipa,
        iphoneDeviceID: String? = nil,
        watchDeviceID: String? = nil,
        signDate: Date = Date()
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.preserveOriginalMetadata = preserveOriginalMetadata
        self.exportFormat = exportFormat
        self.iphoneDeviceID = iphoneDeviceID
        self.watchDeviceID = watchDeviceID
        self.signDate = signDate
    }
}

public struct USKSigningPlanStep: Sendable, Equatable {
    public let order: Int
    public let nodeID: String
    public let relativePath: String
    public let bundleIdentifier: String
    public let kind: USKBundleKind
    public let platform: USKPlatform
    public let profilePlatform: USKPlatform
    public let requiresProvisioningProfile: Bool
    public let requiredDeviceIDs: [String]
}

public struct USKSigningPlan: Sendable, Equatable {
    public let steps: [USKSigningPlanStep]
    public let notes: [String]

    public var jsonDescription: String {
        steps.map { "\($0.order). \($0.bundleIdentifier) [\($0.kind.rawValue)] profile=\($0.requiresProvisioningProfile)" }
            .joined(separator: "\n")
    }
}

public struct USKSigningDependencyGraph: Sendable, Equatable {
    public let bundleGraph: USKBundleGraph
    public let orderedNodeIDs: [String]

    public static func build(from graph: USKBundleGraph) -> USKSigningDependencyGraph {
        USKSigningDependencyGraph(
            bundleGraph: graph,
            orderedNodeIDs: graph.signingOrder().map(\.id)
        )
    }
}

public enum USKSigningPlanBuilder {
    public static func makePlan(
        graph: USKBundleGraph,
        configuration: USKSigningConfiguration
    ) -> USKSigningPlan {
        let dependency = USKSigningDependencyGraph.build(from: graph)
        var steps: [USKSigningPlanStep] = []
        var notes: [String] = []
        for (index, nodeID) in dependency.orderedNodeIDs.enumerated() {
            guard let node = graph.nodes[nodeID] else { continue }
            let isAppOrExtension: Bool
            switch node.kind {
            case .iosApplication, .tvosApplication, .visionOSApplication, .watchApplication, .watchKitApplication,
                 .applicationExtension, .widgetExtension, .appIntentExtension, .watchExtension:
                isAppOrExtension = true
            default:
                isAppOrExtension = false
            }
            let isWatchTarget = node.kind == .watchApplication || node.kind == .watchKitApplication
                || node.kind == .watchExtension
                || node.platform == .watchOS
            let profilePlatform: USKPlatform
            if isWatchTarget {
                profilePlatform = .watchOS
            } else if node.kind == .tvosApplication || node.platform == .tvOS {
                profilePlatform = .tvOS
            } else if node.kind == .visionOSApplication || node.platform == .visionOS {
                profilePlatform = .visionOS
            } else {
                profilePlatform = .iOS
            }
            var devices: [String] = []
            if isAppOrExtension {
                if isWatchTarget {
                    if let id = configuration.watchDeviceID, !id.isEmpty { devices.append(id) }
                } else {
                    if let id = configuration.iphoneDeviceID, !id.isEmpty { devices.append(id) }
                }
            }
            if !isAppOrExtension {
                notes.append("\(node.signingIdentifier): signed as nested code without its own provisioning profile.")
            }
            steps.append(USKSigningPlanStep(
                order: index,
                nodeID: nodeID,
                relativePath: node.relativePath,
                bundleIdentifier: node.bundleIdentifier ?? node.signingIdentifier,
                kind: node.kind,
                platform: node.platform,
                profilePlatform: profilePlatform,
                requiresProvisioningProfile: isAppOrExtension,
                requiredDeviceIDs: isAppOrExtension ? devices : []
            ))
        }
        if graph.packageKind == .standaloneWatchApplication {
            notes.append("Standalone watchOS application: a companion iOS application is needed for computer-free delivery. Portal cannot convert it into a companion app without rebuilding.")
        }
        return USKSigningPlan(steps: steps, notes: notes)
    }
}

