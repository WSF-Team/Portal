import Foundation

// MARK: - Inspector

public enum USKBundleInspector {
    private static let bundleExtensions: Set<String> = ["app", "appex", "framework", "bundle", "xpc"]

    public static func inspectPackage(at root: URL) throws -> USKBundleGraph {
        // Locate the top-level application bundle.
        let appURL = try USKEmbeddedApplicationResolver.findTopLevelApplication(in: root)
        var nodes: [String: USKBundleNode] = [:]
        var issues: [String] = []

        // Relative paths are always relative to the inspection root, so that
        // callers can resolve them by appending to the same root.
        let standardizedRoot = root.standardizedFileURL.path
        let rootPrefix = standardizedRoot.hasSuffix("/") ? standardizedRoot : standardizedRoot + "/"
        let basePath: String = {
            let appPath = appURL.standardizedFileURL.path
            if appPath.hasPrefix(rootPrefix) {
                return standardizedRoot
            }
            return appURL.deletingLastPathComponent().standardizedFileURL.path
        }()

        func relative(_ url: URL) -> String {
            let full = url.standardizedFileURL.path
            if full.hasPrefix(basePath) {
                var rel = String(full.dropFirst(basePath.count))
                if rel.hasPrefix("/") { rel.removeFirst() }
                return rel
            }
            return url.lastPathComponent
        }

        func scan(_ bundleURL: URL, parentID: String?) throws -> String {
            let rel = relative(bundleURL)
            let info = (try? USKInfoPlistManager.load(from: bundleURL)) ?? [:]
            let executableName = USKInfoPlistManager.string("CFBundleExecutable", in: info)
            var executableURL: URL?
            if let executableName {
                let candidate = bundleURL.appendingPathComponent(executableName)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    executableURL = candidate
                }
            } else if bundleURL.pathExtension.lowercased() == "framework" {
                let name = bundleURL.deletingPathExtension().lastPathComponent
                let candidate = bundleURL.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    executableURL = candidate
                }
            } else if bundleURL.pathExtension.lowercased() == "dylib" {
                executableURL = bundleURL
            }

            var inspection: USKExecutableInspection?
            if let executableURL {
                inspection = try? USKMachOInspector.inspect(url: executableURL)
            }

            let kind = USKBundleClassifier.classify(bundleURL: bundleURL, info: info, executableInspection: inspection)
            let platform = inspection?.file.decodedPlatforms.first
                ?? (USKWatchMetadata.isWatchOSPlatform(info) ? .watchOS
                    : USKWatchMetadata.isTVOSPlatform(info) ? .tvOS
                    : USKWatchMetadata.isVisionOSPlatform(info) ? .visionOS : .iOS)
            let bundleID = USKInfoPlistManager.string("CFBundleIdentifier", in: info)
            let id = rel
            let node = USKBundleNode(
                id: id,
                relativePath: rel,
                kind: kind,
                bundleIdentifier: bundleID,
                displayName: USKInfoPlistManager.string("CFBundleDisplayName", in: info)
                    ?? USKInfoPlistManager.string("CFBundleName", in: info),
                version: USKInfoPlistManager.string("CFBundleShortVersionString", in: info),
                buildVersion: USKInfoPlistManager.string("CFBundleVersion", in: info),
                minimumOSVersion: USKInfoPlistManager.string("MinimumOSVersion", in: info),
                platform: platform,
                architectures: inspection?.architectures ?? [],
                executableRelativePath: executableURL.map { relative($0) },
                childIDs: [],
                parentID: parentID,
                isTopLevel: parentID == nil,
                signingIdentifier: bundleID ?? bundleURL.deletingPathExtension().lastPathComponent,
                info: info
            )
            nodes[id] = node

            // Find nested bundles one level down and keep descending.
            var childIDs: [String] = []
            if let enumerator = FileManager.default.enumerator(
                at: bundleURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                while let item = enumerator.nextObject() as? URL {
                    let ext = item.pathExtension.lowercased()
                    let name = item.lastPathComponent
                    if name == "_CodeSignature" || name == "SC_Info" {
                        enumerator.skipDescendants()
                        continue
                    }
                    let isBundleDir = bundleExtensions.contains(ext) && USKFile.isDirectory(item)
                    let isDylib = ext == "dylib"
                    let isNestedExecutable = isDylib
                    if isBundleDir || isNestedExecutable {
                        let childID = try scan(item, parentID: id)
                        if !childIDs.contains(childID) { childIDs.append(childID) }
                        enumerator.skipDescendants()
                    }
                }
            }
            if !childIDs.isEmpty, let existing = nodes[id] {
                nodes[id] = USKBundleNode(
                    id: existing.id,
                    relativePath: existing.relativePath,
                    kind: existing.kind,
                    bundleIdentifier: existing.bundleIdentifier,
                    displayName: existing.displayName,
                    version: existing.version,
                    buildVersion: existing.buildVersion,
                    minimumOSVersion: existing.minimumOSVersion,
                    platform: existing.platform,
                    architectures: existing.architectures,
                    executableRelativePath: existing.executableRelativePath,
                    childIDs: childIDs.sorted(),
                    parentID: existing.parentID,
                    isTopLevel: existing.isTopLevel,
                    signingIdentifier: existing.signingIdentifier,
                    info: existing.info
                )
            }
            return id
        }

        let rootID = try scan(appURL, parentID: nil)
        guard let rootNode = nodes[rootID] else {
            throw USKError(.invalidApplicationStructure, "The application bundle could not be inspected.")
        }

        // Determine package kind.
        let kind: USKPackageKind
        let watchNode = nodes.values.first { $0.kind == .watchApplication || $0.kind == .watchKitApplication }
        let allSimulator = nodes.values.contains { $0.platform.isSimulator }
        let rootInfo = rootNode.info ?? [:]
        if allSimulator || (rootNode.architectures.isEmpty == false && rootNode.platform.isSimulator) {
            kind = .simulatorApplication
        } else if rootNode.kind == .iosApplication && watchNode != nil {
            kind = .iosWithWatchApplication
        } else if rootNode.kind == .iosApplication {
            kind = .iosApplication
        } else if rootNode.kind == .tvosApplication {
            kind = .tvosApplication
        } else if rootNode.kind == .visionOSApplication {
            kind = .visionOSApplication
        } else if rootNode.kind == .watchKitApplication {
            kind = .legacyWatchKitApplication
        } else if rootNode.kind == .watchApplication {
            if let watch = watchNode, watch.kind == .watchKitApplication {
                kind = .legacyWatchKitApplication
            } else if USKInfoPlistManager.bool("ITSWatchOnlyContainer", in: rootInfo) == true {
                kind = .watchOnlyContainer
            } else {
                kind = .standaloneWatchApplication
            }
        } else {
            kind = .unsupported
        }

        // Relationship checks.
        let companionID = (rootNode.kind == .watchApplication || rootNode.kind == .watchKitApplication)
            ? USKWatchMetadata.companionBundleIdentifier(rootInfo)
            : nil
        if kind == .legacyWatchKitApplication {
            let extensions = nodes.values.filter { $0.kind == .watchExtension }
            if extensions.isEmpty {
                issues.append("Legacy WatchKit app has no WatchKit extension in PlugIns.")
            }
        }
        if kind == .iosWithWatchApplication, let watch = watchNode {
            if let watchCompanion = USKWatchMetadata.companionBundleIdentifier(watch.info ?? [:]) {
                if watchCompanion != rootNode.bundleIdentifier {
                    issues.append("Embedded watch app expects companion \(watchCompanion), but the iOS app is \(rootNode.bundleIdentifier ?? "unknown").")
                }
            }
            if watch.bundleIdentifier == nil {
                issues.append("Embedded watch app has no CFBundleIdentifier.")
            }
        }

        return USKBundleGraph(
            rootID: rootID,
            nodes: nodes,
            packageKind: kind,
            rootBundleIdentifier: rootNode.bundleIdentifier,
            watchBundleID: watchNode?.bundleIdentifier,
            companionBundleID: companionID,
            issues: issues
        )
    }
}

// MARK: - Embedded application resolver

public enum USKEmbeddedApplicationResolver {
    public static func findTopLevelApplication(in root: URL) throws -> URL {
        let fm = FileManager.default
        if root.pathExtension.lowercased() == "app" && USKFile.isDirectory(root) {
            return root
        }
        if let payload = try? _appInsidePayload(root) {
            return payload
        }
        // A watch app can live inside Watch/ of an extracted package.
        let watchDir = root.appendingPathComponent("Watch", isDirectory: true)
        if USKFile.isDirectory(watchDir),
           let contents = try? fm.contentsOfDirectory(at: watchDir, includingPropertiesForKeys: nil),
           let watchApp = contents.first(where: { $0.pathExtension.lowercased() == "app" }) {
            return watchApp
        }
        // Single app bundle in the directory.
        if let contents = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]),
           let app = contents.first(where: { $0.pathExtension.lowercased() == "app" }) {
            return app
        }
        throw USKError(
            .invalidApplicationStructure,
            "No application bundle was found in the package.",
            diagnosticDetail: "Expected Payload/*.app, a .app directory, or a Watch/*.app bundle.",
            failedOperation: "Inspect package"
        )
    }

    private static func _appInsidePayload(_ root: URL) throws -> URL {
        let payload = root.appendingPathComponent("Payload", isDirectory: true)
        guard USKFile.isDirectory(payload) else {
            throw USKError(.invalidApplicationStructure, "No Payload directory.")
        }
        let contents = try FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)
        let apps = contents.filter { $0.pathExtension.lowercased() == "app" }
        guard let app = apps.first else {
            throw USKError(.invalidApplicationStructure, "Payload contains no .app bundle.")
        }
        if apps.count > 1 {
            throw USKError(.invalidApplicationStructure, "Payload contains more than one application bundle.")
        }
        return app
    }

    public static func findWatchApplication(in graph: USKBundleGraph) -> USKBundleNode? {
        if let watch = graph.watchApplication { return watch }
        return graph.nodes.values.first { node in
            let ext = node.relativePath.lowercased()
            return ext.contains("/watch/") && ext.hasSuffix(".app")
        }
    }
}

