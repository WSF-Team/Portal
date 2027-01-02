import Foundation
import UniversalSigningKit
import USKZsignEngine

/// Options for the Zsign signing pass (shared type from `USKZsignEngine`).
public typealias WSKZsignOptions = USKZsignOptions

public struct WSKZsignOutcome: Sendable {
    public let result: USKZsignResult
    public let packageKind: USKPackageKind
    public let blockers: [String]
}

/// Zsign-backed signing engine for watchOS applications and iOS apps with an
/// embedded Watch app. Zsign modifies the bundle in place.
public enum WSKZsignEngine {
    public static func preflight(applicationURL: URL) throws -> [String] {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        return WSKDiagnostics.signingBlockers(for: graph)
    }

    public static func sign(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: WSKZsignOptions = .init(),
        signer: USKZsignSigner = .shared
    ) throws -> WSKZsignOutcome {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        let blockers = WSKDiagnostics.signingBlockers(for: graph)
        guard blockers.isEmpty else {
            throw USKError(
                .companionRelationshipMismatch,
                blockers.joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Sign watchOS package with Zsign"
            )
        }
        let result = try signer.sign(
            applicationURL: applicationURL,
            credential: credential,
            options: options
        )
        return WSKZsignOutcome(result: result, packageKind: graph.packageKind, blockers: blockers)
    }
}

extension WSKManager {
    /// Signs an extracted `.app` with Zsign. Pass a copy of the bundle.
    public func signWithZsign(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: WSKZsignOptions = .init()
    ) throws -> WSKZsignOutcome {
        try WSKZsignEngine.sign(applicationURL: applicationURL, credential: credential, options: options)
    }
}
