import Foundation
import USKNativeCore

// MARK: - Errors (Phase 13)

public enum USKErrorCategory: String, Codable, Sendable, CaseIterable {
    case invalidCertificate
    case incorrectCertificatePassword
    case expiredCertificate
    case invalidProvisioningProfile
    case expiredProvisioningProfile
    case missingDeviceAuthorization
    case bundleIdentifierMismatch
    case unsupportedArchitecture
    case incorrectExecutablePlatform
    case unsupportedOperatingSystem
    case entitlementMismatch
    case invalidApplicationStructure
    case companionRelationshipMismatch
    case insufficientStorage
    case signingFailure
    case signatureValidationFailure
    case installationProviderUnavailable
    case installationRejected
    case deviceUnavailable
    case installationStatusUnverified
    case unsupportedFeature
    case invalidArchive
    case cancelled
    case internalFailure
}

public struct USKError: Error, LocalizedError, Sendable, Codable, Equatable {
    public let category: USKErrorCategory
    public let message: String
    public let diagnosticDetail: String?
    public let affectedBundle: String?
    public let failedOperation: String?
    public let recoverySuggestion: String?
    public let isRetryable: Bool

    public init(
        _ category: USKErrorCategory,
        _ message: String,
        diagnosticDetail: String? = nil,
        affectedBundle: String? = nil,
        failedOperation: String? = nil,
        recoverySuggestion: String? = nil,
        isRetryable: Bool = false
    ) {
        self.category = category
        self.message = message
        self.diagnosticDetail = diagnosticDetail
        self.affectedBundle = affectedBundle
        self.failedOperation = failedOperation
        self.recoverySuggestion = recoverySuggestion
        self.isRetryable = isRetryable
    }

    public var errorDescription: String? { message }

    public var localizedRecoverySuggestion: String? { recoverySuggestion }

    public var sanitizedReport: String {
        var lines: [String] = []
        lines.append("Category: \(category.rawValue)")
        lines.append("Message: \(message)")
        if let failedOperation { lines.append("Operation: \(failedOperation)") }
        if let affectedBundle { lines.append("Bundle: \(affectedBundle)") }
        if let diagnosticDetail { lines.append("Detail: \(diagnosticDetail)") }
        if let recoverySuggestion { lines.append("Suggestion: \(recoverySuggestion)") }
        lines.append("Retryable: \(isRetryable)")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Version

public struct USKVersion: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Decodes a packed Mach-O version (xxxx.yy.zz).
    public init(packed: UInt32) {
        self.major = Int((packed >> 16) & 0xFFFF)
        self.minor = Int((packed >> 8) & 0xFF)
        self.patch = Int(packed & 0xFF)
    }

    public init?(string: String) {
        let parts = string.split(separator: ".").map { Int($0) ?? 0 }
        guard let first = parts.first else { return nil }
        self.major = first
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public var packed: UInt32 {
        (UInt32(major) << 16) | (UInt32(minor) << 8) | UInt32(patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: USKVersion, rhs: USKVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

// MARK: - Architecture and platform

public enum USKArchitecture: Hashable, Codable, Sendable, CustomStringConvertible {
    case arm64
    case arm64e
    case arm64_32
    case armv7k
    case armv7
    case armv7s
    case x86_64
    case i386
    case unknown(cpuType: UInt32, cpuSubtype: UInt32)

    public init(cpuType: UInt32, cpuSubtype: UInt32) {
        let subtype = cpuSubtype & 0x00FFFFFF
        switch cpuType {
        case 0x0100000C: // CPU_TYPE_ARM64
            self = subtype == 2 ? .arm64e : .arm64
        case 0x0200000C: // CPU_TYPE_ARM64_32
            self = .arm64_32
        case 12: // CPU_TYPE_ARM
            switch subtype {
            case 11: self = .armv7s
            case 12: self = .armv7k
            default: self = .armv7
            }
        case 0x01000007:
            self = .x86_64
        case 7:
            self = .i386
        default:
            self = .unknown(cpuType: cpuType, cpuSubtype: cpuSubtype)
        }
    }

    public var name: String {
        switch self {
        case .arm64: return "arm64"
        case .arm64e: return "arm64e"
        case .arm64_32: return "arm64_32"
        case .armv7k: return "armv7k"
        case .armv7: return "armv7"
        case .armv7s: return "armv7s"
        case .x86_64: return "x86_64"
        case .i386: return "i386"
        case .unknown(let cpuType, let cpuSubtype):
            return String(format: "unknown(0x%x:0x%x)", cpuType, cpuSubtype)
        }
    }

    public var description: String { name }

    /// Architectures valid for a physical Apple Watch.
    public var isWatchDeviceArchitecture: Bool {
        switch self {
        case .arm64, .arm64e, .arm64_32, .armv7k, .armv7, .armv7s: return true
        default: return false
        }
    }

    public var isSimulatorArchitecture: Bool {
        self == .x86_64 || self == .i386
    }
}

public enum USKPlatform: Hashable, Codable, Sendable, CustomStringConvertible {
    case macOS
    case iOS
    case tvOS
    case watchOS
    case visionOS
    case maccatalyst
    case iOSSimulator
    case tvOSSimulator
    case watchOSSimulator
    case visionOSSimulator
    case other(Int)

    public init(machOPlatform: Int) {
        switch machOPlatform {
        case 1: self = .macOS
        case 2: self = .iOS
        case 3: self = .tvOS
        case 4: self = .watchOS
        case 5: self = .maccatalyst
        case 6: self = .iOSSimulator
        case 7: self = .iOSSimulator
        case 8: self = .tvOSSimulator
        case 9: self = .watchOSSimulator
        case 11: self = .visionOS
        case 12: self = .visionOSSimulator
        default: self = .other(machOPlatform)
        }
    }

    public var name: String {
        switch self {
        case .macOS: return "macOS"
        case .iOS: return "iOS"
        case .tvOS: return "tvOS"
        case .watchOS: return "watchOS"
        case .visionOS: return "visionOS"
        case .maccatalyst: return "Mac Catalyst"
        case .iOSSimulator: return "iOS Simulator"
        case .tvOSSimulator: return "tvOS Simulator"
        case .watchOSSimulator: return "watchOS Simulator"
        case .visionOSSimulator: return "visionOS Simulator"
        case .other(let raw): return "Unknown(\(raw))"
        }
    }

    public var description: String { name }

    public var isSimulator: Bool {
        switch self {
        case .iOSSimulator, .tvOSSimulator, .watchOSSimulator, .visionOSSimulator: return true
        default: return false
        }
    }

    public var isWatch: Bool { self == .watchOS }

    public var isIOSDevice: Bool { self == .iOS }
}

// MARK: - Package and bundle classification

public enum USKPackageKind: String, Codable, Sendable, CaseIterable {
    case iosApplication
    case iosWithWatchApplication
    case standaloneWatchApplication
    case legacyWatchKitApplication
    case tvosApplication
    case visionOSApplication
    case simulatorApplication
    case watchOnlyContainer
    case unsupported
    case invalid

    public var displayName: String {
        switch self {
        case .iosApplication: return "iOS / iPadOS Application"
        case .iosWithWatchApplication: return "iOS Application with Watch App"
        case .standaloneWatchApplication: return "Standalone watchOS Application"
        case .legacyWatchKitApplication: return "Legacy WatchKit Application"
        case .tvosApplication: return "tvOS Application"
        case .visionOSApplication: return "visionOS Application"
        case .simulatorApplication: return "Simulator Application"
        case .watchOnlyContainer: return "Watch-only Container"
        case .unsupported: return "Unsupported Application"
        case .invalid: return "Invalid Archive"
        }
    }

    /// True for packages that can be re-signed on their own platform.
    public var isSignable: Bool {
        switch self {
        case .iosApplication, .iosWithWatchApplication, .standaloneWatchApplication,
             .legacyWatchKitApplication, .tvosApplication, .visionOSApplication:
            return true
        default:
            return false
        }
    }

    /// Signing platform of the top-level application.
    public var platform: USKPlatform? {
        switch self {
        case .iosApplication, .iosWithWatchApplication: return .iOS
        case .standaloneWatchApplication, .legacyWatchKitApplication, .watchOnlyContainer: return .watchOS
        case .tvosApplication: return .tvOS
        case .visionOSApplication: return .visionOS
        case .simulatorApplication: return .iOSSimulator
        default: return nil
        }
    }
}

public enum USKBundleKind: String, Codable, Sendable, CaseIterable {
    case iosApplication
    case tvosApplication
    case visionOSApplication
    case watchApplication
    case watchKitApplication
    case watchExtension
    case applicationExtension
    case widgetExtension
    case appIntentExtension
    case framework
    case dynamicLibrary
    case resourceBundle
    case executable

    public var isExecutable: Bool {
        switch self {
        case .resourceBundle: return false
        default: return true
        }
    }

    public var isNestedCode: Bool {
        switch self {
        case .framework, .dynamicLibrary, .applicationExtension, .widgetExtension,
             .appIntentExtension, .watchExtension, .watchApplication, .watchKitApplication:
            return true
        default: return false
        }
    }
}

// MARK: - Shared helpers

public enum USKFile {
    public static func read(_ url: URL) throws -> Data {
        try Data(contentsOf: url, options: [.mappedIfSafe])
    }

    public static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    public static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }
}
