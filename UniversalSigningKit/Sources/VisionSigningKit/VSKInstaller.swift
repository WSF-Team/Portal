import Foundation
import UniversalSigningKit
import USKZsignEngine

/// Install paths for visionOS packages. A visionOS simulator app installs with
/// `simctl` on an Apple-silicon Mac. A physical Apple Vision Pro installs from
/// a Mac with Xcode or `devicectl` after Developer Mode is enabled; Portal
/// cannot install it from iPhone.
public enum VSKInstaller {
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
        let errors = VSKZsignEngine.issues(for: graph).filter { $0.severity == "error" }
        guard errors.isEmpty else {
            throw USKError(
                .incorrectExecutablePlatform,
                errors.map(\.message).joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Install on visionOS Simulator"
            )
        }
        guard let identifier = bundleIdentifier ?? graph.rootBundleIdentifier, !identifier.isEmpty else {
            throw USKError(
                .invalidApplicationStructure,
                "The app has no bundle identifier.",
                failedOperation: "Install on visionOS Simulator"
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
        "On Apple Vision Pro open Settings > Privacy & Security > Developer Mode, turn it on, and restart the device when asked.",
        "Pair the Apple Vision Pro with a Mac: open Xcode or Device Hub, select the Vision Pro, and enter the pairing code shown on the headset.",
        "Sign the visionOS app with a visionOS development or ad-hoc profile that lists the Apple Vision Pro UDID.",
        "Install the signed .ipa from the Mac with Device Hub or the devicectl command below.",
        "iPhone-only visionOS installation is not available. Portal exports the signed package and shows these steps."
    ]

    public static func coreDeviceInstallCommand(ipaURL: URL, deviceUDID: String) -> String {
        "xcrun devicectl device install app --device \(USKZsignShell.quote(deviceUDID)) \(USKZsignShell.quote(ipaURL.path))"
    }
}
