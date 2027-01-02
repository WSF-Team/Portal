import Foundation
import UniversalSigningKit

/// Signals which installation mechanisms Portal can offer for an iOS package.
public enum ISKInstallationMechanism: String, Codable, Sendable {
    case localOTA
    case macCoreDevice
    case exportOnly
}

public struct ISKCapabilities: Codable, Sendable, Equatable {
    public let platform: String
    public let supportsInspection: Bool
    public let supportsSigning: Bool
    public let supportsProvisioningValidation: Bool
    public let supportsExport: Bool
    public let installationMechanisms: [ISKInstallationMechanism]
    public let computerFreeInstallationVerified: Bool
    public let notes: [String]
}

/// Wraps the shared UniversalSigningKit engine for iOS and iPadOS packages.
/// It does not re-implement signing.
public final class ISKManager: @unchecked Sendable {
    public let engine: USKManager

    public init(engine: USKManager = USKManager()) {
        self.engine = engine
    }

    public static func capabilities() -> ISKCapabilities {
        ISKCapabilities(
            platform: "iOS / iPadOS",
            supportsInspection: true,
            supportsSigning: true,
            supportsProvisioningValidation: true,
            supportsExport: true,
            installationMechanisms: [.localOTA, .exportOnly, .macCoreDevice],
            computerFreeInstallationVerified: false,
            notes: [
                "Import and local signing use the shared engine.",
                "Portal's existing OTA server can deliver signed iOS packages. Portal has not verified this flow end to end in this workspace.",
                "CoreDevice installation needs macOS."
            ]
        )
    }

    public func importPackage(at url: URL) async throws -> USKImportedPackage {
        let package = try await engine.importPackage(at: url)
        guard package.metadata.packageKind.platform == .iOS || package.metadata.packageKind.platform == .watchOS else {
            throw USKError(
                .incorrectExecutablePlatform,
                "This package targets \(package.metadata.packageKind.platform?.name ?? "an unknown platform"), not iOS.",
                affectedBundle: package.metadata.bundleIdentifier,
                failedOperation: "Import iOS package"
            )
        }
        return package
    }

    public func sign(
        package: USKImportedPackage,
        certificateID: String?,
        profileUUIDs: [String]?,
        configuration: USKSigningConfiguration,
        progress: USKProgressReporter? = nil
    ) async throws -> USKSigningResult {
        try await engine.sign(
            package: package,
            certificateID: certificateID,
            profileUUIDs: profileUUIDs,
            configuration: configuration,
            progress: progress
        )
    }

    public func export(
        result: USKSigningResult,
        format: USKPackageExporter.ExportFormat = .ipa,
        to destination: URL
    ) async throws -> URL {
        try await engine.export(result: result, format: format, to: destination)
    }

    /// Picks the build configuration for the host. It never offers a macOS
    /// tool from iOS and never offers OTA for non-iOS packages.
    public static func mechanisms(for packageKind: USKPackageKind) -> [ISKInstallationMechanism] {
        guard packageKind.platform == .iOS else { return [.exportOnly] }
        #if os(macOS)
        return [.localOTA, .exportOnly, .macCoreDevice]
        #else
        return [.localOTA, .exportOnly]
        #endif
    }
}
