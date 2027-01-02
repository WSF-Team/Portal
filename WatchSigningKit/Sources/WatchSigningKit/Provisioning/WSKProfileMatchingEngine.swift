import Foundation

// MARK: - Matching engine

public struct WSKProfileMatch: Sendable, Equatable {
    public let profile: WSKProvisioningProfile
    public let score: Int
    public let reasons: [String]
}

public struct WSKCertificateDescriptor: Sendable, Equatable {
    public let certificateData: Data
    public let teamIdentifier: String?
    public init(certificateData: Data, teamIdentifier: String?) {
        self.certificateData = certificateData
        self.teamIdentifier = teamIdentifier
    }
}

public enum WSKProfileMatchingEngine {
    /// Selects the best profile for one bundle from a certificate descriptor.
    public static func match(
        bundleIdentifier: String,
        platform: WSKPlatform,
        certificate: WSKCertificateDescriptor,
        profiles: [WSKProvisioningProfile],
        requiredDeviceIDs: [String] = [],
        date: Date = Date(),
        failedOperation: String = "Match provisioning profile"
    ) throws -> WSKProfileMatch {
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
        platform: WSKPlatform,
        certificate: WSKCertificateIdentity,
        profiles: [WSKProvisioningProfile],
        requiredDeviceIDs: [String] = [],
        date: Date = Date(),
        failedOperation: String = "Match provisioning profile"
    ) throws -> WSKProfileMatch {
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
        platform: WSKPlatform,
        teamIdentifier: String?,
        certificateData: Data,
        profiles: [WSKProvisioningProfile],
        requiredDeviceIDs: [String],
        date: Date,
        failedOperation: String
    ) throws -> WSKProfileMatch {
        var candidates: [WSKProfileMatch] = []
        var rejectionReasons: [String] = []

        for profile in profiles {
            if profile.isExpired(at: date) {
                rejectionReasons.append("\(profile.name ?? profile.uuid): expired")
                continue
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
                    try WSKDeviceAuthorizationValidator.validate(profile: profile, requiredDeviceIDs: requiredDeviceIDs, bundleIdentifier: bundleIdentifier)
                } catch let error as WSKError {
                    rejectionReasons.append("\(profile.name ?? profile.uuid): \(error.message)")
                    continue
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
            candidates.append(WSKProfileMatch(profile: profile, score: score, reasons: reasons))
        }

        guard let best = candidates.sorted(by: { $0.score > $1.score }).first else {
            let detail = rejectionReasons.isEmpty ? "No profiles were supplied." : rejectionReasons.joined(separator: "; ")
            throw WSKError(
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

