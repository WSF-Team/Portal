import Foundation

// MARK: - Matching engine

public struct USKProfileMatch: Sendable, Equatable {
    public let profile: USKProvisioningProfile
    public let score: Int
    public let reasons: [String]
}

public struct USKCertificateDescriptor: Sendable, Equatable {
    public let certificateData: Data
    public let teamIdentifier: String?
    public init(certificateData: Data, teamIdentifier: String?) {
        self.certificateData = certificateData
        self.teamIdentifier = teamIdentifier
    }
}

public enum USKProfileMatchingEngine {
    /// Selects the best profile for one bundle from a certificate descriptor.
    public static func match(
        bundleIdentifier: String,
        platform: USKPlatform,
        certificate: USKCertificateDescriptor,
        profiles: [USKProvisioningProfile],
        requiredDeviceIDs: [String] = [],
        date: Date = Date(),
        failedOperation: String = "Match provisioning profile"
    ) throws -> USKProfileMatch {
        return try _match(
            bundleIdentifier: bundleIdentifier,
            platform: platform,
            teamIdentifier: certificate.teamIdentifier,
            certificateData: certificate.certificateData,
            profiles: profiles,
            requiredDeviceIDs: requiredDeviceIDs,
            date: date,
            failedOperation: failedOperation
        )
    }

    /// Selects the best profile for one bundle. Throws with a precise reason
    /// when no profile is valid; never alters a profile to fit.
    public static func match(
        bundleIdentifier: String,
        platform: USKPlatform,
        certificate: USKCertificateIdentity,
        profiles: [USKProvisioningProfile],
        requiredDeviceIDs: [String] = [],
        date: Date = Date(),
        failedOperation: String = "Match provisioning profile"
    ) throws -> USKProfileMatch {
        return try _match(
            bundleIdentifier: bundleIdentifier,
            platform: platform,
            teamIdentifier: certificate.summary.teamIdentifier,
            certificateData: certificate.certificateData,
            profiles: profiles,
            requiredDeviceIDs: requiredDeviceIDs,
            date: date,
            failedOperation: failedOperation
        )
    }

    private static func _match(
        bundleIdentifier: String,
        platform: USKPlatform,
        teamIdentifier: String?,
        certificateData: Data,
        profiles: [USKProvisioningProfile],
        requiredDeviceIDs: [String],
        date: Date,
        failedOperation: String
    ) throws -> USKProfileMatch {
        var candidates: [USKProfileMatch] = []
        var rejectionReasons: [String] = []

        for profile in profiles {
            if profile.isExpired(at: date) {
                rejectionReasons.append("\(profile.name ?? profile.uuid): expired")
                continue
            }
            if let verification = profile.signatureVerification {
                switch verification.status {
                case .invalidSignature, .invalidStructure:
                    rejectionReasons.append("\(profile.name ?? profile.uuid): signature invalid (\(verification.reason))")
                    continue
                case .unsigned:
                    rejectionReasons.append("\(profile.name ?? profile.uuid): profile is not signed")
                    continue
                case .validTrusted, .validUntrusted:
                    break
                }
            }
            let team = teamIdentifier
            if let team, let profileTeam = profile.teamIdentifiers.first, team != profileTeam {
                rejectionReasons.append("\(profile.name ?? profile.uuid): different team")
                continue
            }
            if !profile.developerCertificates.contains(certificateData) && !profile.developerCertificates.isEmpty {
                rejectionReasons.append("\(profile.name ?? profile.uuid): certificate not included")
                continue
            }
            if !profile.matchesBundleIdentifier(bundleIdentifier) {
                rejectionReasons.append("\(profile.name ?? profile.uuid): bundle identifier mismatch")
                continue
            }
            if !profile.supportsPlatform(platform) {
                rejectionReasons.append("\(profile.name ?? profile.uuid): platform mismatch")
                continue
            }
            if !requiredDeviceIDs.isEmpty {
                do {
                    try USKDeviceAuthorizationValidator.validate(profile: profile, requiredDeviceIDs: requiredDeviceIDs, bundleIdentifier: bundleIdentifier)
                } catch let error as USKError {
                    rejectionReasons.append("\(profile.name ?? profile.uuid): \(error.message)")
                    continue
                }
                // Platform-aware check: when the required identifier is a valid
                // UDID, the typed registration must be covered by this profile
                // (which also checks that the profile supports the platform).
                if let kind = USKDeviceRegistrationKind(platform: platform) {
                    let uncovered = requiredDeviceIDs.first { deviceID in
                        guard let registration = USKDeviceRegistration(kind: kind, identifier: deviceID) else { return false }
                        return !registration.isCovered(by: profile)
                    }
                    if let uncovered {
                        rejectionReasons.append("\(profile.name ?? profile.uuid): device \(uncovered) is not a registered \(kind.displayName) device for this profile")
                        continue
                    }
                }
            }

            var score = 0
            var reasons: [String] = []
            if !profile.isWildcard {
                score += 100
                reasons.append("explicit application identifier")
            } else {
                score += 20
                reasons.append("wildcard application identifier")
            }
            if profile.supportsDeviceInstallation {
                score += 30
                reasons.append("supports device installation")
            }
            if profile.provisionedDevices != nil && !profile.provisionsAllDevices {
                score += 5
            }
            let remaining = profile.expirationDate.timeIntervalSince(date)
            if remaining > 7 * 86_400 { score += 10 }
            if profile.isXcodeManaged { score += 2 }
            candidates.append(USKProfileMatch(profile: profile, score: score, reasons: reasons))
        }

        guard let best = candidates.sorted(by: { $0.score > $1.score }).first else {
            let detail = rejectionReasons.isEmpty ? "No profiles were supplied." : rejectionReasons.joined(separator: "; ")
            throw USKError(
                .invalidProvisioningProfile,
                "No provisioning profile matches \(bundleIdentifier).",
                diagnosticDetail: detail,
                affectedBundle: bundleIdentifier,
                failedOperation: failedOperation,
                recoverySuggestion: "Import a valid profile for this bundle identifier, team, certificate, platform and devices."
            )
        }
        return best
    }
}

