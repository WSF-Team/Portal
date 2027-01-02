import Foundation
import Security

// MARK: - Configuration / plan / context

public struct WSKSigningConfiguration: Sendable, Codable {
    public var bundleIdentifier: String?
    public var displayName: String?
    public var preserveOriginalMetadata: Bool
    public var exportFormat: WSKPackageExporter.ExportFormat
    public var iphoneDeviceID: String?
    public var watchDeviceID: String?
    public var signDate: Date

    public init(
        bundleIdentifier: String? = nil,
        displayName: String? = nil,
        preserveOriginalMetadata: Bool = true,
        exportFormat: WSKPackageExporter.ExportFormat = .ipa,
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

public struct WSKSigningPlanStep: Sendable, Equatable {
    public let order: Int
    public let nodeID: String
    public let relativePath: String
    public let bundleIdentifier: String
    public let kind: WSKBundleKind
    public let platform: WSKPlatform
    public let profilePlatform: WSKPlatform
    public let requiresProvisioningProfile: Bool
    public let requiredDeviceIDs: [String]
}

public struct WSKSigningPlan: Sendable, Equatable {
    public let steps: [WSKSigningPlanStep]
    public let notes: [String]

    public var jsonDescription: String {
        steps.map { "\($0.order). \($0.bundleIdentifier) [\($0.kind.rawValue)] profile=\($0.requiresProvisioningProfile)" }
            .joined(separator: "\n")
    }
}

public struct WSKSigningDependencyGraph: Sendable, Equatable {
    public let bundleGraph: WSKBundleGraph
    public let orderedNodeIDs: [String]

    public static func build(from graph: WSKBundleGraph) -> WSKSigningDependencyGraph {
        WSKSigningDependencyGraph(
            bundleGraph: graph,
            orderedNodeIDs: graph.signingOrder().map(\.id)
        )
    }
}

public enum WSKSigningPlanBuilder {
    public static func makePlan(
        graph: WSKBundleGraph,
        configuration: WSKSigningConfiguration
    ) -> WSKSigningPlan {
        let dependency = WSKSigningDependencyGraph.build(from: graph)
        var steps: [WSKSigningPlanStep] = []
        var notes: [String] = []
        for (index, nodeID) in dependency.orderedNodeIDs.enumerated() {
            guard let node = graph.nodes[nodeID] else { continue }
            let isAppOrExtension: Bool
            switch node.kind {
            case .iosApplication, .watchApplication, .watchKitApplication,
                 .applicationExtension, .widgetExtension, .appIntentExtension, .watchExtension:
                isAppOrExtension = true
            default:
                isAppOrExtension = false
            }
            let isWatchTarget = node.kind == .watchApplication || node.kind == .watchKitApplication
                || node.kind == .watchExtension
                || node.platform == .watchOS
            let profilePlatform: WSKPlatform = isWatchTarget ? .watchOS : .iOS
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
            steps.append(WSKSigningPlanStep(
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
        return WSKSigningPlan(steps: steps, notes: notes)
    }
}

