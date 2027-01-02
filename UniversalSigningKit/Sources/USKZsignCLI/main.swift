import Foundation
import UniversalSigningKit
import USKZsignEngine
import IOSSigningKit
import WatchSigningKit
import TVSigningKit
import VisionSigningKit

enum CLIError: Error, LocalizedError {
    case usage(String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .usage(let text): return text
        case .message(let text): return text
        }
    }
}

enum CLIPlatform: String, CaseIterable {
    case ios
    case watchos
    case tvos
    case visionos

    func preflight(appURL: URL) throws -> [String] {
        switch self {
        case .ios:
            return try ISKZsignEngine.preflight(applicationURL: appURL).map { "\($0.severity): \($0.message)" }
        case .watchos:
            return try WSKZsignEngine.preflight(applicationURL: appURL).map { "error: \($0)" }
        case .tvos:
            return try TSKZsignEngine.preflight(applicationURL: appURL).map { "\($0.severity): \($0.message)" }
        case .visionos:
            return try VSKZsignEngine.preflight(applicationURL: appURL).map { "\($0.severity): \($0.message)" }
        }
    }

    func sign(appURL: URL, credential: USKZsignCredential, bundleIdentifier: String?) throws -> USKZsignResult {
        switch self {
        case .ios:
            return try ISKZsignEngine.sign(
                applicationURL: appURL,
                credential: credential,
                options: ISKZsignOptions(bundleIdentifier: bundleIdentifier)
            ).result
        case .watchos:
            return try WSKZsignEngine.sign(
                applicationURL: appURL,
                credential: credential,
                options: WSKZsignOptions(bundleIdentifier: bundleIdentifier)
            ).result
        case .tvos:
            return try TSKZsignEngine.sign(
                applicationURL: appURL,
                credential: credential,
                options: TSKZsignOptions(bundleIdentifier: bundleIdentifier)
            ).result
        case .visionos:
            return try VSKZsignEngine.sign(
                applicationURL: appURL,
                credential: credential,
                options: VSKZsignOptions(bundleIdentifier: bundleIdentifier)
            ).result
        }
    }

    func installOnSimulator(
        appURL: URL,
        simulatorUDID: String,
        bundleIdentifier: String?,
        launch: Bool
    ) throws -> USKSimulatorInstallResult {
        switch self {
        case .ios:
            return try ISKInstaller.installOnSimulator(
                appURL: appURL, simulatorUDID: simulatorUDID, bundleIdentifier: bundleIdentifier, launch: launch
            )
        case .watchos:
            return try WSKInstaller.installOnSimulator(
                appURL: appURL, simulatorUDID: simulatorUDID, bundleIdentifier: bundleIdentifier, launch: launch
            )
        case .tvos:
            return try TSKInstaller.installOnSimulator(
                appURL: appURL, simulatorUDID: simulatorUDID, bundleIdentifier: bundleIdentifier, launch: launch
            )
        case .visionos:
            return try VSKInstaller.installOnSimulator(
                appURL: appURL, simulatorUDID: simulatorUDID, bundleIdentifier: bundleIdentifier, launch: launch
            )
        }
    }
}

@main
struct USKZsignCLI {
    static let usage = """
    Usage:
      usk-zsign capabilities
      usk-zsign inspect <ios|watchos|tvos|visionos> <app path>
      usk-zsign sign <ios|watchos|tvos|visionos> <app path> [options]
        --bundle-id <id>          Rewrite CFBundleIdentifier with Zsign
        --p12 <path> --password <password> --profile <path> [--entitlements <path>]
                                  Sign with a certificate and provisioning profile
                                  (or set USK_ZSIGN_PASSWORD instead of --password)
        --simulator <udid>        Install and launch the signed bundle with simctl
        --no-launch               Install without launching
        Default (without --p12) is ad-hoc signing.
    """

    static func main() async {
        do {
            try await run(Array(CommandLine.arguments.dropFirst()))
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func run(_ arguments: [String]) async throws {
        guard let command = arguments.first else {
            throw CLIError.usage(usage)
        }
        switch command {
        case "capabilities":
            let caps = USKZsignCapabilities.current
            print("Zsign engine: \(caps.platform)")
            print("ad-hoc=\(caps.supportsAdHocSigning) certificate=\(caps.supportsCertificateSigning) multipleProfiles=\(caps.supportsMultipleProvisioningProfiles) installs=\(caps.providesInstallation)")
            for note in caps.notes { print("- \(note)") }
        case "inspect":
            guard arguments.count >= 3, let platform = CLIPlatform(rawValue: arguments[1]) else {
                throw CLIError.usage(usage)
            }
            let appURL = URL(fileURLWithPath: arguments[2]).standardizedFileURL
            let issues = try platform.preflight(appURL: appURL)
            if issues.isEmpty {
                print("\(platform.rawValue): ready for Zsign (\(appURL.lastPathComponent))")
            } else {
                print("\(platform.rawValue): \(issues.count) issue(s)")
                for issue in issues { print("  \(issue)") }
            }
            let blocking = issues.filter { $0.hasPrefix("error:") }.count
            if blocking > 0 {
                throw CLIError.message("Preflight found \(blocking) blocking issue(s).")
            }
        case "sign":
            try signCommand(Array(arguments.dropFirst()))
        default:
            throw CLIError.usage("Unknown command '\(command)'.\n\n\(usage)")
        }
    }

    static func signCommand(_ arguments: [String]) throws {
        guard arguments.count >= 2, let platform = CLIPlatform(rawValue: arguments[0]) else {
            throw CLIError.usage(usage)
        }
        let appURL = URL(fileURLWithPath: arguments[1]).standardizedFileURL
        var bundleIdentifier: String?
        var p12Path: String?
        var password: String?
        var profilePath: String?
        var entitlementsPath: String?
        var simulatorUDID: String?
        var launch = true

        var index = 2
        while index < arguments.count {
            let flag = arguments[index]
            func value() throws -> String {
                guard index + 1 < arguments.count else {
                    throw CLIError.usage("Missing value for \(flag).\n\n\(usage)")
                }
                index += 1
                return arguments[index]
            }
            switch flag {
            case "--bundle-id": bundleIdentifier = try value()
            case "--p12": p12Path = try value()
            case "--password": password = try value()
            case "--profile": profilePath = try value()
            case "--entitlements": entitlementsPath = try value()
            case "--simulator": simulatorUDID = try value()
            case "--no-launch": launch = false
            default: throw CLIError.usage("Unknown option '\(flag)'.\n\n\(usage)")
            }
            index += 1
        }

        let credential: USKZsignCredential
        if let p12Path {
            let resolvedPassword = password ?? ProcessInfo.processInfo.environment["USK_ZSIGN_PASSWORD"]
            guard let resolvedPassword, let profilePath else {
                throw CLIError.usage("--p12 needs --password (or the USK_ZSIGN_PASSWORD environment variable) and --profile.")
            }
            credential = .pkcs12(
                certificateURL: URL(fileURLWithPath: p12Path),
                password: resolvedPassword,
                provisioningProfileURL: URL(fileURLWithPath: profilePath),
                entitlementsURL: entitlementsPath.map { URL(fileURLWithPath: $0) }
            )
        } else {
            credential = .adhoc
        }

        let result = try platform.sign(appURL: appURL, credential: credential, bundleIdentifier: bundleIdentifier)
        print("signed: \(result.applicationURL.lastPathComponent) adHoc=\(result.isAdHoc) bundle=\(result.bundleIdentifier ?? "unknown") durationMs=\(result.durationMilliseconds)")
        for note in result.notes { print("note: \(note)") }

        if let simulatorUDID {
            let installed = try platform.installOnSimulator(
                appURL: appURL,
                simulatorUDID: simulatorUDID,
                bundleIdentifier: bundleIdentifier ?? result.bundleIdentifier,
                launch: launch
            )
            print("simulator: udid=\(installed.simulatorUDID) bundle=\(installed.bundleIdentifier) installed=\(installed.installed) launched=\(installed.launched)")
            if !installed.detail.isEmpty {
                for line in installed.detail.split(separator: "\n") { print("simctl: \(line)") }
            }
            guard installed.launched || !launch else {
                throw CLIError.message("The app installed on the simulator but did not launch.")
            }
        }
    }
}
