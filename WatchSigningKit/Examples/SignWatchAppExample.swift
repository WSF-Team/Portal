import Foundation
import WatchSigningKit

/// End-to-end example. Copy into a host app target (iOS/macOS) that links
/// WatchSigningKit. All signing assets are supplied by the user.
@MainActor
func exampleSignWatchApp(
    ipaURL: URL,
    p12URL: URL,
    p12Password: String,
    profileURLs: [URL],
    outputIPA: URL,
    iphoneUDID: String,
    watchUDID: String
) async throws {
    let manager = WSKManager()

    // 1. Import and classify the package.
    let package = try await manager.importPackage(at: ipaURL)
    print("Imported:", package.metadata.name, package.metadata.packageKind.displayName)

    // 2. Import the user's own certificate and provisioning profiles.
    let certificate = try await manager.certificateManager.importIdentity(
        data: try Data(contentsOf: p12URL),
        password: p12Password,
        fileName: p12URL.lastPathComponent
    )
    for url in profileURLs {
        _ = try await manager.provisioningManager.importProfile(data: try Data(contentsOf: url))
    }

    // 3. Sign: nested bundles first, resolving a profile per bundle.
    let reporter = WSKProgressReporter { progress, stage in
        print(String(format: "%.0f%% %@", progress * 100, stage))
    }
    let result = try await manager.sign(
        package: package,
        certificateID: certificate.id,
        profileUUIDs: nil,
        configuration: WSKSigningConfiguration(
            iphoneDeviceID: iphoneUDID,
            watchDeviceID: watchUDID
        ),
        progress: reporter
    )
    for bundle in result.bundles {
        print("Signed:", bundle.bundleIdentifier, bundle.kind.rawValue, bundle.isAdHoc ? "ad-hoc" : "CMS")
    }

    // 4. Export.
    _ = try await manager.export(result: result, format: .ipa, to: outputIPA)
    print("Exported:", outputIPA.path)

    // 5. Report installation capabilities honestly.
    for capability in manager.capabilityRegistry.allCapabilities() {
        print("Capability:", capability.name, capability.status.rawValue)
    }
}
