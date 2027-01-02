import Foundation

// MARK: - Per-platform device registration

/// The platform a device identifier belongs to, for provisioning checks.
public enum USKDeviceRegistrationKind: String, Codable, Sendable, CaseIterable {
    case iOS
    case watchOS
    case tvOS
    case visionOS

    public var platform: USKPlatform {
        switch self {
        case .iOS: return .iOS
        case .watchOS: return .watchOS
        case .tvOS: return .tvOS
        case .visionOS: return .visionOS
        }
    }

    public var displayName: String {
        switch self {
        case .iOS: return "iPhone / iPad"
        case .watchOS: return "Apple Watch"
        case .tvOS: return "Apple TV"
        case .visionOS: return "Apple Vision Pro"
        }
    }

    /// Maps an app platform to the device kind whose UDID must be in the
    /// profile. Returns nil for macOS and unknown platforms.
    public init?(platform: USKPlatform) {
        switch platform {
        case .iOS, .iOSSimulator: self = .iOS
        case .watchOS, .watchOSSimulator: self = .watchOS
        case .tvOS, .tvOSSimulator: self = .tvOS
        case .visionOS, .visionOSSimulator: self = .visionOS
        default: return nil
        }
    }
}

/// A device identifier in the form that Apple's provisioning profile
/// `ProvisionedDevices` list uses. All four platforms use the same UDID
/// formats (legacy 40 hex characters, or the modern `8-16` hex form), but the
/// kind keeps the platform explicit so a profile can be checked for the right
/// device type.
public struct USKDeviceRegistration: Hashable, Codable, Sendable, CustomStringConvertible {
    public let kind: USKDeviceRegistrationKind
    /// The identifier as supplied by the caller, trimmed.
    public let rawIdentifier: String
    /// Normalised identifier: trimmed, upper-cased, internal whitespace removed.
    public let identifier: String

    public var description: String { identifier }

    /// Normalised identifier with separators removed, used for comparisons.
    public var compactIdentifier: String {
        identifier.replacingOccurrences(of: "-", with: "")
    }

    /// Fails when the identifier is not a valid device UDID for the platform.
    public init?(kind: USKDeviceRegistrationKind, identifier: String) {
        guard case .valid(let normalized) = USKDeviceRegistration.validate(identifier, for: kind) else {
            return nil
        }
        self.kind = kind
        self.rawIdentifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        self.identifier = normalized
    }

    /// Throwing variant for call sites that prefer errors.
    public init(kind: USKDeviceRegistrationKind, rawIdentifier: String) throws {
        guard let value = USKDeviceRegistration(kind: kind, identifier: rawIdentifier) else {
            throw USKError(
                .missingDeviceAuthorization,
                "The device identifier is not a valid \(kind.displayName) UDID.",
                diagnosticDetail: "Supplied value: \(rawIdentifier)",
                failedOperation: "Validate device identifier",
                recoverySuggestion: "Copy the device UDID from Finder, Xcode or Apple Configurator without extra text."
            )
        }
        self = value
    }

    public enum Validation: Equatable, Sendable {
        case valid(String)
        case invalid(reason: String)
    }

    /// Trims, upper-cases and validates a device identifier. Never throws.
    public static func validate(_ identifier: String, for kind: USKDeviceRegistrationKind) -> Validation {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(reason: "The device identifier is empty.")
        }
        guard trimmed.count <= 64 else {
            return .invalid(reason: "The device identifier is too long.")
        }
        // Remove all whitespace, then upper-case.
        let normalized = trimmed
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
            .uppercased()
        let allowed = CharacterSet(charactersIn: "0123456789ABCDEF-")
        guard normalized.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return .invalid(reason: "The device identifier contains characters that are not hexadecimal digits or a dash.")
        }
        if let reason = _formatProblem(normalized) {
            return .invalid(reason: reason)
        }
        _ = kind // Formats are shared today; the kind stays explicit for future platform rules.
        return .valid(normalized)
    }

    private static func _formatProblem(_ identifier: String) -> String? {
        let parts = identifier.components(separatedBy: "-")
        if parts.count == 1 {
            // Legacy UDID: exactly 40 hexadecimal characters.
            if identifier.count == 40 {
                return nil
            }
            return "A legacy UDID has 40 hexadecimal characters; a modern UDID has 8 hexadecimal characters, a dash and 16 hexadecimal characters."
        }
        if parts.count == 2 {
            // Modern UDID: 8 hex, dash, 16 hex.
            if parts[0].count == 8 && parts[1].count == 16 {
                return nil
            }
            return "A modern UDID has 8 hexadecimal characters, a dash and 16 hexadecimal characters."
        }
        return "A device identifier can contain at most one dash."
    }

    // MARK: Profile coverage

    /// True when the profile lists this device (or provides for all devices)
    /// and supports the device's platform.
    public func isCovered(by profile: USKProvisioningProfile) -> Bool {
        let platform: USKPlatform
        switch kind {
        case .iOS: platform = .iOS
        case .watchOS: platform = .watchOS
        case .tvOS: platform = .tvOS
        case .visionOS: platform = .visionOS
        }
        guard profile.supportsPlatform(platform) else { return false }
        if profile.provisionsAllDevices { return true }
        guard let devices = profile.provisionedDevices else { return false }
        let wantedCompact = compactIdentifier
        for device in devices {
            let upper = device.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if upper == identifier { return true }
            if upper.replacingOccurrences(of: "-", with: "") == wantedCompact { return true }
        }
        return false
    }

    /// All device identifiers listed in a profile, classified by `kind`.
    /// Identifiers that are not valid UDIDs are skipped rather than guessed.
    public static func registrations(in profile: USKProvisioningProfile, kind: USKDeviceRegistrationKind) -> [USKDeviceRegistration] {
        (profile.provisionedDevices ?? []).compactMap { USKDeviceRegistration(kind: kind, identifier: $0) }
    }
}

// MARK: - Additive profile and validator helpers

public extension USKProvisioningProfile {
    /// Platform-aware device check. Accepts identifiers with different case or
    /// whitespace and matches both dashed and dashless UDID forms.
    func coversDevice(_ registration: USKDeviceRegistration) -> Bool {
        registration.isCovered(by: self)
    }

    /// Convenience for a raw identifier and platform kind.
    func coversDevice(identifier: String, kind: USKDeviceRegistrationKind) -> Bool {
        guard let registration = USKDeviceRegistration(kind: kind, identifier: identifier) else { return false }
        return registration.isCovered(by: self)
    }
}

public extension USKDeviceAuthorizationValidator {
    /// Validates that a typed device registration is authorized by the profile.
    static func validate(
        profile: USKProvisioningProfile,
        registration: USKDeviceRegistration,
        bundleIdentifier: String? = nil
    ) throws {
        if registration.isCovered(by: profile) { return }
        if !profile.supportsPlatform(registration.kind.platform) {
            // The profile is for another platform, whatever its device list says.
            throw USKError(
                .missingDeviceAuthorization,
                "The provisioning profile does not support the \(registration.kind.displayName) platform.",
                diagnosticDetail: "Profile \(profile.name ?? profile.uuid) platforms: \(profile.platforms.joined(separator: ", ")).",
                affectedBundle: bundleIdentifier ?? profile.applicationIdentifier,
                failedOperation: "Validate device authorization",
                recoverySuggestion: "Use a provisioning profile created for \(registration.kind.displayName)."
            )
        }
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
        throw USKError(
            .missingDeviceAuthorization,
            "The provisioning profile does not authorize the required \(registration.kind.displayName) device.",
            diagnosticDetail: "Device \(registration.identifier) is not in ProvisionedDevices of profile \(profile.name ?? profile.uuid).",
            affectedBundle: bundleIdentifier ?? profile.applicationIdentifier,
            failedOperation: "Validate device authorization",
            recoverySuggestion: "Register the device UDID in your developer account and regenerate the provisioning profile.",
            isRetryable: false
        )
    }
}
