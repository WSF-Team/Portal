import Foundation
import UniversalSigningKit
import Zsign

/// Serialized Swift wrapper around the Zsign C++ signing engine.
///
/// Zsign uses process-wide logging and mutates the bundle in place. Calls are
/// serialized on a private queue and the caller must pass a disposable copy of
/// the bundle when the original must be kept unchanged.
public final class USKZsignSigner: @unchecked Sendable {
    public static let shared = USKZsignSigner()

    private let queue = DispatchQueue(label: "com.Portal.USKZsignEngine.signer")

    public init() {}

    public func sign(
        applicationURL: URL,
        credential: USKZsignCredential = .adhoc,
        options: USKZsignOptions = .init()
    ) throws -> USKZsignResult {
        let appURL = applicationURL.standardizedFileURL
        return try queue.sync {
            try signSerialized(applicationURL: appURL, credential: credential, options: options)
        }
    }

    private func signSerialized(
        applicationURL: URL,
        credential: USKZsignCredential,
        options: USKZsignOptions
    ) throws -> USKZsignResult {
        let started = Date()
        let report = USKZsignPreflight.inspect(applicationURL: applicationURL, credential: credential, options: options)
        guard report.errors.isEmpty else {
            throw USKZsignError.preflightFailed(report.errors.map(\.message))
        }

        var provisionPath = ""
        var p12Path = ""
        var password = ""
        var entitlementsPath = ""
        switch credential.mode {
        case .adhoc:
            break
        case .pkcs12:
            guard let certificateURL = credential.certificateURL,
                  let profileURL = credential.provisioningProfileURL,
                  let secret = credential.password else {
                throw USKZsignError.invalidCredential("A PKCS#12 file, password and provisioning profile are required.")
            }
            p12Path = certificateURL.standardizedFileURL.path
            provisionPath = profileURL.standardizedFileURL.path
            password = secret
            entitlementsPath = credential.entitlementsURL?.standardizedFileURL.path ?? ""
        }

        let signed = Zsign.sign(
            appPath: applicationURL.path,
            provisionPath: provisionPath,
            p12Path: p12Path,
            p12Password: password,
            entitlementsPath: entitlementsPath,
            customIdentifier: options.bundleIdentifier ?? "",
            customName: options.displayName ?? "",
            customVersion: options.version ?? "",
            adhoc: credential.mode == .adhoc,
            removeProvision: options.removeProvision,
            // Zsign's ObjC++ wrapper calls completionHandler unconditionally.
            // Passing nil crashes with SIGSEGV after a successful signature.
            completion: { _ in }
        )
        guard signed else {
            throw USKZsignError.signingFailed(
                applicationURL.lastPathComponent,
                "Zsign returned a failure. Check that the certificate, password and provisioning profile match the bundle identifier."
            )
        }

        var notes: [String] = [
            "Signed locally with Zsign. Validate with Apple codesign on macOS before installing on a physical device."
        ]
        if credential.mode == .adhoc {
            notes.append("Ad-hoc signatures do not authorize installation on a physical device.")
        } else if let profile = credential.provisioningProfileURL {
            notes.append("Embedded provisioning profile: \(profile.lastPathComponent).")
        }
        if credential.mode == .pkcs12 {
            notes.append("One provisioning profile was applied to the whole bundle tree. Nested bundles that need a different profile require a separate signing plan.")
        }
        if options.bundleIdentifier != nil {
            notes.append("Zsign rewrote the bundle identifier. Update the provisioning profile before device installation.")
        }
        if options.removeProvision {
            notes.append("Embedded provisioning profiles were removed from the signed bundle.")
        }

        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        let info = try? USKZsignInfoPlist.load(appURL: applicationURL)
        let bundleIdentifier = info?["CFBundleIdentifier"] as? String
        return USKZsignResult(
            applicationURL: applicationURL,
            bundleIdentifier: bundleIdentifier,
            isAdHoc: credential.mode == .adhoc,
            durationMilliseconds: elapsed,
            notes: notes
        )
    }
}
