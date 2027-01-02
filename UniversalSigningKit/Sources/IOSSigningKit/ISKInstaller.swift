import Foundation
import UniversalSigningKit
import USKZsignEngine

/// Installation helpers for iOS packages. Simulator installation works on a
/// Mac with Xcode. Device installation stays user-mediated: Portal never
/// installs an IPA on an iPhone by itself.
public enum ISKInstaller {
    public static var isSimulatorInstallAvailable: Bool {
        USKSimulatorInstaller.isAvailable
    }

    @discardableResult
    public static func installOnSimulator(
        appURL: URL,
        simulatorUDID: String,
        bundleIdentifier: String? = nil,
        launch: Bool = true
    ) throws -> USKSimulatorInstallResult {
        let graph = try USKBundleInspector.inspectPackage(at: appURL)
        let errors = ISKCompatibilityEngine.issues(for: graph).filter { $0.severity == "error" }
        guard errors.isEmpty else {
            throw USKError(
                .incorrectExecutablePlatform,
                errors.map(\.message).joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Install on iOS Simulator"
            )
        }
        guard let identifier = bundleIdentifier ?? graph.rootBundleIdentifier, !identifier.isEmpty else {
            throw USKError(
                .invalidApplicationStructure,
                "The app has no bundle identifier.",
                failedOperation: "Install on iOS Simulator"
            )
        }
        return try USKSimulatorInstaller.install(
            appURL: appURL,
            simulatorUDID: simulatorUDID,
            bundleIdentifier: identifier,
            launch: launch
        )
    }

    /// Steps shown to the user after signing. Installation is not automatic.
    public static let deviceInstallSteps: [String] = [
        "Sign the app with a development or ad-hoc profile that lists the iPhone UDID.",
        "Export the signed .ipa and host it from an HTTPS server that the iPhone trusts, or install the .ipa from a Mac with Xcode.",
        "On iPhone, open the install link in Safari and confirm the installation prompt.",
        "If iOS asks for trust, open Settings > General > VPN & Device Management, select the developer certificate and tap Trust.",
        "Enable Settings > Privacy & Security > Developer Mode on iOS 16 or later, then restart the iPhone when asked."
    ]

    /// Command that installs a signed IPA on a paired device from a Mac.
    public static func coreDeviceInstallCommand(ipaURL: URL, deviceUDID: String) -> String {
        "xcrun devicectl device install app --device \(USKZsignShell.quote(deviceUDID)) \(USKZsignShell.quote(ipaURL.path))"
    }
}
