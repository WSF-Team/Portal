import Foundation
import UniversalSigningKit
import USKZsignEngine

public enum VSKExportFormat: String, Codable, Sendable, CaseIterable {
    case ipa
    case appDirectory

    var packageFormat: USKPackageExporter.ExportFormat {
        self == .ipa ? .ipa : .appDirectory
    }
}

public struct VSKExportResult: Codable, Sendable, Equatable {
    public let url: URL
    public let format: VSKExportFormat
    public let byteCount: Int64
    public let spatialResourceCount: Int
}

public struct VSKProfileRequirement: Codable, Sendable, Equatable {
    public let bundleIdentifier: String
    public let relativePath: String
    public let isNativeVisionOS: Bool
}

/// Exports signed visionOS packages and reports which spatial resources were
/// sealed. Zsign copies and hashes resources; it never edits them.
public enum VSKExporter {
    public static func export(
        applicationURL: URL,
        format: VSKExportFormat = .ipa,
        to destination: URL
    ) async throws -> VSKExportResult {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        let errors = VSKZsignEngine.issues(for: graph).filter { $0.severity == "error" }
        guard errors.isEmpty else {
            throw USKError(
                .incorrectExecutablePlatform,
                errors.map(\.message).joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Export visionOS package"
            )
        }
        let workspaceRoot = applicationURL.deletingLastPathComponent()
        let spatial = VSKSpatialResourceValidator.spatialResources(in: graph, workspaceRoot: workspaceRoot)
        let exported = try await USKPackageExporter.export(
            signedApplicationURL: applicationURL,
            format: format.packageFormat,
            to: destination
        )
        return VSKExportResult(
            url: exported,
            format: format,
            byteCount: USKZsignByteCounter.byteCount(at: exported),
            spatialResourceCount: spatial.count
        )
    }

    public static func spatialResourcePaths(applicationURL: URL) throws -> [String] {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        return VSKSpatialResourceValidator.spatialResources(in: graph, workspaceRoot: applicationURL.deletingLastPathComponent())
    }

    public static func profileRequirements(for graph: USKBundleGraph) -> [VSKProfileRequirement] {
        guard let root = graph.nodes[graph.rootID] else { return [] }
        let native = VSKBundleInspector.isNativeVisionOS(root)
        return graph.nodes.values.compactMap { node -> VSKProfileRequirement? in
            guard let bundleIdentifier = node.bundleIdentifier, node.executableRelativePath != nil else { return nil }
            return VSKProfileRequirement(
                bundleIdentifier: bundleIdentifier,
                relativePath: node.relativePath,
                isNativeVisionOS: native
            )
        }.sorted { $0.relativePath < $1.relativePath }
    }
}
