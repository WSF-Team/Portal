import Foundation
import UniversalSigningKit
import USKZsignEngine

/// Install paths for watchOS packages. A watchOS simulator app installs with
/// `simctl` on a Mac. On a physical Apple Watch, the system Watch app performs
/// the install after the iPhone companion app is installed; no public iPhone
/// API can do this from Portal.
public enum WSKInstaller {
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
        let blockers = WSKDiagnostics.signingBlockers(for: graph)
        guard blockers.isEmpty else {
            throw USKError(
                .incorrectExecutablePlatform,
                blockers.joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Install on watchOS Simulator"
            )
        }
        guard let identifier = bundleIdentifier ?? graph.rootBundleIdentifier, !identifier.isEmpty else {
            throw USKError(
                .invalidApplicationStructure,
                "The app has no bundle identifier.",
                failedOperation: "Install on watchOS Simulator"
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
        "Pair the Apple Watch with the iPhone in the Watch app.",
        "On Apple Watch open Settings > Privacy & Security > Developer Mode, turn it on, restart, and confirm. The row appears after the watch is prepared for development with Xcode.",
        "Sign the iPhone companion app and its embedded Watch app with profiles that list both device UDIDs.",
        "Install the signed iPhone app on the paired iPhone, then open the Watch app > Available Apps and tap Install.",
        "Keep the Apple Watch on its charger and near the iPhone until the install finishes. Portal cannot confirm this install."
    ]

    public static func coreDeviceInstallCommand(ipaURL: URL, deviceUDID: String) -> String {
        "xcrun devicectl device install app --device \(USKZsignShell.quote(deviceUDID)) \(USKZsignShell.quote(ipaURL.path))"
    }
}
