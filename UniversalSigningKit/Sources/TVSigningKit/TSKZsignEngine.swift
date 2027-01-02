import Foundation
import UniversalSigningKit
import USKZsignEngine

/// Options for the Zsign signing pass (shared type from `USKZsignEngine`).
public typealias TSKZsignOptions = USKZsignOptions

public struct TSKZsignOutcome: Sendable {
    public let result: USKZsignResult
    public let issues: [TSKCompatibilityIssue]
}

public enum TSKSimulatorSupport {
    /// True when the inspected package is an Apple TV simulator build.
    public static func isTVOSSimulator(_ graph: USKBundleGraph) -> Bool {
        guard let root = graph.nodes[graph.rootID] else { return false }
        if root.platform == .tvOSSimulator { return true }
        if graph.packageKind == .simulatorApplication, let info = root.info, USKWatchMetadata.isTVOSPlatform(info) {
            return true
        }
        return false
    }
}

/// Zsign-backed signing engine for tvOS applications. Top Shelf extensions are
/// validated before signing and receive the same provisioning profile in a
/// single Zsign pass; apps that need a separate Top Shelf profile must use the
/// shared per-bundle signer.
public enum TSKZsignEngine {
    public static func issues(for graph: USKBundleGraph) -> [TSKCompatibilityIssue] {
        if TSKSimulatorSupport.isTVOSSimulator(graph) {
            var issues: [TSKCompatibilityIssue] = []
            guard let root = graph.nodes[graph.rootID] else {
                return [TSKCompatibilityIssue(severity: "error", message: "The package has no root application.")]
            }
            if root.kind != .tvosApplication {
                issues.append(TSKCompatibilityIssue(severity: "error", message: "This simulator app does not contain a tvOS application."))
            }
            if root.executableRelativePath == nil {
                issues.append(TSKCompatibilityIssue(severity: "error", message: "The tvOS app has no executable."))
            }
            issues += TSKTopShelfValidator.issues(in: graph)
            return issues
        }
        if graph.packageKind == .simulatorApplication {
            return [TSKCompatibilityIssue(severity: "error", message: "This simulator app does not target the tvOS Simulator.")]
        }
        return TSKCompatibilityEngine.issues(for: graph) + TSKTopShelfValidator.issues(in: graph)
    }

    public static func preflight(applicationURL: URL) throws -> [TSKCompatibilityIssue] {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        return issues(for: graph)
    }

    public static func sign(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: TSKZsignOptions = .init(),
        signer: USKZsignSigner = .shared
    ) throws -> TSKZsignOutcome {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        let issues = issues(for: graph)
        let errors = issues.filter { $0.severity == "error" }
        guard errors.isEmpty else {
            throw USKError(
                .incorrectExecutablePlatform,
                errors.map(\.message).joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Sign tvOS package with Zsign"
            )
        }
        let result = try signer.sign(
            applicationURL: applicationURL,
            credential: credential,
            options: options
        )
        return TSKZsignOutcome(result: result, issues: issues)
    }
}

extension TSKManager {
    /// Signs an extracted `.app` with Zsign. Pass a disposable copy of the app.
    public func signWithZsign(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: TSKZsignOptions = .init()
    ) throws -> TSKZsignOutcome {
        try TSKZsignEngine.sign(applicationURL: applicationURL, credential: credential, options: options)
    }
}
