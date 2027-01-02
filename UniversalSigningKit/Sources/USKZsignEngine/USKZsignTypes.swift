import Foundation
import UniversalSigningKit

/// Credential material for a Zsign signing job.
///
/// Zsign takes PKCS#12 files directly. On iOS, `SecIdentity` objects cannot be
/// exported back to PKCS#12 (`SecItemExport` is unavailable), so callers that
/// sign with a certificate pass the user's original `.p12` file and password.
/// Ad-hoc signing needs no credential.
public struct USKZsignCredential: Sendable, Equatable {
    public enum Mode: String, Codable, Sendable {
        case adhoc
        case pkcs12
    }

    public let mode: Mode
    public let certificateURL: URL?
    public let password: String?
    public let provisioningProfileURL: URL?
    public let entitlementsURL: URL?

    public init(
        mode: Mode,
        certificateURL: URL? = nil,
        password: String? = nil,
        provisioningProfileURL: URL? = nil,
        entitlementsURL: URL? = nil
    ) {
        self.mode = mode
        self.certificateURL = certificateURL
        self.password = password
        self.provisioningProfileURL = provisioningProfileURL
        self.entitlementsURL = entitlementsURL
    }

    public static let adhoc = USKZsignCredential(mode: .adhoc)

    public static func pkcs12(
        certificateURL: URL,
        password: String,
        provisioningProfileURL: URL,
        entitlementsURL: URL? = nil
    ) -> USKZsignCredential {
        USKZsignCredential(
            mode: .pkcs12,
            certificateURL: certificateURL,
            password: password,
            provisioningProfileURL: provisioningProfileURL,
            entitlementsURL: entitlementsURL
        )
    }
}

/// Optional metadata rewrites that Zsign applies while signing.
public struct USKZsignOptions: Sendable, Equatable {
    public var bundleIdentifier: String?
    public var displayName: String?
    public var version: String?
    public var removeProvision: Bool

    public init(
        bundleIdentifier: String? = nil,
        displayName: String? = nil,
        version: String? = nil,
        removeProvision: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.removeProvision = removeProvision
    }
}

/// Result of one Zsign signing pass. Zsign signs the bundle in place.
public struct USKZsignResult: Codable, Sendable, Equatable {
    public let applicationURL: URL
    public let bundleIdentifier: String?
    public let isAdHoc: Bool
    public let durationMilliseconds: Int
    public let notes: [String]

    public init(
        applicationURL: URL,
        bundleIdentifier: String?,
        isAdHoc: Bool,
        durationMilliseconds: Int,
        notes: [String]
    ) {
        self.applicationURL = applicationURL
        self.bundleIdentifier = bundleIdentifier
        self.isAdHoc = isAdHoc
        self.durationMilliseconds = durationMilliseconds
        self.notes = notes
    }
}

public struct USKZsignCapabilities: Codable, Sendable, Equatable {
    public let platform: String
    public let supportsAdHocSigning: Bool
    public let supportsCertificateSigning: Bool
    public let supportsEntitlementOverride: Bool
    public let supportsMultipleProvisioningProfiles: Bool
    public let providesInstallation: Bool
    public let notes: [String]

    public static let current = USKZsignCapabilities(
        platform: "Universal (Zsign)",
        supportsAdHocSigning: true,
        supportsCertificateSigning: true,
        supportsEntitlementOverride: true,
        supportsMultipleProvisioningProfiles: false,
        providesInstallation: false,
        notes: [
            "Zsign signs iOS, watchOS, tvOS and visionOS bundles locally with the user's own certificate and provisioning profile.",
            "The bundled Zsign Swift wrapper accepts one provisioning profile per invocation. Apps with several bundles that need different profiles must be planned explicitly; the shared UniversalSigningKit signer handles per-bundle profile assignment.",
            "Before certificate signing, preflight checks that the provisioning profile is readable and unexpired, matches the bundle identifier and app platform, and allows the requested entitlements. Zsign itself checks the PKCS#12 password and certificate when it signs.",
            "Zsign never installs apps and never authorizes a device. Installation needs a profile that lists the device.",
            "Ad-hoc signatures are for simulator builds and local testing only.",
            "Validate a signed bundle with Apple codesign on macOS before installing it on a physical device."
        ]
    )
}

public enum USKZsignError: Error, LocalizedError, Sendable, Equatable {
    case invalidApplication(String)
    case invalidCredential(String)
    case preflightFailed([String])
    case signingFailed(String, String)

    public var errorDescription: String? {
        switch self {
        case .invalidApplication(let path):
            return "No application bundle exists at \(path)."
        case .invalidCredential(let reason):
            return "The Zsign credential is incomplete: \(reason)"
        case .preflightFailed(let issues):
            return "Zsign preflight failed: \(issues.joined(separator: " "))"
        case .signingFailed(let name, let reason):
            return "Zsign could not sign \(name). \(reason)"
        }
    }
}
