import Foundation
import UniversalSigningKit
import USKZsignEngine

/// Options for the Zsign signing pass (shared type from `USKZsignEngine`).
public typealias ISKZsignOptions = USKZsignOptions

public struct ISKZsignOutcome: Sendable {
    public let result: USKZsignResult
    public let packageKind: USKPackageKind
    public let issues: [ISKCompatibilityIssue]
}

/// Zsign-backed signing engine for iOS, iPadOS and embedded watchOS bundles.
/// The package is signed in place; pass a copy when the original must stay intact.
public enum ISKZsignEngine {
    public static func preflight(applicationURL: URL) throws -> [ISKCompatibilityIssue] {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        return ISKCompatibilityEngine.issues(for: graph)
    }

    public static func sign(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: ISKZsignOptions = .init(),
        signer: USKZsignSigner = .shared
    ) throws -> ISKZsignOutcome {
        let graph = try USKBundleInspector.inspectPackage(at: applicationURL)
        let issues = ISKCompatibilityEngine.issues(for: graph)
        let errors = issues.filter { $0.severity == "error" }
        guard errors.isEmpty else {
            throw USKError(
                .incorrectExecutablePlatform,
                errors.map(\.message).joined(separator: " "),
                affectedBundle: graph.rootBundleIdentifier,
                failedOperation: "Sign iOS package with Zsign"
            )
        }
        let result = try signer.sign(
            applicationURL: applicationURL,
            credential: credential,
            options: options
        )
        return ISKZsignOutcome(result: result, packageKind: graph.packageKind, issues: issues)
    }
}

extension ISKManager {
    /// Signs an extracted `.app` with Zsign. Use a disposable copy of the app.
    public func signWithZsign(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: ISKZsignOptions = .init()
    ) throws -> ISKZsignOutcome {
        try ISKZsignEngine.sign(applicationURL: applicationURL, credential: credential, options: options)
    }
}
