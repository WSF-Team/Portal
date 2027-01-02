import Foundation
import Security

// MARK: - Entitlement helpers

public enum USKEmbeddedEntitlementsReader {
    /// Reads the XML entitlements blob from an existing code signature.
    public static func readXML(from executableURL: URL) -> Data? {
        guard let data = try? Data(contentsOf: executableURL, options: [.mappedIfSafe]) else { return nil }
        guard let file = try? USKMachOParser.parse(data: data, url: executableURL),
              let slice = file.slices.first, slice.hasCodeSignature else { return nil }
        let start = slice.sliceOffset + Int(slice.codeSignatureOffset)
        let end = start + Int(slice.codeSignatureSize)
        guard start >= 0, end <= data.count else { return nil }
        let blob = data.subdata(in: start..<end)
        guard let magic = USKByteOrder.readBE32(blob, 0), magic == USKCodeSignatureConstants.magicEmbeddedSignature,
              let count = USKByteOrder.readBE32(blob, 8), count <= 16 else { return nil }
        for index in 0..<Int(count) {
            let base = 12 + index * 8
            guard USKByteOrder.readBE32(blob, base) == USKCodeSignatureConstants.slotEntitlements,
                  let offset = USKByteOrder.readBE32(blob, base + 4).map(Int.init),
                  offset + 8 <= blob.count else { continue }
            let length = Int(USKByteOrder.readBE32(blob, offset + 4) ?? 0)
            guard length >= 8, offset + length <= blob.count else { return nil }
            return blob.subdata(in: (offset + 8)..<(offset + length))
        }
        return nil
    }
}

// MARK: - Bundle identifier and metadata rewriting

public enum USKBundleIDManager {
    @discardableResult
    public static func rewriteBundleIdentifiers(
        workspaceRoot: URL,
        graph: USKBundleGraph,
        newRootIdentifier: String
    ) throws -> [String: String] {
        guard let oldRoot = graph.rootBundleIdentifier, !oldRoot.isEmpty else {
            throw USKError(.bundleIdentifierMismatch, "The application has no bundle identifier to rewrite.")
        }
        guard oldRoot != newRootIdentifier else { return [:] }
        var mapping: [String: String] = [:]
        for node in graph.nodes.values {
            guard let oldID = node.bundleIdentifier else { continue }
            guard oldID == oldRoot || oldID.hasPrefix(oldRoot + ".") else { continue }
            let suffix = String(oldID.dropFirst(oldRoot.count))
            let newID = newRootIdentifier + suffix
            mapping[oldID] = newID
            let bundleURL = workspaceRoot.appendingPathComponent(node.relativePath)
            guard var info = try? USKInfoPlistManager.load(from: bundleURL) else { continue }
            rewriteInfo(&info, oldRoot: oldRoot, newRoot: newRootIdentifier)
            try USKInfoPlistManager.write(info, to: bundleURL)
        }
        return mapping
    }

    private static func rewriteInfo(_ info: inout USKEntitlementDictionary, oldRoot: String, newRoot: String) {
        func rewrite(_ value: USKEntitlementValue) -> USKEntitlementValue {
            switch value {
            case .string(let string):
                if string == oldRoot { return .string(newRoot) }
                if string.hasPrefix(oldRoot + ".") {
                    return .string(newRoot + String(string.dropFirst(oldRoot.count)))
                }
                return value
            case .array(let items):
                return .array(items.map(rewrite))
            case .dictionary(let dict):
                return .dictionary(dict.mapValues(rewrite))
            default:
                return value
            }
        }
        for key in ["CFBundleIdentifier", "WKCompanionAppBundleIdentifier"] {
            if let value = info[key] { info[key] = rewrite(value) }
        }
        if let extensions = info["NSExtension"] {
            info["NSExtension"] = rewrite(extensions)
        }
    }
}

public enum USKApplicationMetadataEditor {
    public static func setDisplayName(_ name: String, bundleURL: URL) throws {
        guard var info = try? USKInfoPlistManager.load(from: bundleURL) else { return }
        info["CFBundleDisplayName"] = .string(name)
        info["CFBundleName"] = .string(name)
        try USKInfoPlistManager.write(info, to: bundleURL)
    }
}

// MARK: - Resource seal

public enum USKResourceSealManager {
    /// Builds the resource seal (CodeResources) for a bundle. Returns nil when
    /// the bundle has no resources besides the executable and Info.plist.
    public static func buildSeal(bundleURL: URL, executableRelativePath: String?) throws -> Data? {
        let fm = FileManager.default
        let root = bundleURL.standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let executableRel = executableRelativePath.map { path -> String in
            if path.hasPrefix(rootPath) { return String(path.dropFirst(rootPath.count)) }
            // Match by suffix of the relative path.
            if let range = path.range(of: root.lastPathComponent + "/") {
                return String(path[range.upperBound...])
            }
            return URL(fileURLWithPath: path).lastPathComponent
        }

        var files: [String: Any] = [:]
        var files2: [String: Any] = [:]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else {
            return nil
        }
        while let item = enumerator.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            guard values?.isRegularFile == true else { continue }
            let full = item.standardizedFileURL.path
            guard full.hasPrefix(rootPath) else { continue }
            let relative = String(full.dropFirst(rootPath.count))
            if relative.hasPrefix("_CodeSignature/") || relative == "_CodeSignature" { continue }
            if relative == "Info.plist" { continue }
            if let executableRel, relative == executableRel { continue }
            guard let data = try? Data(contentsOf: item, options: [.mappedIfSafe]) else { continue }
            files[relative] = ["hash": USKHash.sha1(data)]
            files2[relative] = ["hash2": USKHash.sha256(data)]
        }
        guard !files.isEmpty else { return nil }
        let plist: [String: Any] = [
            "files": files,
            "files2": files2,
            "rules": [String: Any](),
            "rules2": [String: Any]()
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    /// Writes _CodeSignature/CodeResources and returns its bytes for sealing.
    @discardableResult
    public static func writeSeal(bundleURL: URL, executableRelativePath: String?) throws -> Data? {
        guard let seal = try buildSeal(bundleURL: bundleURL, executableRelativePath: executableRelativePath) else {
            return nil
        }
        let codeSignatureDir = bundleURL.appendingPathComponent("_CodeSignature", isDirectory: true)
        try FileManager.default.createDirectory(at: codeSignatureDir, withIntermediateDirectories: true)
        let url = codeSignatureDir.appendingPathComponent("CodeResources")
        try seal.write(to: url, options: .atomic)
        return seal
    }
}

// MARK: - Signing result

public struct USKBundleSigningSummary: Codable, Sendable, Equatable {
    public let bundleIdentifier: String
    public let kind: USKBundleKind
    public let relativePath: String
    public let identifier: String
    public let cdHash: String
    public let isAdHoc: Bool
    public let hasCMSSignature: Bool
    public let profileUUID: String?
    public let profileName: String?
    public let authorizedEntitlements: [String]
    public let removedEntitlements: [String]
    public let warnings: [String]
}

public struct USKSigningResult: Sendable {
    public let rootBundleIdentifier: String
    public let packageKind: USKPackageKind
    public let signedApplicationURL: URL
    public let bundles: [USKBundleSigningSummary]
    public let warnings: [String]
    public let plan: USKSigningPlan
    public let completedAt: Date
}

public struct USKSigningContext: Sendable {
    public var configuration: USKSigningConfiguration
    public var certificate: USKCertificateIdentity?
    public var profiles: [USKProvisioningProfile]
    public let workspaceRoot: URL

    public init(configuration: USKSigningConfiguration = USKSigningConfiguration(), certificate: USKCertificateIdentity? = nil, profiles: [USKProvisioningProfile] = [], workspaceRoot: URL) {
        self.configuration = configuration
        self.certificate = certificate
        self.profiles = profiles
        self.workspaceRoot = workspaceRoot
    }
}

