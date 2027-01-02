import Foundation

// MARK: - Companion template

public struct WSKCompanionTemplate: Sendable, Equatable {
    public let name: String
    public let applicationURL: URL
    public let bundleIdentifier: String
    public let watchDirectoryName: String
}

public final class WSKCompanionTemplateManager: @unchecked Sendable {
    private let lock = NSLock()
    private var _templates: [WSKCompanionTemplate] = []

    public init(applicationSupportDirectory: URL? = nil) {
        self.applicationSupportDirectory = applicationSupportDirectory
    }

    public let applicationSupportDirectory: URL?

    /// Registers a precompiled iOS companion template bundle (.app) that ships
    /// with the host app. No code is compiled on the user's device.
    @discardableResult
    public func registerTemplate(applicationURL: URL) throws -> WSKCompanionTemplate {
        guard WSKFile.isDirectory(applicationURL), applicationURL.pathExtension.lowercased() == "app" else {
            throw WSKError(.companionRelationshipMismatch, "The companion template is not an .app bundle.", diagnosticDetail: applicationURL.lastPathComponent)
        }
        let info = try WSKInfoPlistManager.load(from: applicationURL)
        guard let bundleID = WSKInfoPlistManager.string("CFBundleIdentifier", in: info), !bundleID.isEmpty else {
            throw WSKError(.companionRelationshipMismatch, "The companion template has no bundle identifier.")
        }
        guard WSKWatchMetadata.isIOSPlatform(info) || WSKWatchMetadata.isWatchOSPlatform(info) == false else {
            throw WSKError(.companionRelationshipMismatch, "The companion template must be an iOS application.")
        }
        let template = WSKCompanionTemplate(
            name: WSKInfoPlistManager.string("CFBundleDisplayName", in: info) ?? applicationURL.deletingPathExtension().lastPathComponent,
            applicationURL: applicationURL,
            bundleIdentifier: bundleID,
            watchDirectoryName: "Watch"
        )
        lock.lock()
        _templates.removeAll { $0.bundleIdentifier == template.bundleIdentifier }
        _templates.append(template)
        lock.unlock()
        return template
    }

    public func templates() -> [WSKCompanionTemplate] {
        lock.lock()
        defer { lock.unlock() }
        return _templates
    }

    /// Discovers templates shipped in a host resource directory.
    public func discoverTemplates(in directory: URL) -> [WSKCompanionTemplate] {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        var found: [WSKCompanionTemplate] = []
        for item in contents where item.pathExtension.lowercased() == "app" {
            if let template = try? registerTemplate(applicationURL: item) { found.append(template) }
        }
        return found
    }
}

// MARK: - Relationship resolver

public enum WSKCompanionRelationshipResolver {
    public static func expectedCompanionIdentifier(forWatchApp info: WSKEntitlementDictionary) -> String? {
        WSKWatchMetadata.companionBundleIdentifier(info)
    }

    public static func validate(watchAppInfo: WSKEntitlementDictionary, companionBundleID: String) throws {
        guard let expected = expectedCompanionIdentifier(forWatchApp: watchAppInfo) else {
            throw WSKError(
                .companionRelationshipMismatch,
                "The watch app is not built with a companion relationship (no WKCompanionAppBundleIdentifier).",
                affectedBundle: WSKInfoPlistManager.string("CFBundleIdentifier", in: watchAppInfo),
                failedOperation: "Validate companion relationship",
                recoverySuggestion: "Only watch apps built with both an iOS and a watchOS target can be packaged as a companion."
            )
        }
        guard expected == companionBundleID else {
            throw WSKError(
                .companionRelationshipMismatch,
                "The watch app expects companion \(expected), but the template is \(companionBundleID).",
                failedOperation: "Validate companion relationship"
            )
        }
    }
}

// MARK: - Companion builder / validator

public struct WSKCompanionBuildResult: Sendable {
    public let companionApplicationURL: URL
    public let companionBundleIdentifier: String
    public let embeddedWatchBundleIdentifier: String
    public let warnings: [String]
}

public final class WSKCompanionBuilder: @unchecked Sendable {
    public init() {}

    /// Embeds a compatible watchOS application into a precompiled iOS
    /// companion template. Refuses to convert incompatible standalone apps:
    /// changing Info.plist metadata does not make an app a companion app.
    public func build(
        watchApplicationURL: URL,
        template: WSKCompanionTemplate,
        workspaceRoot: URL
    ) throws -> WSKCompanionBuildResult {
        let fm = FileManager.default
        let watchInfo = try WSKInfoPlistManager.load(from: watchApplicationURL)
        guard let watchID = WSKInfoPlistManager.string("CFBundleIdentifier", in: watchInfo), !watchID.isEmpty else {
            throw WSKError(.invalidApplicationStructure, "The watch application has no bundle identifier.")
        }
        let blockers = WSKBundleRelationshipValidator.companionConversionBlockers(
            root: WSKBundleNode(
                id: watchID,
                relativePath: watchApplicationURL.lastPathComponent,
                kind: WSKWatchMetadata.isWatchOSPlatform(watchInfo) ? .watchApplication : .iosApplication,
                bundleIdentifier: watchID,
                displayName: WSKInfoPlistManager.string("CFBundleDisplayName", in: watchInfo),
                version: WSKInfoPlistManager.string("CFBundleShortVersionString", in: watchInfo),
                buildVersion: WSKInfoPlistManager.string("CFBundleVersion", in: watchInfo),
                minimumOSVersion: WSKInfoPlistManager.string("MinimumOSVersion", in: watchInfo),
                platform: WSKWatchMetadata.isWatchOSPlatform(watchInfo) ? .watchOS : .iOS,
                architectures: [],
                executableRelativePath: nil,
                childIDs: [],
                parentID: nil,
                isTopLevel: true,
                signingIdentifier: watchID,
                info: watchInfo
            )
        )
        if !blockers.isEmpty {
            throw WSKError(
                .companionRelationshipMismatch,
                "This standalone watchOS application cannot be wrapped in a companion application.",
                diagnosticDetail: blockers.joined(separator: " "),
                affectedBundle: watchID,
                failedOperation: "Build companion application",
                recoverySuggestion: "Use the original iOS companion application that was built with this watch app, or rebuild the watch app in Xcode with an iOS companion target."
            )
        }
        try WSKCompanionRelationshipResolver.validate(watchAppInfo: watchInfo, companionBundleID: template.bundleIdentifier)

        let companionURL = workspaceRoot.appendingPathComponent(template.applicationURL.lastPathComponent, isDirectory: true)
        if fm.fileExists(atPath: companionURL.path) {
            try fm.removeItem(at: companionURL)
        }
        try fm.copyItem(at: template.applicationURL, to: companionURL)
        let watchDir = companionURL.appendingPathComponent(template.watchDirectoryName, isDirectory: true)
        try fm.createDirectory(at: watchDir, withIntermediateDirectories: true)
        let embeddedURL = watchDir.appendingPathComponent(watchApplicationURL.lastPathComponent, isDirectory: true)
        try fm.copyItem(at: watchApplicationURL, to: embeddedURL)

        let graph = try WSKBundleInspector.inspectPackage(at: workspaceRoot)
        let findings = WSKBundleRelationshipValidator.validate(graph: graph)
        var warnings = findings.map(\.message)
        if template.bundleIdentifier != graph.rootBundleIdentifier {
            warnings.append("Companion template bundle identifier is \(template.bundleIdentifier).")
        }
        return WSKCompanionBuildResult(
            companionApplicationURL: companionURL,
            companionBundleIdentifier: template.bundleIdentifier,
            embeddedWatchBundleIdentifier: watchID,
            warnings: warnings
        )
    }
}

public enum WSKCompanionValidator {
    public static func validate(companionApplicationURL: URL) throws -> Bool {
        let graph = try WSKBundleInspector.inspectPackage(at: companionApplicationURL.deletingLastPathComponent())
        let findings = WSKBundleRelationshipValidator.validate(graph: graph)
        guard graph.packageKind == .iosWithWatchApplication else {
            return false
        }
        return findings.isEmpty
    }
}
