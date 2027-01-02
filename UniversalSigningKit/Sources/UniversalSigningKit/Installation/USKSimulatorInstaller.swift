import Foundation

public struct USKSimulatorInstallResult: Codable, Sendable, Equatable {
    public let simulatorUDID: String
    public let bundleIdentifier: String
    public let installed: Bool
    public let launched: Bool
    public let detail: String

    public init(simulatorUDID: String, bundleIdentifier: String, installed: Bool, launched: Bool, detail: String) {
        self.simulatorUDID = simulatorUDID
        self.bundleIdentifier = bundleIdentifier
        self.installed = installed
        self.launched = launched
        self.detail = detail
    }
}

/// Installs a simulator-slice `.app` on a booted simulator with `xcrun simctl`.
/// This is a macOS-only host tool. iOS apps cannot install other apps and have
/// no access to `simctl`.
public enum USKSimulatorInstaller {
    public static var isAvailable: Bool {
        #if os(macOS)
        return FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun")
        #else
        return false
        #endif
    }

    @discardableResult
    public static func install(
        appURL: URL,
        simulatorUDID: String,
        bundleIdentifier: String,
        launch: Bool = true
    ) throws -> USKSimulatorInstallResult {
        #if os(macOS)
        guard isAvailable else {
            throw USKError(
                .installationProviderUnavailable,
                "xcrun is not available on this Mac.",
                affectedBundle: bundleIdentifier,
                failedOperation: "Install on simulator",
                recoverySuggestion: "Install Xcode and select a developer directory with xcode-select."
            )
        }
        let app = appURL.standardizedFileURL
        let installOutput = try runSimctl(["install", simulatorUDID, app.path], operation: "Install on simulator", bundleIdentifier: bundleIdentifier)

        var launched = false
        var detail = installOutput
        if launch {
            do {
                let launchOutput = try runSimctl(["launch", simulatorUDID, bundleIdentifier], operation: "Launch on simulator", bundleIdentifier: bundleIdentifier)
                launched = true
                detail += launchOutput.isEmpty ? "" : "\n" + launchOutput
            } catch {
                detail += "\nInstalled, but launch failed: \(error.localizedDescription)"
            }
        }
        return USKSimulatorInstallResult(
            simulatorUDID: simulatorUDID,
            bundleIdentifier: bundleIdentifier,
            installed: true,
            launched: launched,
            detail: detail.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        #else
        throw USKError(
            .installationProviderUnavailable,
            "Simulator installation needs a Mac with Xcode. This device cannot run xcrun simctl.",
            affectedBundle: bundleIdentifier,
            failedOperation: "Install on simulator"
        )
        #endif
    }

    #if os(macOS)
    private static func runSimctl(_ arguments: [String], operation: String, bundleIdentifier: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl"] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw USKError(
                .installationProviderUnavailable,
                "Could not run xcrun simctl: \(error.localizedDescription)",
                affectedBundle: bundleIdentifier,
                failedOperation: operation
            )
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw USKError(
                .installationRejected,
                "simctl \(arguments.first ?? "") failed for \(bundleIdentifier): \(output.trimmingCharacters(in: .whitespacesAndNewlines))",
                affectedBundle: bundleIdentifier,
                failedOperation: operation,
                recoverySuggestion: "Check that the simulator is booted and that the app was built for that simulator platform."
            )
        }
        return output
    }
    #endif
}
