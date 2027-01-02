import Foundation
import UniversalSigningKit
import USKZsignEngine

public enum TSKExportFormat: String, Codable, Sendable, CaseIterable {
    case ipa
    case appDirectory

    var packageFormat: USKPackageExporter.ExportFormat {
        self == .ipa ? .ipa : .appDirectory
    }
}

public struct TSKExportResult: Codable, Sendable, Equatable {
    public let url: URL
    public let format: TSKExportFormat
    public let byteCount: Int64
    public let topShelfExtensionCount: Int
}

public struct TSKProfileRequirement: Codable, Sendable, Equatable {
    public let bundleIdentifier: String
    public let relativePath: String
    public let isTopShelfExtension: Bool
}

/// Export helpers for signed tvOS packages. The output `.ipa` is a device
/// artifact for Apple TV; simulator installs use the simulator `.app` slice.
public enum TSKExporter {
    public static func export(
        applicationURL: URL,
        format: TSKExportFormat = .ipa,
        to destination: URL
    ) async throws -> TSKExportResult {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        let errors = TSKZsignEngine.issues(for: graph).filter { $0.severity == "error" }
        guard errors.isEmpty else {
            throw USKError(
                .incorrectExecutablePlatform,
                errors.map(\.message).joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Export tvOS package"
            )
        }
        let exported = try await USKPackageExporter.export(
            signedApplicationURL: applicationURL,
            format: format.packageFormat,
            to: destination
        )
        return TSKExportResult(
            url: exported,
            format: format,
            byteCount: USKZsignByteCounter.byteCount(at: exported),
            topShelfExtensionCount: TSKTopShelfValidator.topShelfExtensions(in: graph).count
        )
    }

    /// Every bundle in the app that needs its own tvOS provisioning profile.
    public static func profileRequirements(for graph: USKBundleGraph) -> [TSKProfileRequirement] {
        let topShelfIDs = Set(TSKTopShelfValidator.topShelfExtensions(in: graph).map(\.id))
        return graph.nodes.values.compactMap { node -> TSKProfileRequirement? in
            guard let bundleIdentifier = node.bundleIdentifier, node.executableRelativePath != nil else { return nil }
            return TSKProfileRequirement(
                bundleIdentifier: bundleIdentifier,
                relativePath: node.relativePath,
                isTopShelfExtension: topShelfIDs.contains(node.id)
            )
        }.sorted { $0.relativePath < $1.relativePath }
    }
}
