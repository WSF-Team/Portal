import Foundation

// MARK: - Package classifier

public enum WSKPackageClassifier {
    public static func classify(fileURL url: URL) throws -> WSKPackageKind {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw WSKError(.invalidArchive, "The package file does not exist.", diagnosticDetail: url.lastPathComponent)
        }
        if isDir.boolValue {
            if url.pathExtension.lowercased() == "app" {
                let graph = try WSKBundleInspector.inspectPackage(at: url.deletingLastPathComponent())
                return graph.packageKind
            }
            if url.pathExtension.lowercased() == "xcarchive" {
                guard let app = try? _applicationInArchive(url) else {
                    return .invalid
                }
                return try classify(fileURL: app)
            }
            if let graph = try? WSKBundleInspector.inspectPackage(at: url) {
                return graph.packageKind
            }
            return .unsupported
        }
        let report = try WSKArchiveValidator.validate(url: url)
        let paths = report.paths
        let payloadApps = paths.filter { $0.hasPrefix("Payload/") && $0.split(separator: "/").count >= 3 && $0.split(separator: "/")[1].hasSuffix(".app") }
        let archiveApps = paths.filter { $0.hasPrefix("Products/Applications/") && $0.hasSuffix(".app/Info.plist") }
        if payloadApps.isEmpty && archiveApps.isEmpty {
            return .unsupported
        }
        if report.hasWatchApp || paths.contains(where: { $0.lowercased().contains("/watch/") }) {
            return .iosWithWatchApplication
        }
        return .iosApplication
    }

    static func _applicationInArchive(_ archive: URL) throws -> URL {
        let apps = archive.appendingPathComponent("Products/Applications", isDirectory: true)
        let contents = try FileManager.default.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil)
        guard let app = contents.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            throw WSKError(.invalidApplicationStructure, "The archive contains no application in Products/Applications.")
        }
        return app
    }
}

// MARK: - Imported package

public struct WSKImportedPackage: Sendable {
    public let id: String
    public let originalURL: URL
    public let workspaceRoot: URL
    public let applicationURL: URL
    public let graph: WSKBundleGraph
    public let metadata: WSKApplicationMetadata
}

public struct WSKApplicationMetadata: Codable, Sendable, Equatable {
    public let name: String
    public let bundleIdentifier: String?
    public let version: String?
    public let buildVersion: String?
    public let minimumOSVersion: String?
    public let packageKind: WSKPackageKind
    public let watchBundleIdentifier: String?
    public let watchMinimumOSVersion: String?
    public let architectures: [String]
    public let watchArchitectures: [String]
    public let embeddedFrameworks: [String]
    public let embeddedExtensions: [String]
    public let existingSigningStatus: String
    public let requiresCompanionApplication: Bool
    public let iconPath: String?
}

// MARK: - Package manager

public final class WSKPackageManager: @unchecked Sendable {
    private let extractor = WSKArchiveExtractor()

    public init() {}

    /// Imports an .ipa, .app directory, .xcarchive or .zip into an isolated
    /// workspace and inspects the actual contents.
    public func importPackage(at url: URL) async throws -> WSKImportedPackage {
        try Task.checkCancellation()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw WSKError(.invalidArchive, "The package file does not exist.", diagnosticDetail: url.lastPathComponent)
        }
        let workspace = try WSKTemporaryWorkspace(prefix: "WSKImport")
        do {
            let sourceRoot: URL
            if isDir.boolValue {
                if url.pathExtension.lowercased() == "xcarchive" {
                    sourceRoot = try WSKPackageClassifier._applicationInArchive(url)
                } else if url.pathExtension.lowercased() == "app" {
                    sourceRoot = url
                } else {
                    sourceRoot = url
                }
                // Copy the app into a Payload-shaped staging directory.
                let stagingPayload = workspace.root.appendingPathComponent("Payload", isDirectory: true)
                try FileManager.default.createDirectory(at: stagingPayload, withIntermediateDirectories: true)
                let copied = stagingPayload.appendingPathComponent(sourceRoot.lastPathComponent)
                try FileManager.default.copyItem(at: sourceRoot, to: copied)
            } else {
                let kind = try WSKPackageClassifier.classify(fileURL: url)
                guard kind != .invalid && kind != .unsupported else {
                    throw WSKError(
                        .invalidApplicationStructure,
                        "The file is not a supported application package.",
                        diagnosticDetail: url.lastPathComponent,
                        failedOperation: "Import package",
                        recoverySuggestion: "Import an .ipa, .app, .xcarchive or .zip that contains a Payload/*.app bundle."
                    )
                }
                // Validate first, then extract into the workspace.
                let report = try WSKArchiveValidator.validate(url: url)
                let free = WSKDiskSpace.availableBytes(at: workspace.root) ?? Int64.max
                if Int64(report.totalUncompressed) * 2 > free {
                    throw WSKError(.insufficientStorage, "There is not enough free storage to extract this package.", failedOperation: "Import package", isRetryable: true)
                }
                _ = try extractor.extract(archive: url, into: workspace.root)
                // Normalize archives that use Products/Applications.
                let payload = workspace.root.appendingPathComponent("Payload")
                if !WSKFile.isDirectory(payload) {
                    let products = workspace.root.appendingPathComponent("Products/Applications")
                    if let contents = try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil),
                       let app = contents.first(where: { $0.pathExtension.lowercased() == "app" }) {
                        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
                        try FileManager.default.moveItem(at: app, to: payload.appendingPathComponent(app.lastPathComponent))
                    }
                }
            }

            let graph = try WSKBundleInspector.inspectPackage(at: workspace.root)
            guard let root = graph.nodes[graph.rootID] else {
                throw WSKError(.invalidApplicationStructure, "The package has no application bundle.")
            }
            let appURL = workspace.root.appendingPathComponent(root.relativePath)
            let metadata = try buildMetadata(graph: graph, root: root, appURL: appURL, workspaceRoot: workspace.root)
            // Validate executable formats up front with actionable diagnostics.
            try validateStructure(graph: graph, workspaceRoot: workspace.root)
            return WSKImportedPackage(
                id: UUID().uuidString,
                originalURL: url,
                workspaceRoot: workspace.root,
                applicationURL: appURL,
                graph: graph,
                metadata: metadata
            )
        } catch {
            workspace.clean()
            throw error
        }
    }

    private func validateStructure(graph: WSKBundleGraph, workspaceRoot: URL) throws {
        switch graph.packageKind {
        case .simulatorApplication:
            throw WSKError(
                .incorrectExecutablePlatform,
                "Simulator applications cannot be installed on a physical Apple Watch.",
                diagnosticDetail: "The package contains simulator executables.",
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Inspect package",
                recoverySuggestion: "Build the app for a generic iOS/watchOS device in Xcode."
            )
        case .invalid, .unsupported, .watchOnlyContainer:
            throw WSKError(
                .invalidApplicationStructure,
                "This package type is not supported: \(graph.packageKind.displayName).",
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Inspect package"
            )
        default:
            break
        }
        guard graph.nodes.values.contains(where: { $0.kind == .watchApplication || $0.kind == .watchKitApplication }) else {
            throw WSKError(
                .invalidApplicationStructure,
                "The package does not contain a watchOS application.",
                diagnosticDetail: "Supported inputs: an iOS app with Watch/*.app, or a standalone watchOS app.",
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Inspect package"
            )
        }
        for node in graph.nodes.values where node.kind.isExecutable {
            guard let rel = node.executableRelativePath else {
                if node.kind == .resourceBundle || node.kind == .executable { continue }
                throw WSKError(
                    .invalidApplicationStructure,
                    "A bundle is missing its executable.",
                    affectedBundle: node.bundleIdentifier,
                    failedOperation: "Inspect package"
                )
            }
            let url = workspaceRoot.appendingPathComponent(rel)
            let inspection = try WSKMachOInspector.inspect(url: url)
            if inspection.isEncrypted {
                throw WSKError(
                    .unsupportedFeature,
                    "The executable is encrypted and cannot be signed.",
                    affectedBundle: node.bundleIdentifier,
                    failedOperation: "Inspect package",
                    recoverySuggestion: "Only unencrypted applications supplied by the owner can be signed."
                )
            }
            if node.platform.isSimulator {
                throw WSKError(
                    .incorrectExecutablePlatform,
                    "A simulator executable was found in the package.",
                    affectedBundle: node.bundleIdentifier,
                    failedOperation: "Inspect package"
                )
            }
        }
    }

    private func buildMetadata(graph: WSKBundleGraph, root: WSKBundleNode, appURL: URL, workspaceRoot: URL) throws -> WSKApplicationMetadata {
        let watch = graph.watchApplication
        let iconCandidates = ["AppIcon60x60@2x.png", "AppIcon60x60@3x.png", "AppIcon76x76@2x~ipad.png"]
            .map { appURL.appendingPathComponent($0) }
        let icon = iconCandidates.first { FileManager.default.fileExists(atPath: $0.path) }
        let watchInspection: WSKExecutableInspection? = {
            guard let watch, let rel = watch.executableRelativePath else { return nil }
            let url = workspaceRoot.appendingPathComponent(rel)
            return try? WSKMachOInspector.inspect(url: url)
        }()
        return WSKApplicationMetadata(
            name: root.displayName ?? appURL.deletingPathExtension().lastPathComponent,
            bundleIdentifier: root.bundleIdentifier,
            version: root.version,
            buildVersion: root.buildVersion,
            minimumOSVersion: root.minimumOSVersion,
            packageKind: graph.packageKind,
            watchBundleIdentifier: watch?.bundleIdentifier,
            watchMinimumOSVersion: watch?.minimumOSVersion,
            architectures: root.architectures.map(\.name),
            watchArchitectures: watch?.architectures.map(\.name) ?? watchInspection?.architectures.map(\.name) ?? [],
            embeddedFrameworks: graph.frameworks.map(\.bundleIdentifier).compactMap { $0 },
            embeddedExtensions: graph.extensions.map { $0.bundleIdentifier ?? $0.relativePath },
            existingSigningStatus: "Signed (existing signature will be replaced)",
            requiresCompanionApplication: graph.packageKind == .standaloneWatchApplication,
            iconPath: icon?.path
        )
    }
}

// MARK: - Package builder / exporter

public enum WSKPackageBuilder {
    /// Builds an .ipa from a signed application bundle by archiving it as
    /// Payload/<App>.app. Never loads the whole package into memory.
    public static func buildIPA(
        applicationURL: URL,
        to destination: URL,
        progress: ((Double) -> Void)? = nil
    ) throws -> URL {
        let payloadParent = try WSKTemporaryWorkspace(prefix: "WSKPayload")
        defer { payloadParent.clean() }
        let payload = payloadParent.root.appendingPathComponent("Payload", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        let appCopy = payload.appendingPathComponent(applicationURL.lastPathComponent)
        try FileManager.default.copyItem(at: applicationURL, to: appCopy)
        _ = try WSKArchiveWriter.write(
            rootDirectory: payload,
            archivePrefix: "Payload",
            to: destination,
            progress: progress
        )
        return destination
    }
}

public enum WSKPackageExporter {
    public static func export(
        signedApplicationURL: URL,
        format: ExportFormat,
        to destination: URL,
        progress: ((Double) -> Void)? = nil
    ) async throws -> URL {
        switch format {
        case .ipa:
            return try WSKPackageBuilder.buildIPA(applicationURL: signedApplicationURL, to: destination, progress: progress)
        case .appDirectory:
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: signedApplicationURL, to: destination)
            return destination
        }
    }

    public enum ExportFormat: String, Sendable, Codable {
        case ipa
        case appDirectory
    }
}
