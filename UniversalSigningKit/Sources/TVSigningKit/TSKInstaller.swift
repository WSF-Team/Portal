import Foundation
import UniversalSigningKit
import USKZsignEngine

/// Install paths for tvOS packages. A tvOS simulator app installs with
/// `simctl` on a Mac. A physical Apple TV installs from a Mac with Xcode or
/// `devicectl`; tvOS has no Developer Mode toggle and no on-device installer.
public enum TSKInstaller {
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
        let errors = TSKZsignEngine.issues(for: graph).filter { $0.severity == "error" }
        guard errors.isEmpty else {
            throw USKError(
                .incorrectExecutablePlatform,
                errors.map(\.message).joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Install on tvOS Simulator"
            )
        }
        guard let identifier = bundleIdentifier ?? graph.rootBundleIdentifier, !identifier.isEmpty else {
            throw USKError(
                .invalidApplicationStructure,
                "The app has no bundle identifier.",
                failedOperation: "Install on tvOS Simulator"
            )
        }
        return try USKSimulatorInstaller.install(
            appURL: appURL,
            simulatorUDID: simulatorUDID,
            bundleIdentifier: identifier,
            launch: launch
        )
    }

    public static let deviceInstallSteps: [String] = [
        "Connect the Apple TV and the Mac to the same network. Pair the Apple TV with the Mac when Xcode or Device Hub asks.",
        "On Apple TV open Settings > Remotes and Devices > Remote App and Devices to show the pairing code when Xcode requests it.",
        "Sign the tvOS app with a tvOS development or ad-hoc profile that lists the Apple TV UDID.",
        "Install the signed .ipa from the Mac with Device Hub or the devicectl command below.",
        "iPhone-only tvOS installation is not available. Portal exports the signed package and shows these steps."
    ]

    public static func coreDeviceInstallCommand(ipaURL: URL, deviceUDID: String) -> String {
        "xcrun devicectl device install app --device \(USKZsignShell.quote(deviceUDID)) \(USKZsignShell.quote(ipaURL.path))"
    }
}
