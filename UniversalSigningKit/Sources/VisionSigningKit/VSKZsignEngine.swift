import Foundation
import UniversalSigningKit
import USKZsignEngine

/// Options for the Zsign signing pass (shared type from `USKZsignEngine`).
public typealias VSKZsignOptions = USKZsignOptions

public struct VSKZsignOutcome: Sendable {
    public let result: USKZsignResult
    public let issues: [VSKCompatibilityIssue]
}

public enum VSKSimulatorSupport {
    /// True when the inspected package is an Apple Vision Pro simulator build.
    public static func isVisionOSSimulator(_ graph: USKBundleGraph) -> Bool {
        guard let root = graph.nodes[graph.rootID] else { return false }
        if root.platform == .visionOSSimulator { return true }
        if graph.packageKind == .simulatorApplication, let info = root.info, USKWatchMetadata.isVisionOSPlatform(info) {
            return true
        }
        return false
    }
}

/// Zsign-backed signing engine for visionOS apps. Spatial resources (.reality,
/// USDZ, RealityKit content) are regular bundle resources; Zsign seals them in
/// `CodeResources` and does not modify them. Validate them before signing.
public enum VSKZsignEngine {
    public static func issues(for graph: USKBundleGraph) -> [VSKCompatibilityIssue] {
        if VSKSimulatorSupport.isVisionOSSimulator(graph) {
            var issues: [VSKCompatibilityIssue] = []
            guard let root = graph.nodes[graph.rootID] else {
                return [VSKCompatibilityIssue(severity: "error", message: "The package has no root application.")]
            }
            if root.kind != .visionOSApplication {
                issues.append(VSKCompatibilityIssue(severity: "error", message: "This simulator app does not contain a visionOS application."))
            }
            if root.executableRelativePath == nil {
                issues.append(VSKCompatibilityIssue(severity: "error", message: "The visionOS app has no executable."))
            }
            return issues
        }
        if graph.packageKind == .simulatorApplication {
            return [VSKCompatibilityIssue(severity: "error", message: "This simulator app does not target the visionOS Simulator.")]
        }
        return VSKCompatibilityEngine.issues(for: graph)
    }

    public static func preflight(applicationURL: URL) throws -> [VSKCompatibilityIssue] {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        var issues = issues(for: graph)
        if !VSKSimulatorSupport.isVisionOSSimulator(graph) && graph.packageKind != .simulatorApplication {
            let workspaceRoot = applicationURL.deletingLastPathComponent()
            issues += VSKSpatialResourceValidator.issues(for: graph, workspaceRoot: workspaceRoot)
            issues += VSKSceneMetadataValidator.issues(for: graph)
        }
        return issues
    }

    public static func sign(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: VSKZsignOptions = .init(),
        signer: USKZsignSigner = .shared
    ) throws -> VSKZsignOutcome {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        let issues = issues(for: graph)
        let errors = issues.filter { $0.severity == "error" }
        guard errors.isEmpty else {
            throw USKError(
                .incorrectExecutablePlatform,
                errors.map(\.message).joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Sign visionOS package with Zsign"
            )
        }
        let result = try signer.sign(
            applicationURL: applicationURL,
            credential: credential,
            options: options
        )
        return VSKZsignOutcome(result: result, issues: issues)
    }
}

extension VSKManager {
    /// Signs an extracted `.app` with Zsign. Pass a disposable copy of the app.
    public func signWithZsign(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: VSKZsignOptions = .init()
    ) throws -> VSKZsignOutcome {
        try VSKZsignEngine.sign(applicationURL: applicationURL, credential: credential, options: options)
    }
}
