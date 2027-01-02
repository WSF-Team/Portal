import Foundation
import UIKit
import UniversalSigningKit

private struct WatchSigningInstallApp: AppInfoPresentable {
    let name: String?
    let version: String?
    let identifier: String?
    var date: Date? { nil }
    var icon: String? { nil }
    var uuid: String? { nil }
    var source: URL? { nil }
    var isSigned: Bool { true }
}

/// Connects WatchSigningKit's installation flow to Portal's existing local OTA
/// server. WatchSigningKit builds the OTA manifest and never claims the watch
/// app was installed; Portal serves the signed IPA and manifest.
@MainActor
enum WatchSigningInstallationHandler {
    /// Keeps the running installer alive while iOS downloads the manifest/IPA.
    private static var activeInstaller: ServerInstaller?

    /// Serves a WatchSigningKit-signed IPA through Portal's `ServerInstaller`
    /// and opens the `itms-services` link. Called by `USKMainView`'s OTA hook.
    ///
    /// - Returns: The `itms-services` link that was opened.
    @discardableResult
    static func present(result: USKSigningResult, ipaURL: URL) async throws -> String {
        let viewModel = InstallerStatusViewModel()
        let app = WatchSigningInstallApp(
            name: result.signedApplicationURL.deletingPathExtension().lastPathComponent,
            version: "1.0",
            identifier: result.rootBundleIdentifier
        )
        let installer = try ServerInstaller(app: app, viewModel: viewModel)
        installer.packageUrl = ipaURL

        // The manifest must point at the payload URL served by this installer.
        let payloadURL = installer.payloadEndpoint
        let request = USKInstallationRequest(
            signedApplicationURL: result.signedApplicationURL,
            signedIPAURL: ipaURL,
            bundleIdentifier: result.rootBundleIdentifier,
            displayName: app.name ?? "Watch App",
            version: app.version ?? "1.0",
            packageKind: result.packageKind,
            deviceID: nil,
            payloadURLProvider: { payloadURL }
        )
        let installation = try await USKOTAInstallationProvider().install(request, progress: nil)
        installer.manifestOverride = installation.manifest
        // Replace any previous server; releasing it runs its deinit, which
        // shuts the old Vapor server down.
        activeInstaller = nil
        activeInstaller = installer
        viewModel.status = .ready

        let link = installer.iTunesLink
        if let url = URL(string: link) {
            await UIApplication.shared.open(url)
        }
        return link
    }
}
