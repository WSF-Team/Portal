import Foundation
import UniversalSigningKit
import USKZsignEngine

public enum ISKExportFormat: String, Codable, Sendable, CaseIterable {
    case ipa
    case appDirectory

    var packageFormat: USKPackageExporter.ExportFormat {
        self == .ipa ? .ipa : .appDirectory
    }
}

public struct ISKExportResult: Codable, Sendable, Equatable {
    public let url: URL
    public let format: ISKExportFormat
    public let byteCount: Int64

    public init(url: URL, format: ISKExportFormat, byteCount: Int64) {
        self.url = url
        self.format = format
        self.byteCount = byteCount
    }
}

/// Exports signed iOS packages and creates local OTA manifests. A manifest is
/// only a descriptor: the iPhone must still trust the HTTPS host and the
/// provisioning profile must authorize the device.
public enum ISKExporter {
    public static func export(
        applicationURL: URL,
        format: ISKExportFormat = .ipa,
        to destination: URL
    ) async throws -> ISKExportResult {
        let issues = try ISKZsignEngine.preflight(applicationURL: applicationURL)
        let errors = issues.filter { $0.severity == "error" }
        guard errors.isEmpty else {
            throw USKError(
                .invalidApplicationStructure,
                errors.map(\.message).joined(separator: " "),
                failedOperation: "Export iOS package"
            )
        }
        let exported = try await USKPackageExporter.export(
            signedApplicationURL: applicationURL,
            format: format.packageFormat,
            to: destination
        )
        return ISKExportResult(
            url: exported,
            format: format,
            byteCount: USKZsignByteCounter.byteCount(at: exported)
        )
    }

    /// Builds an OTA manifest for a signed IPA hosted on an HTTPS server.
    public static func otaManifest(applicationURL: URL, payloadURL: URL, title: String? = nil) throws -> Data {
        let info = try USKZsignInfoPlist.load(appURL: applicationURL)
        guard let bundleIdentifier = info["CFBundleIdentifier"] as? String, !bundleIdentifier.isEmpty else {
            throw USKError(.invalidApplicationStructure, "Info.plist has no CFBundleIdentifier.", failedOperation: "Build OTA manifest")
        }
        let version = (info["CFBundleShortVersionString"] as? String)
            ?? (info["CFBundleVersion"] as? String)
            ?? "0"
        let resolvedTitle = title
            ?? (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? bundleIdentifier
        return try USKInstallationManifestBuilder.buildManifest(
            bundleIdentifier: bundleIdentifier,
            version: version,
            title: resolvedTitle,
            payloadURL: payloadURL
        )
    }

    public static func installationLink(manifestURL: URL) -> String {
        USKInstallationManifestBuilder.installationLink(manifestURL: manifestURL)
    }
}
