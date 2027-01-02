import Foundation

// MARK: - Package classifier

public enum USKPackageClassifier {
    public static func classify(fileURL url: URL) throws -> USKPackageKind {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw USKError(.invalidArchive, "The package file does not exist.", diagnosticDetail: url.lastPathComponent)
        }
        if isDir.boolValue {
            if url.pathExtension.lowercased() == "app" {
                let graph = try USKBundleInspector.inspectPackage(at: url.deletingLastPathComponent())
                return graph.packageKind
            }
            if url.pathExtension.lowercased() == "xcarchive" {
                guard let app = try? _applicationInArchive(url) else {
                    return .invalid
                }
                return try classify(fileURL: app)
            }
            if let graph = try? USKBundleInspector.inspectPackage(at: url) {
                return graph.packageKind
            }
            return .unsupported
        }
        let report = try USKArchiveValidator.validate(url: url)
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
            throw USKError(.invalidApplicationStructure, "The archive contains no application in Products/Applications.")
        }
        return app
    }
}

// MARK: - Imported package

public struct USKImportedPackage: Sendable {
    public let id: String
    public let originalURL: URL
    public let workspaceRoot: URL
    public let applicationURL: URL
    public let graph: USKBundleGraph
    public let metadata: USKApplicationMetadata
}

public struct USKApplicationMetadata: Codable, Sendable, Equatable {
    public let name: String
    public let bundleIdentifier: String?
    public let version: String?
    public let buildVersion: String?
    public let minimumOSVersion: String?
    public let packageKind: USKPackageKind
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

public final class USKPackageManager: @unchecked Sendable {
    private let extractor = USKArchiveExtractor()

    public init() {}

    /// Imports an .ipa, .app directory, .xcarchive or .zip into an isolated
    /// workspace and inspects the actual contents.
    public func importPackage(at url: URL) async throws -> USKImportedPackage {
        try Task.checkCancellation()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw USKError(.invalidArchive, "The package file does not exist.", diagnosticDetail: url.lastPathComponent)
        }
        let workspace = try USKTemporaryWorkspace(prefix: "USKImport")
        do {
            let sourceRoot: URL
            if isDir.boolValue {
                if url.pathExtension.lowercased() == "xcarchive" {
                    sourceRoot = try USKPackageClassifier._applicationInArchive(url)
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
                let kind = try USKPackageClassifier.classify(fileURL: url)
                guard kind != .invalid && kind != .unsupported else {
                    throw USKError(
                        .invalidApplicationStructure,
                        "The file is not a supported application package.",
                        diagnosticDetail: url.lastPathComponent,
                        failedOperation: "Import package",
                        recoverySuggestion: "Import an .ipa, .app, .xcarchive or .zip that contains a Payload/*.app bundle."
                    )
                }
                // Validate first, then extract into the workspace.
                let report = try USKArchiveValidator.validate(url: url)
                let free = USKDiskSpace.availableBytes(at: workspace.root) ?? Int64.max
                if Int64(report.totalUncompressed) * 2 > free {
                    throw USKError(.insufficientStorage, "There is not enough free storage to extract this package.", failedOperation: "Import package", isRetryable: true)
                }
                _ = try extractor.extract(archive: url, into: workspace.root)
                // Normalize archives that use Products/Applications.
                let payload = workspace.root.appendingPathComponent("Payload")
                if !USKFile.isDirectory(payload) {
                    let products = workspace.root.appendingPathComponent("Products/Applications")
                    if let contents = try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil),
                       let app = contents.first(where: { $0.pathExtension.lowercased() == "app" }) {
                        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
                        try FileManager.default.moveItem(at: app, to: payload.appendingPathComponent(app.lastPathComponent))
                    }
                }
            }

            let graph = try USKBundleInspector.inspectPackage(at: workspace.root)
            guard let root = graph.nodes[graph.rootID] else {
                throw USKError(.invalidApplicationStructure, "The package has no application bundle.")
            }
            let appURL = workspace.root.appendingPathComponent(root.relativePath)
            let metadata = try buildMetadata(graph: graph, root: root, appURL: appURL, workspaceRoot: workspace.root)
            // Validate executable formats up front with actionable diagnostics.
            try validateStructure(graph: graph, workspaceRoot: workspace.root)
            return USKImportedPackage(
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

    private func validateStructure(graph: USKBundleGraph, workspaceRoot: URL) throws {
        switch graph.packageKind {
        case .simulatorApplication:
            throw USKError(
                .incorrectExecutablePlatform,
                "Simulator applications cannot be installed on a physical Apple Watch.",
                diagnosticDetail: "The package contains simulator executables.",
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Inspect package",
                recoverySuggestion: "Build the app for a generic iOS/watchOS device in Xcode."
            )
        case .invalid, .unsupported, .watchOnlyContainer:
            throw USKError(
                .invalidApplicationStructure,
                "This package type is not supported: \(graph.packageKind.displayName).",
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Inspect package"
            )
        default:
            break
        }
        guard graph.packageKind.isSignable else {
            throw USKError(
                .invalidApplicationStructure,
                "This package type is not supported: \(graph.packageKind.displayName).",
                diagnosticDetail: "Supported inputs: iOS/iPadOS, watchOS, tvOS and visionOS applications.",
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Inspect package"
            )
        }
        for node in graph.nodes.values where node.kind.isExecutable {
            guard let rel = node.executableRelativePath else {
                if node.kind == .resourceBundle || node.kind == .executable { continue }
                throw USKError(
                    .invalidApplicationStructure,
                    "A bundle is missing its executable.",
                    affectedBundle: node.bundleIdentifier,
                    failedOperation: "Inspect package"
                )
            }
            let url = workspaceRoot.appendingPathComponent(rel)
            let inspection = try USKMachOInspector.inspect(url: url)
            if inspection.isEncrypted {
                throw USKError(
                    .unsupportedFeature,
                    "The executable is encrypted and cannot be signed.",
                    affectedBundle: node.bundleIdentifier,
                    failedOperation: "Inspect package",
                    recoverySuggestion: "Only unencrypted applications supplied by the owner can be signed."
                )
            }
            if node.platform.isSimulator {
                throw USKError(
                    .incorrectExecutablePlatform,
                    "A simulator executable was found in the package.",
                    affectedBundle: node.bundleIdentifier,
                    failedOperation: "Inspect package"
                )
            }
        }
    }

    private func buildMetadata(graph: USKBundleGraph, root: USKBundleNode, appURL: URL, workspaceRoot: URL) throws -> USKApplicationMetadata {
        let watch = graph.watchApplication
        let iconCandidates = ["AppIcon60x60@2x.png", "AppIcon60x60@3x.png", "AppIcon76x76@2x~ipad.png"]
            .map { appURL.appendingPathComponent($0) }
        let icon = iconCandidates.first { FileManager.default.fileExists(atPath: $0.path) }
        let watchInspection: USKExecutableInspection? = {
            guard let watch, let rel = watch.executableRelativePath else { return nil }
            let url = workspaceRoot.appendingPathComponent(rel)
            return try? USKMachOInspector.inspect(url: url)
        }()
        return USKApplicationMetadata(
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

public enum USKPackageBuilder {
    /// Builds an .ipa from a signed application bundle by archiving it as
    /// Payload/<App>.app. Never loads the whole package into memory.
    public static func buildIPA(
        applicationURL: URL,
        to destination: URL,
        progress: ((Double) -> Void)? = nil
    ) throws -> URL {
        let payloadParent = try USKTemporaryWorkspace(prefix: "USKPayload")
        defer { payloadParent.clean() }
        let payload = payloadParent.root.appendingPathComponent("Payload", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        let appCopy = payload.appendingPathComponent(applicationURL.lastPathComponent)
        try FileManager.default.copyItem(at: applicationURL, to: appCopy)
        _ = try USKArchiveWriter.write(
            rootDirectory: payload,
            archivePrefix: "Payload",
            to: destination,
            progress: progress
        )
        return destination
    }
}

public enum USKPackageExporter {
    public static func export(
        signedApplicationURL: URL,
        format: ExportFormat,
        to destination: URL,
        progress: ((Double) -> Void)? = nil
    ) async throws -> URL {
        switch format {
        case .ipa:
            return try USKPackageBuilder.buildIPA(applicationURL: signedApplicationURL, to: destination, progress: progress)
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
