import Foundation
import UniversalSigningKit

public enum USKZsignIssueSeverity: String, Codable, Sendable {
    case warning
    case error
}

public struct USKZsignPreflightIssue: Codable, Sendable, Equatable {
    public let severity: USKZsignIssueSeverity
    public let message: String

    public init(severity: USKZsignIssueSeverity, message: String) {
        self.severity = severity
        self.message = message
    }
}

public struct USKZsignPreflightReport: Sendable, Equatable {
    public let applicationURL: URL
    public let bundleIdentifier: String?
    public let executableName: String?
    public let issues: [USKZsignPreflightIssue]

    public var errors: [USKZsignPreflightIssue] { issues.filter { $0.severity == .error } }
    public var warnings: [USKZsignPreflightIssue] { issues.filter { $0.severity == .warning } }
    public var isReady: Bool { errors.isEmpty }
}

/// Structural and credential checks that run before Zsign touches a bundle.
public enum USKZsignPreflight {
    public static func inspect(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: USKZsignOptions = .init()
    ) -> USKZsignPreflightReport {
        let appURL = applicationURL.standardizedFileURL
        var issues: [USKZsignPreflightIssue] = []
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: appURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            issues.append(.init(severity: .error, message: "The application bundle does not exist: \(appURL.lastPathComponent)."))
            return report(appURL, bundleIdentifier: nil, executableName: nil, issues: issues)
        }
        if appURL.pathExtension.lowercased() != "app" {
            issues.append(.init(severity: .error, message: "Zsign signs an extracted .app bundle. Extract the archive first."))
        }

        let info = (try? USKZsignInfoPlist.load(appURL: appURL)) ?? [:]
        let bundleIdentifier = info["CFBundleIdentifier"] as? String
        let executableName = info["CFBundleExecutable"] as? String
        if bundleIdentifier?.isEmpty != false {
            issues.append(.init(severity: .error, message: "Info.plist has no CFBundleIdentifier."))
        }
        if let executableName, !executableName.isEmpty {
            let executable = appURL.appendingPathComponent(executableName)
            if !fm.fileExists(atPath: executable.path) {
                issues.append(.init(severity: .error, message: "The main executable \(executableName) is missing from the bundle."))
            } else if USKFile.fileSize(executable) == 0 {
                issues.append(.init(severity: .error, message: "The main executable \(executableName) is empty."))
            }
        } else {
            issues.append(.init(severity: .error, message: "Info.plist has no CFBundleExecutable."))
        }

        if USKFile.isDirectory(appURL.appendingPathComponent("Frameworks")) {
            issues.append(.init(severity: .warning, message: "Embedded frameworks are signed by Zsign in the same pass and share this provisioning profile."))
        }
        if options.bundleIdentifier != nil {
            issues.append(.init(severity: .warning, message: "Zsign rewrites the bundle identifier in place. Check that every provisioning profile matches the new identifier."))
        }

        let supportedPlatforms = (info["CFBundleSupportedPlatforms"] as? [String]) ?? []
        if credential.mode == .pkcs12, supportedPlatforms.contains(where: { $0.hasSuffix("Simulator") }) {
            issues.append(.init(severity: .warning, message: "This bundle targets a simulator. Simulator installs use ad-hoc signing; certificate signing is for device bundles."))
        }

        if credential.mode == .pkcs12 {
            guard let p12 = credential.certificateURL, fm.fileExists(atPath: p12.path), USKFile.fileSize(p12) > 0 else {
                issues.append(.init(severity: .error, message: "The PKCS#12 certificate file is missing or empty."))
                return report(appURL, bundleIdentifier: bundleIdentifier, executableName: executableName, issues: issues)
            }
            guard let profile = credential.provisioningProfileURL, fm.fileExists(atPath: profile.path), USKFile.fileSize(profile) > 0 else {
                issues.append(.init(severity: .error, message: "The provisioning profile file is missing or empty."))
                return report(appURL, bundleIdentifier: bundleIdentifier, executableName: executableName, issues: issues)
            }
            if credential.password == nil {
                issues.append(.init(severity: .error, message: "The PKCS#12 password is missing."))
            }
            if let entitlements = credential.entitlementsURL, !fm.fileExists(atPath: entitlements.path) {
                issues.append(.init(severity: .error, message: "The entitlements file does not exist: \(entitlements.lastPathComponent)."))
            }
            if let data = try? Data(contentsOf: profile) {
                if !USKProvisioningSignatureVerifier.verify(profileData: data).signatureValid {
                    issues.append(.init(severity: .warning, message: "The provisioning profile has no valid Apple CMS signature. Zsign can still embed it; installation will likely fail."))
                }
                do {
                    let parsed = try USKProvisioningParser.parse(data: data)
                    let effectiveBundleID = options.bundleIdentifier ?? bundleIdentifier
                    if parsed.isExpired {
                        issues.append(.init(severity: .error, message: "The provisioning profile has expired."))
                    }
                    if let effectiveBundleID, !parsed.matchesBundleIdentifier(effectiveBundleID) {
                        issues.append(.init(severity: .error, message: "The provisioning profile application identifier (\(parsed.bundleIdentifierPattern ?? "unknown")) does not match the bundle identifier \(effectiveBundleID)."))
                    }
                    if let expected = expectedProfilePlatforms(info: info), !parsed.platforms.isEmpty, expected.isDisjoint(with: Set(parsed.platforms)) {
                        issues.append(.init(severity: .error, message: "The provisioning profile platform (\(parsed.platforms.joined(separator: ", "))) does not match the app platform (\(expected.sorted().joined(separator: ", ")))."))
                    }
                    if let entURL = credential.entitlementsURL, fm.fileExists(atPath: entURL.path),
                       let entData = try? Data(contentsOf: entURL),
                       let entObject = try? PropertyListSerialization.propertyList(from: entData, options: [], format: nil),
                       let entDict = entObject as? [String: Any] {
                        let profileKeys: Set<String> = ["application-identifier", "com.apple.developer.team-identifier"]
                        for key in entDict.keys.sorted() where !profileKeys.contains(key) && parsed.entitlements[key] == nil {
                            issues.append(.init(severity: .error, message: "The provisioning profile does not allow the requested entitlement '\(key)'."))
                        }
                    }
                } catch {
                    issues.append(.init(severity: .error, message: "The provisioning profile could not be read: \(error.localizedDescription)"))
                }
            } else {
                issues.append(.init(severity: .error, message: "The provisioning profile could not be read."))
            }
        }
        return report(appURL, bundleIdentifier: bundleIdentifier, executableName: executableName, issues: issues)
    }

    /// Maps `CFBundleSupportedPlatforms` / `DTPlatformName` to provisioning
    /// profile `Platform` values. Simulator platforms map to nothing because
    /// simulator builds are installed with ad-hoc signatures.
    private static func expectedProfilePlatforms(info: [String: Any]) -> Set<String>? {
        var raw = (info["CFBundleSupportedPlatforms"] as? [String]) ?? []
        if let dtPlatform = info["DTPlatformName"] as? String { raw.append(dtPlatform) }
        var expected = Set<String>()
        for name in raw {
            switch name {
            case "iPhoneOS": expected.insert("iOS")
            case "WatchOS": expected.insert("watchOS")
            case "AppleTVOS": expected.insert("tvOS")
            case "XROS", "RealityOS", "VisionOS": expected.formUnion(["xrOS", "visionOS"])
            default: break
            }
        }
        return expected.isEmpty ? nil : expected
    }

    private static func report(
        _ appURL: URL,
        bundleIdentifier: String?,
        executableName: String?,
        issues: [USKZsignPreflightIssue]
    ) -> USKZsignPreflightReport {
        USKZsignPreflightReport(
            applicationURL: appURL,
            bundleIdentifier: bundleIdentifier,
            executableName: executableName,
            issues: issues
        )
    }
}

/// Reads the raw Info.plist of a bundle as Foundation property-list values.
public enum USKZsignInfoPlist {
    public static func load(appURL: URL) throws -> [String: Any] {
        let url = appURL.appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: url)
        guard let dictionary = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw USKError(.invalidApplicationStructure, "Info.plist is not a dictionary.", failedOperation: "Read Info.plist")
        }
        return dictionary
    }
}

public enum USKZsignByteCounter {
    public static func byteCount(at url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        }
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let fileURL as URL in enumerator {
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                if values?.isRegularFile == true {
                    total += Int64(values?.fileSize ?? 0)
                }
            }
        }
        return total
    }
}

public enum USKZsignShell {
    /// Quotes a path for a shell command shown to the user.
    public static func quote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
