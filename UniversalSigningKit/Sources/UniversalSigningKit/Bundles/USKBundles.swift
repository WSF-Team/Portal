import Foundation

// MARK: - Info.plist manager

public enum USKInfoPlistManager {
    public static let maximumPlistSize = 4 * 1024 * 1024

    public static func url(in bundle: URL) -> URL {
        bundle.appendingPathComponent("Info.plist")
    }

    public static func load(from bundle: URL) throws -> USKEntitlementDictionary {
        let url = url(in: bundle)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values?.fileSize, Int64(size) > Int64(maximumPlistSize) {
            throw USKError(.invalidApplicationStructure, "Info.plist is too large.", affectedBundle: bundle.lastPathComponent)
        }
        guard let data = try? Data(contentsOf: url) else {
            throw USKError(.invalidApplicationStructure, "The bundle has no readable Info.plist.", diagnosticDetail: url.path, affectedBundle: bundle.lastPathComponent)
        }
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw USKError(.invalidApplicationStructure, "Info.plist is malformed.", diagnosticDetail: error.localizedDescription, affectedBundle: bundle.lastPathComponent)
        }
        guard let dict = object as? [String: Any] else {
            throw USKError(.invalidApplicationStructure, "Info.plist is not a dictionary.", affectedBundle: bundle.lastPathComponent)
        }
        return dict.mapValues { USKEntitlementValue(any: $0) }
    }

    public static func write(_ info: USKEntitlementDictionary, to bundle: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: info.mapValues(\.anyValue), format: .xml, options: 0)
        try data.write(to: url(in: bundle), options: .atomic)
    }

    public static func string(_ key: String, in info: USKEntitlementDictionary) -> String? {
        info[key]?.stringValue
    }

    public static func bool(_ key: String, in info: USKEntitlementDictionary) -> Bool? {
        info[key]?.boolValue
    }

    public static func strings(_ key: String, in info: USKEntitlementDictionary) -> [String] {
        info[key]?.arrayValue?.compactMap(\.stringValue) ?? []
    }
}

// MARK: - Bundle node and graph

public struct USKBundleNode: Sendable, Equatable, Identifiable {
    public let id: String
    public let relativePath: String
    public let kind: USKBundleKind
    public let bundleIdentifier: String?
    public let displayName: String?
    public let version: String?
    public let buildVersion: String?
    public let minimumOSVersion: String?
    public let platform: USKPlatform
    public let architectures: [USKArchitecture]
    public let executableRelativePath: String?
    public let childIDs: [String]
    public let parentID: String?
    public let isTopLevel: Bool
    public let signingIdentifier: String
    public let info: USKEntitlementDictionary?

    public var platformName: String { platform.name }
}

public struct USKBundleGraph: Sendable, Equatable {
    public let rootID: String
    public let nodes: [String: USKBundleNode]
    public let packageKind: USKPackageKind
    public let rootBundleIdentifier: String?
    public let watchBundleID: String?
    public let companionBundleID: String?
    public let issues: [String]

    private func depth(_ node: USKBundleNode) -> Int {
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
    public func signingOrder() -> [USKBundleNode] {
        nodes.values
            .filter { $0.kind.isExecutable }
            .sorted { lhs, rhs in
                let ld = depth(lhs)
                let rd = depth(rhs)
                if ld != rd { return ld > rd }
                return lhs.relativePath > rhs.relativePath
            }
    }

    public var executableNodes: [USKBundleNode] {
        nodes.values.filter { $0.kind.isExecutable }.sorted { $0.relativePath < $1.relativePath }
    }

    public var watchApplication: USKBundleNode? {
        nodes.values.first { $0.kind == .watchApplication || $0.kind == .watchKitApplication }
    }

    public var frameworks: [USKBundleNode] {
        nodes.values.filter { $0.kind == .framework }
    }

    public var extensions: [USKBundleNode] {
        nodes.values.filter {
            [.applicationExtension, .widgetExtension, .appIntentExtension, .watchExtension].contains($0.kind)
        }
    }

    public func node(forRelativePath path: String) -> USKBundleNode? {
        nodes[path]
    }
}

// MARK: - Info.plist helpers

public enum USKWatchMetadata {
    public static func isWatchOSPlatform(_ info: USKEntitlementDictionary) -> Bool {
        let platforms = USKInfoPlistManager.strings("CFBundleSupportedPlatforms", in: info)
        if platforms.contains(where: { $0.caseInsensitiveCompare("WatchOS") == .orderedSame }) { return true }
        if platforms.contains(where: { $0.caseInsensitiveCompare("WatchSimulator") == .orderedSame }) { return true }
        return false
    }

    public static func isIOSPlatform(_ info: USKEntitlementDictionary) -> Bool {
        let platforms = USKInfoPlistManager.strings("CFBundleSupportedPlatforms", in: info)
        return platforms.contains(where: {
            $0.caseInsensitiveCompare("iPhoneOS") == .orderedSame || $0.caseInsensitiveCompare("iPhoneSimulator") == .orderedSame
        })
    }

    public static func isTVOSPlatform(_ info: USKEntitlementDictionary) -> Bool {
        let platforms = USKInfoPlistManager.strings("CFBundleSupportedPlatforms", in: info)
        return platforms.contains(where: {
            $0.caseInsensitiveCompare("AppleTVOS") == .orderedSame || $0.caseInsensitiveCompare("AppleTVSimulator") == .orderedSame
        })
    }

    public static func isVisionOSPlatform(_ info: USKEntitlementDictionary) -> Bool {
        let platforms = USKInfoPlistManager.strings("CFBundleSupportedPlatforms", in: info)
        return platforms.contains(where: {
            $0.caseInsensitiveCompare("visionOS") == .orderedSame || $0.caseInsensitiveCompare("XRSimulator") == .orderedSame
        })
    }

    public static func isWatchKitApp(_ info: USKEntitlementDictionary) -> Bool {
        USKInfoPlistManager.bool("WKWatchKitApp", in: info) == true
    }

    public static func isModernWatchApp(_ info: USKEntitlementDictionary) -> Bool {
        USKInfoPlistManager.bool("WKApplication", in: info) == true
    }

    public static func isWatchOnly(_ info: USKEntitlementDictionary) -> Bool {
        USKInfoPlistManager.bool("WKWatchOnly", in: info) == true
    }

    public static func extensionPoint(_ info: USKEntitlementDictionary) -> String? {
        guard let extensionInfo = info["NSExtension"]?.anyValue as? [String: Any] else { return nil }
        return extensionInfo["NSExtensionPointIdentifier"] as? String
    }

    public static func watchExtensionAppBundleIdentifier(_ info: USKEntitlementDictionary) -> String? {
        guard let extensionInfo = info["NSExtension"]?.anyValue as? [String: Any],
              let attributes = extensionInfo["NSExtensionAttributes"] as? [String: Any] else { return nil }
        return attributes["WKAppBundleIdentifier"] as? String
    }

    public static func companionBundleIdentifier(_ info: USKEntitlementDictionary) -> String? {
        USKInfoPlistManager.string("WKCompanionAppBundleIdentifier", in: info)
    }
}

// MARK: - Classifier

public enum USKBundleClassifier {
    public static func classify(
        bundleURL: URL,
        info: USKEntitlementDictionary,
        executableInspection: USKExecutableInspection?
    ) -> USKBundleKind {
        let ext = bundleURL.pathExtension.lowercased()
        let platforms = USKInfoPlistManager.strings("CFBundleSupportedPlatforms", in: info)
        switch ext {
        case "framework":
            return .framework
        case "dylib":
            return .dynamicLibrary
        case "appex":
            let point = USKWatchMetadata.extensionPoint(info) ?? ""
            let watchByPlatform = platforms.contains(where: { $0.caseInsensitiveCompare("WatchOS") == .orderedSame })
                || (executableInspection?.isWatchExecutable ?? false)
            if point == "com.apple.watchkit" || watchByPlatform { return .watchExtension }
            if point.contains("widget") { return .widgetExtension }
            if point.contains("appintent") { return .appIntentExtension }
            return .applicationExtension
        case "app":
            let isWatchPlatform = USKWatchMetadata.isWatchOSPlatform(info)
                || (executableInspection?.isWatchExecutable ?? false)
            if isWatchPlatform {
                if USKWatchMetadata.isWatchKitApp(info) {
                    return .watchKitApplication
                }
                return .watchApplication
            }
            if executableInspection?.file.decodedPlatforms.contains(.tvOS) == true || USKWatchMetadata.isTVOSPlatform(info) {
                return .tvosApplication
            }
            if executableInspection?.file.decodedPlatforms.contains(.visionOS) == true
                || executableInspection?.file.decodedPlatforms.contains(.visionOSSimulator) == true
                || USKWatchMetadata.isVisionOSPlatform(info) {
                return .visionOSApplication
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

