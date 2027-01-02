import Foundation

// MARK: - Info.plist manager

public enum WSKInfoPlistManager {
    public static let maximumPlistSize = 4 * 1024 * 1024

    public static func url(in bundle: URL) -> URL {
        bundle.appendingPathComponent("Info.plist")
    }

    public static func load(from bundle: URL) throws -> WSKEntitlementDictionary {
        let url = url(in: bundle)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values?.fileSize, Int64(size) > Int64(maximumPlistSize) {
            throw WSKError(.invalidApplicationStructure, "Info.plist is too large.", affectedBundle: bundle.lastPathComponent)
        }
        guard let data = try? Data(contentsOf: url) else {
            throw WSKError(.invalidApplicationStructure, "The bundle has no readable Info.plist.", diagnosticDetail: url.path, affectedBundle: bundle.lastPathComponent)
        }
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw WSKError(.invalidApplicationStructure, "Info.plist is malformed.", diagnosticDetail: error.localizedDescription, affectedBundle: bundle.lastPathComponent)
        }
        guard let dict = object as? [String: Any] else {
            throw WSKError(.invalidApplicationStructure, "Info.plist is not a dictionary.", affectedBundle: bundle.lastPathComponent)
        }
        return dict.mapValues { WSKEntitlementValue(any: $0) }
    }

    public static func write(_ info: WSKEntitlementDictionary, to bundle: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: info.mapValues(\.anyValue), format: .xml, options: 0)
        try data.write(to: url(in: bundle), options: .atomic)
    }

    public static func string(_ key: String, in info: WSKEntitlementDictionary) -> String? {
        info[key]?.stringValue
    }

    public static func bool(_ key: String, in info: WSKEntitlementDictionary) -> Bool? {
        info[key]?.boolValue
    }

    public static func strings(_ key: String, in info: WSKEntitlementDictionary) -> [String] {
        info[key]?.arrayValue?.compactMap(\.stringValue) ?? []
    }
}

// MARK: - Bundle node and graph

public struct WSKBundleNode: Sendable, Equatable, Identifiable {
    public let id: String
    public let relativePath: String
    public let kind: WSKBundleKind
    public let bundleIdentifier: String?
    public let displayName: String?
    public let version: String?
    public let buildVersion: String?
    public let minimumOSVersion: String?
    public let platform: WSKPlatform
    public let architectures: [WSKArchitecture]
    public let executableRelativePath: String?
    public let childIDs: [String]
    public let parentID: String?
    public let isTopLevel: Bool
    public let signingIdentifier: String
    public let info: WSKEntitlementDictionary?

    public var platformName: String { platform.name }
}

public struct WSKBundleGraph: Sendable, Equatable {
    public let rootID: String
    public let nodes: [String: WSKBundleNode]
    public let packageKind: WSKPackageKind
    public let rootBundleIdentifier: String?
    public let watchBundleID: String?
    public let companionBundleID: String?
    public let issues: [String]

    private func depth(_ node: WSKBundleNode) -> Int {
        var d = 0
        var current = node
        while let parent = current.parentID, let parentNode = nodes[parent] {
            d += 1
            current = parentNode
        }
        return d
    }

    /// Nested executable bundles first, then containing applications. The
    /// order follows the real containment graph rather than fixed paths.
    public func signingOrder() -> [WSKBundleNode] {
        nodes.values
            .filter { $0.kind.isExecutable }
            .sorted { lhs, rhs in
                let ld = depth(lhs)
                let rd = depth(rhs)
                if ld != rd { return ld > rd }
                return lhs.relativePath > rhs.relativePath
            }
    }

    public var executableNodes: [WSKBundleNode] {
        nodes.values.filter { $0.kind.isExecutable }.sorted { $0.relativePath < $1.relativePath }
    }

    public var watchApplication: WSKBundleNode? {
        nodes.values.first { $0.kind == .watchApplication || $0.kind == .watchKitApplication }
    }

    public var frameworks: [WSKBundleNode] {
        nodes.values.filter { $0.kind == .framework }
    }

    public var extensions: [WSKBundleNode] {
        nodes.values.filter {
            [.applicationExtension, .widgetExtension, .appIntentExtension, .watchExtension].contains($0.kind)
        }
    }

    public func node(forRelativePath path: String) -> WSKBundleNode? {
        nodes[path]
    }
}

// MARK: - Info.plist helpers

public enum WSKWatchMetadata {
    public static func isWatchOSPlatform(_ info: WSKEntitlementDictionary) -> Bool {
        let platforms = WSKInfoPlistManager.strings("CFBundleSupportedPlatforms", in: info)
        if platforms.contains(where: { $0.caseInsensitiveCompare("WatchOS") == .orderedSame }) { return true }
        if platforms.contains(where: { $0.caseInsensitiveCompare("WatchSimulator") == .orderedSame }) { return true }
        return false
    }

    public static func isIOSPlatform(_ info: WSKEntitlementDictionary) -> Bool {
        let platforms = WSKInfoPlistManager.strings("CFBundleSupportedPlatforms", in: info)
        return platforms.contains(where: {
            $0.caseInsensitiveCompare("iPhoneOS") == .orderedSame || $0.caseInsensitiveCompare("iPhoneSimulator") == .orderedSame
        })
    }

    public static func isWatchKitApp(_ info: WSKEntitlementDictionary) -> Bool {
        WSKInfoPlistManager.bool("WKWatchKitApp", in: info) == true
    }

    public static func isModernWatchApp(_ info: WSKEntitlementDictionary) -> Bool {
        WSKInfoPlistManager.bool("WKApplication", in: info) == true
    }

    public static func isWatchOnly(_ info: WSKEntitlementDictionary) -> Bool {
        WSKInfoPlistManager.bool("WKWatchOnly", in: info) == true
    }

    public static func extensionPoint(_ info: WSKEntitlementDictionary) -> String? {
        guard let extensionInfo = info["NSExtension"]?.anyValue as? [String: Any] else { return nil }
        return extensionInfo["NSExtensionPointIdentifier"] as? String
    }

    public static func watchExtensionAppBundleIdentifier(_ info: WSKEntitlementDictionary) -> String? {
        guard let extensionInfo = info["NSExtension"]?.anyValue as? [String: Any],
              let attributes = extensionInfo["NSExtensionAttributes"] as? [String: Any] else { return nil }
        return attributes["WKAppBundleIdentifier"] as? String
    }

    public static func companionBundleIdentifier(_ info: WSKEntitlementDictionary) -> String? {
        WSKInfoPlistManager.string("WKCompanionAppBundleIdentifier", in: info)
    }
}

// MARK: - Classifier

public enum WSKBundleClassifier {
    public static func classify(
        bundleURL: URL,
        info: WSKEntitlementDictionary,
        executableInspection: WSKExecutableInspection?
    ) -> WSKBundleKind {
        let ext = bundleURL.pathExtension.lowercased()
        let platforms = WSKInfoPlistManager.strings("CFBundleSupportedPlatforms", in: info)
        switch ext {
        case "framework":
            return .framework
        case "dylib":
            return .dynamicLibrary
        case "appex":
            let point = WSKWatchMetadata.extensionPoint(info) ?? ""
            let watchByPlatform = platforms.contains(where: { $0.caseInsensitiveCompare("WatchOS") == .orderedSame })
                || (executableInspection?.isWatchExecutable ?? false)
            if point == "com.apple.watchkit" || watchByPlatform { return .watchExtension }
            if point.contains("widget") { return .widgetExtension }
            if point.contains("appintent") { return .appIntentExtension }
            return .applicationExtension
        case "app":
            let isWatchPlatform = WSKWatchMetadata.isWatchOSPlatform(info)
                || (executableInspection?.isWatchExecutable ?? false)
            if isWatchPlatform {
                if WSKWatchMetadata.isWatchKitApp(info) {
                    return .watchKitApplication
                }
                return .watchApplication
            }
            return .iosApplication
        case "bundle":
            if let inspection = executableInspection, !inspection.file.slices.isEmpty {
                return .executable
            }
            return .resourceBundle
        default:
            if bundleURL.pathExtension.isEmpty == false {
                return .resourceBundle
            }
            return .executable
        }
    }
}

