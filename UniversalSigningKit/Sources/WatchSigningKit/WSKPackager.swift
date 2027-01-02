import Foundation
import UniversalSigningKit
import USKZsignEngine

public enum WSKExportFormat: String, Codable, Sendable, CaseIterable {
    case ipa
    case appDirectory

    var packageFormat: USKPackageExporter.ExportFormat {
        self == .ipa ? .ipa : .appDirectory
    }
}

public struct WSKExportResult: Codable, Sendable, Equatable {
    public let url: URL
    public let format: WSKExportFormat
    public let byteCount: Int64
    public let profileRequirementCount: Int
}

public struct WSKProfileRequirement: Codable, Sendable, Equatable {
    public let bundleIdentifier: String
    public let relativePath: String
    public let kind: String
    public let profilePlatform: String
    public let needsDeviceRegistration: Bool
}

/// Lists every bundle in a watch package that needs provisioning and which
/// profile platform it must use. Companion iOS bundles need iOS profiles;
/// Watch app and extension bundles need watchOS profiles.
public enum WSKPackagingPlanner {
    public static func profileRequirements(for graph: USKBundleGraph) -> [WSKProfileRequirement] {
        graph.nodes.values.compactMap { node -> WSKProfileRequirement? in
            guard let bundleIdentifier = node.bundleIdentifier, node.executableRelativePath != nil else { return nil }
            guard node.kind != .framework && node.kind != .dynamicLibrary else { return nil }
            let isWatch = node.kind == .watchApplication || node.kind == .watchKitApplication || node.kind == .watchExtension
            return WSKProfileRequirement(
                bundleIdentifier: bundleIdentifier,
                relativePath: node.relativePath,
                kind: node.kind.rawValue,
                profilePlatform: isWatch ? "watchOS" : "iOS",
                needsDeviceRegistration: true
            )
        }.sorted { $0.relativePath < $1.relativePath }
    }

    /// A watch-only IPA keeps the Watch app at `Payload/<App>.app`.
    public static func isWatchOnly(_ graph: USKBundleGraph) -> Bool {
        graph.packageKind == .standaloneWatchApplication || graph.packageKind == .watchOnlyContainer
    }
}

public enum WSKExporter {
    public static func export(
        applicationURL: URL,
        format: WSKExportFormat = .ipa,
        to destination: URL
    ) async throws -> WSKExportResult {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        let blockers = WSKDiagnostics.signingBlockers(for: graph)
        guard blockers.isEmpty else {
            throw USKError(
                .companionRelationshipMismatch,
                blockers.joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Export watchOS package"
            )
        }
        let exported = try await USKPackageExporter.export(
            signedApplicationURL: applicationURL,
            format: format.packageFormat,
            to: destination
        )
        return WSKExportResult(
            url: exported,
            format: format,
            byteCount: USKZsignByteCounter.byteCount(at: exported),
            profileRequirementCount: WSKPackagingPlanner.profileRequirements(for: graph).count
        )
    }
}
