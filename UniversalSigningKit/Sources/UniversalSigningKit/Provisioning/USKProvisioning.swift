import Foundation

// MARK: - Provisioning profile model

public struct USKProvisioningProfile: Sendable, Equatable {
    public let uuid: String
    public let name: String?
    public let appIDName: String?
    public let teamIdentifiers: [String]
    public let teamName: String?
    public let applicationIdentifierPrefix: [String]
    public let creationDate: Date
    public let expirationDate: Date
    public let platforms: [String]
    public let provisionedDevices: [String]?
    public let provisionsAllDevices: Bool
    public let developerCertificates: [Data]
    public let entitlements: USKEntitlementDictionary
    public let isXcodeManaged: Bool
    public let timeToLive: Int?
    public let rawData: Data
    /// CMS signature verification result attached by the parser. `nil` only
    /// for profiles constructed in memory without raw profile data.
    public let signatureVerification: USKProvisioningSignatureVerification?

    public init(
        uuid: String,
        name: String?,
        appIDName: String?,
        teamIdentifiers: [String],
        teamName: String?,
        applicationIdentifierPrefix: [String],
        creationDate: Date,
        expirationDate: Date,
        platforms: [String],
        provisionedDevices: [String]?,
        provisionsAllDevices: Bool,
        developerCertificates: [Data],
        entitlements: USKEntitlementDictionary,
        isXcodeManaged: Bool,
        timeToLive: Int?,
        rawData: Data,
        signatureVerification: USKProvisioningSignatureVerification? = nil
    ) {
        self.uuid = uuid
        self.name = name
        self.appIDName = appIDName
        self.teamIdentifiers = teamIdentifiers
        self.teamName = teamName
        self.applicationIdentifierPrefix = applicationIdentifierPrefix
        self.creationDate = creationDate
        self.expirationDate = expirationDate
        self.platforms = platforms
        self.provisionedDevices = provisionedDevices
        self.provisionsAllDevices = provisionsAllDevices
        self.developerCertificates = developerCertificates
        self.entitlements = entitlements
        self.isXcodeManaged = isXcodeManaged
        self.timeToLive = timeToLive
        self.rawData = rawData
        self.signatureVerification = signatureVerification
    }

    public var applicationIdentifier: String? {
        entitlements["application-identifier"]?.stringValue
    }

    public var isExpired: Bool { isExpired(at: Date()) }

    public func isExpired(at date: Date) -> Bool {
        expirationDate <= date
    }

    /// The application identifier without the team/prefix part.
    public var bundleIdentifierPattern: String? {
        guard let appID = applicationIdentifier else { return nil }
        let prefixes = teamIdentifiers + applicationIdentifierPrefix
        for prefix in prefixes where !prefix.isEmpty {
            if appID.hasPrefix(prefix + ".") {
                return String(appID.dropFirst(prefix.count + 1))
            }
        }
        return appID
    }

    public var isWildcard: Bool {
        guard let pattern = bundleIdentifierPattern else { return false }
        return pattern.hasSuffix(".*") || pattern == "*"
    }

    /// Distribution profiles are those without a device list and without
    /// `get-task-allow` (App Store / enterprise distribution).
    public var isDistributionLike: Bool {
        entitlements["get-task-allow"]?.boolValue != true
    }

    public var supportsDeviceInstallation: Bool {
        provisionsAllDevices || provisionedDevices != nil
    }

    public func matchesBundleIdentifier(_ bundleIdentifier: String) -> Bool {
        guard let pattern = bundleIdentifierPattern else { return false }
        if pattern == "*" { return true }
        if pattern.hasSuffix(".*") {
            let prefix = String(pattern.dropLast(1)) // includes trailing dot
            return bundleIdentifier.hasPrefix(prefix)
        }
        return pattern == bundleIdentifier
    }

    public func containsDevice(_ deviceID: String) -> Bool {
        if provisionsAllDevices { return true }
        let wanted = USKProvisioningProfile.normalizedDeviceID(deviceID)
        guard !wanted.isEmpty, let devices = provisionedDevices else { return false }
        let wantedCompact = USKProvisioningProfile.compactDeviceID(wanted)
        for device in devices {
            let candidate = USKProvisioningProfile.normalizedDeviceID(device)
            if candidate == wanted { return true }
            if USKProvisioningProfile.compactDeviceID(candidate) == wantedCompact { return true }
        }
        return false
    }

    /// UDIDs are compared without surrounding whitespace, internal whitespace
    /// or case differences. Dashed and dashless forms match via `containsDevice`.
    static func normalizedDeviceID(_ deviceID: String) -> String {
        deviceID
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .uppercased()
    }

    static func compactDeviceID(_ deviceID: String) -> String {
        deviceID.replacingOccurrences(of: "-", with: "")
    }

    public func includesCertificate(_ certificateDER: Data) -> Bool {
        developerCertificates.contains { $0 == certificateDER }
    }

    public func supportsPlatform(_ platform: USKPlatform) -> Bool {
        if platforms.isEmpty { return true }
        if platform == .watchOS {
            return platforms.contains(where: { $0.caseInsensitiveCompare("iOS") == .orderedSame || $0.caseInsensitiveCompare("watchOS") == .orderedSame })
        }
        if platform == .iOS {
            return platforms.contains(where: { $0.caseInsensitiveCompare("iOS") == .orderedSame })
        }
        if platform == .tvOS {
            return platforms.contains(where: { $0.caseInsensitiveCompare("tvOS") == .orderedSame })
        }
        if platform == .visionOS {
            return platforms.contains(where: {
                $0.caseInsensitiveCompare("visionOS") == .orderedSame || $0.caseInsensitiveCompare("xrOS") == .orderedSame
            })
        }
        return true
    }
}

// MARK: - Parser

public enum USKProvisioningParser {
    public static let maximumProfileSize = 2 * 1024 * 1024

    public static func parse(data: Data) throws -> USKProvisioningProfile {
        guard !data.isEmpty else {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile is empty.", failedOperation: "Parse provisioning profile")
        }
        guard data.count <= maximumProfileSize else {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile is too large.", failedOperation: "Parse provisioning profile")
        }
        guard let plistData = USKCMSContentExtractor.extractPropertyList(from: data) else {
            throw USKError(
                .invalidProvisioningProfile,
                "This file is not a provisioning profile.",
                failedOperation: "Parse provisioning profile",
                recoverySuggestion: "Choose a .mobileprovision file from the Apple Developer portal or Xcode."
            )
        }
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)
        } catch {
            throw USKError(
                .invalidProvisioningProfile,
                "The provisioning profile contains an unreadable property list.",
                diagnosticDetail: error.localizedDescription,
                failedOperation: "Parse provisioning profile"
            )
        }
        guard let dict = object as? [String: Any] else {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile property list is malformed.", failedOperation: "Parse provisioning profile")
        }
        guard let uuid = dict["UUID"] as? String, !uuid.isEmpty else {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile has no UUID.", failedOperation: "Parse provisioning profile")
        }
        let teamIdentifiers = (dict["TeamIdentifier"] as? [String]) ?? []
        let creationDate = (dict["CreationDate"] as? Date) ?? Date(timeIntervalSince1970: 0)
        guard let expirationDate = dict["ExpirationDate"] as? Date else {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile has no expiration date.", failedOperation: "Parse provisioning profile")
        }
        let certificates = (dict["DeveloperCertificates"] as? [Data]) ?? []
        let rawEntitlements = (dict["Entitlements"] as? [String: Any]) ?? [:]
        return USKProvisioningProfile(
            uuid: uuid,
            name: dict["Name"] as? String,
            appIDName: dict["AppIDName"] as? String,
            teamIdentifiers: teamIdentifiers,
            teamName: dict["TeamName"] as? String,
            applicationIdentifierPrefix: (dict["ApplicationIdentifierPrefix"] as? [String]) ?? teamIdentifiers,
            creationDate: creationDate,
            expirationDate: expirationDate,
            platforms: (dict["Platform"] as? [String]) ?? [],
            provisionedDevices: dict["ProvisionedDevices"] as? [String],
            provisionsAllDevices: (dict["ProvisionsAllDevices"] as? Bool) ?? false,
            developerCertificates: certificates,
            entitlements: rawEntitlements.mapValues { USKEntitlementValue(any: $0) },
            isXcodeManaged: (dict["IsXcodeManaged"] as? Bool) ?? false,
            timeToLive: dict["TimeToLive"] as? Int,
            rawData: data,
            signatureVerification: USKProvisioningSignatureVerifier.verify(profileData: data)
        )
    }

    public static func parse(url: URL) throws -> USKProvisioningProfile {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        if let size = values?.fileSize, Int64(size) > Int64(maximumProfileSize) {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile is too large.", failedOperation: "Parse provisioning profile")
        }
        return try parse(data: try Data(contentsOf: url))
    }
}

// MARK: - Validator

public enum USKProvisioningValidator {
    public static func validate(_ profile: USKProvisioningProfile, at date: Date = Date()) throws {
        guard !profile.uuid.isEmpty else {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile has no UUID.")
        }
        guard !profile.isExpired(at: date) else {
            throw USKError(
                .expiredProvisioningProfile,
                "The provisioning profile \"\(profile.name ?? profile.uuid)\" has expired.",
                diagnosticDetail: "Expired \(profile.expirationDate)",
                affectedBundle: profile.applicationIdentifier,
                failedOperation: "Validate provisioning profile",
                recoverySuggestion: "Create a fresh profile and import it again."
            )
        }
        guard profile.applicationIdentifier != nil else {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile has no application-identifier entitlement.")
        }
        guard !profile.teamIdentifiers.isEmpty else {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile has no team identifier.")
        }
        // CMS signature verification runs for every parsed profile. Tampered or
        // unsigned profiles are rejected. A valid signature whose signer chain
        // cannot be anchored offline (validUntrusted) is allowed, but the
        // profile keeps the verification result so callers can show it.
        if let verification = profile.signatureVerification {
            switch verification.status {
            case .invalidSignature, .invalidStructure:
                throw USKError(
                    .invalidProvisioningProfile,
                    "The provisioning profile signature is invalid.",
                    diagnosticDetail: verification.reason,
                    affectedBundle: profile.applicationIdentifier,
                    failedOperation: "Validate provisioning profile",
                    recoverySuggestion: "Download the provisioning profile again from the Apple Developer portal and do not edit it."
                )
            case .unsigned:
                throw USKError(
                    .invalidProvisioningProfile,
                    "The provisioning profile is not signed.",
                    diagnosticDetail: verification.reason,
                    affectedBundle: profile.applicationIdentifier,
                    failedOperation: "Validate provisioning profile",
                    recoverySuggestion: "Use a .mobileprovision file from the Apple Developer portal or Xcode."
                )
            case .validTrusted, .validUntrusted:
                break
            }
        }
    }
}

// MARK: - Device authorization

public enum USKDeviceAuthorizationValidator {
    /// Device UDIDs (or device identifiers) that must be authorized by the
    /// profile. A non-empty list on a non-all-devices profile that is missing
    /// any required identifier fails hard with a clear message.
    public static func validate(profile: USKProvisioningProfile, requiredDeviceIDs: [String], bundleIdentifier: String? = nil) throws {
        let required = requiredDeviceIDs.filter { !$0.isEmpty }
        guard !required.isEmpty else { return }
        if profile.provisionsAllDevices { return }
        guard profile.provisionedDevices != nil else {
            throw USKError(
                .missingDeviceAuthorization,
                "This provisioning profile is not an ad hoc or development profile and does not list devices.",
                diagnosticDetail: "Profile \(profile.name ?? profile.uuid) has no ProvisionedDevices.",
                affectedBundle: bundleIdentifier ?? profile.applicationIdentifier,
                failedOperation: "Validate device authorization",
                recoverySuggestion: "Use a development or ad hoc profile that includes your devices."
            )
        }
        for deviceID in required where !profile.containsDevice(deviceID) {
            throw USKError(
                .missingDeviceAuthorization,
                "The provisioning profile does not authorize the required device.",
                diagnosticDetail: "Device \(deviceID) is not in ProvisionedDevices of profile \(profile.name ?? profile.uuid). Watch devices must be registered in the Apple Developer portal and included in the profile.",
                affectedBundle: bundleIdentifier ?? profile.applicationIdentifier,
                failedOperation: "Validate device authorization",
                recoverySuggestion: "Register the device UDID in your developer account and regenerate the provisioning profile.",
                isRetryable: false
            )
        }
    }
}

