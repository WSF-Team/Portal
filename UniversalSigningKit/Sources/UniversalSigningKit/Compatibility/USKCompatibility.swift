import Foundation

// MARK: - Compatibility engine

public struct USKCompatibilityCheck: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case passed, warning, failed, unknown }
    public let title: String
    public let status: Status
    public let detail: String
}

public struct USKCompatibilityReport: Codable, Sendable, Equatable {
    public let overallStatus: USKCompatibilityCheck.Status
    public let checks: [USKCompatibilityCheck]
    public let installationMethods: [String]
    public let summary: String
}

public enum USKDeviceCompatibilityEngine {
    public static func evaluate(
        device: USKDeviceDescriptor?,
        metadata: USKApplicationMetadata,
        profile: USKProvisioningProfile? = nil,
        certificate: USKCertificateIdentity? = nil
    ) -> USKCompatibilityReport {
        var checks: [USKCompatibilityCheck] = []
        var methods: [String] = []

        // Package kind.
        switch metadata.packageKind {
        case .iosWithWatchApplication:
            checks.append(.init(title: "Package type", status: .passed, detail: "iOS application with an embedded watchOS app. The system can deliver the watch app after the iOS app installs."))
            methods.append("iOS OTA companion installation")
            methods.append("System Watch app installation")
        case .standaloneWatchApplication:
            checks.append(.init(title: "Package type", status: .warning, detail: "Standalone watchOS application. It cannot be installed from an iPhone without a companion application, and Portal cannot convert it."))
        case .legacyWatchKitApplication:
            checks.append(.init(title: "Package type", status: .warning, detail: "Legacy WatchKit application. Signing is supported; installation support is unverified."))
        default:
            checks.append(.init(title: "Package type", status: .failed, detail: "Unsupported package type: \(metadata.packageKind.displayName)."))
        }

        // Architectures.
        let watchArchs = metadata.watchArchitectures
        if watchArchs.isEmpty {
            checks.append(.init(title: "Watch architecture", status: .unknown, detail: "The watch executable architecture could not be read."))
        } else {
            let supported: Set<String> = ["arm64_32", "arm64", "arm64e", "armv7k", "armv7", "armv7s"]
            if watchArchs.contains(where: { supported.contains($0) }) {
                checks.append(.init(title: "Watch architecture", status: .passed, detail: "Supported watch architecture: \(watchArchs.joined(separator: ", "))."))
            } else {
                checks.append(.init(title: "Watch architecture", status: .failed, detail: "No supported watch architecture: \(watchArchs.joined(separator: ", "))."))
            }
        }

        // Minimum OS vs device OS.
        let minimum = metadata.watchMinimumOSVersion.flatMap { USKVersion(string: $0) }
        if let minimum, let deviceOS = device?.osVersion, let deviceVersion = USKVersion(string: deviceOS) {
            if deviceVersion >= minimum {
                checks.append(.init(title: "watchOS version", status: .passed, detail: "Device \(deviceVersion) meets minimum \(minimum)."))
            } else {
                checks.append(.init(title: "watchOS version", status: .failed, detail: "Device \(deviceVersion) is older than the required \(minimum)."))
            }
        } else {
            checks.append(.init(title: "watchOS version", status: .unknown, detail: "The Watch OS version is not available from iOS. Enter it manually to check the minimum version."))
        }

        // Pairing.
        if let device {
            switch device.pairingState {
            case .paired: checks.append(.init(title: "Pairing", status: .passed, detail: "Apple Watch reports as paired."))
            case .notPaired: checks.append(.init(title: "Pairing", status: .failed, detail: "No Apple Watch is paired."))
            case .unknown: checks.append(.init(title: "Pairing", status: .unknown, detail: "Pairing state is not available."))
            }
        } else {
            checks.append(.init(title: "Pairing", status: .unknown, detail: "No Apple Watch descriptor selected."))
        }

        // Provisioning device authorization.
        if let profile {
            if profile.provisionsAllDevices {
                checks.append(.init(title: "Device authorization", status: .passed, detail: "Profile authorizes all devices."))
            } else if let watchUDID = device?.deviceIdentifier {
                if profile.containsDevice(watchUDID) {
                    checks.append(.init(title: "Device authorization", status: .passed, detail: "Profile includes the watch identifier."))
                } else {
                    checks.append(.init(title: "Device authorization", status: .failed, detail: "Profile does not include the watch identifier."))
                }
            } else {
                checks.append(.init(title: "Device authorization", status: .unknown, detail: "Enter the Watch UDID to check whether the profile authorizes it."))
            }
        } else {
            checks.append(.init(title: "Provisioning profile", status: .unknown, detail: "No profile selected yet."))
        }

        // Certificate expiration.
        if let certificate {
            if certificate.summary.isExpired() {
                checks.append(.init(title: "Signing certificate", status: .failed, detail: "The selected certificate is expired."))
            } else {
                checks.append(.init(title: "Signing certificate", status: .passed, detail: "Certificate is usable."))
            }
        }

        let overall: USKCompatibilityCheck.Status
        if checks.contains(where: { $0.status == .failed }) { overall = .failed }
        else if checks.contains(where: { $0.status == .warning }) { overall = .warning }
        else if checks.contains(where: { $0.status == .unknown }) { overall = .unknown }
        else { overall = .passed }

        return USKCompatibilityReport(
            overallStatus: overall,
            checks: checks,
            installationMethods: methods,
            summary: overall == .passed
                ? "The package is compatible with the selected target. Watch installation still depends on system behavior and is not verified by Portal."
                : "Review the compatibility checks before signing."
        )
    }
}
