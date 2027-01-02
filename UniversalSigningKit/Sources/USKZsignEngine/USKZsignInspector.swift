import Foundation
import UniversalSigningKit
import Zsign

public struct USKZsignExecutableInspection: Codable, Sendable, Equatable {
    public let executableURL: URL
    public let hasEmbeddedSignature: Bool
    public let dylibs: [String]

    public init(executableURL: URL, hasEmbeddedSignature: Bool, dylibs: [String]) {
        self.executableURL = executableURL
        self.hasEmbeddedSignature = hasEmbeddedSignature
        self.dylibs = dylibs
    }
}

/// Thin, testable wrappers around Zsign's Mach-O helpers.
public enum USKZsignInspector {
    public static func mainExecutableURL(appURL: URL) throws -> URL {
        let info = try USKZsignInfoPlist.load(appURL: appURL)
        guard let name = info["CFBundleExecutable"] as? String, !name.isEmpty else {
            throw USKError(.invalidApplicationStructure, "Info.plist has no CFBundleExecutable.", affectedBundle: info["CFBundleIdentifier"] as? String, failedOperation: "Locate executable")
        }
        let url = appURL.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw USKError(.invalidApplicationStructure, "The main executable is missing.", affectedBundle: info["CFBundleIdentifier"] as? String, failedOperation: "Locate executable")
        }
        return url
    }

    /// Reports whether the main executable has an embedded code-signature load
    /// command. This is a structural check: it does not verify the CMS
    /// signature or the certificate chain. Use Apple `codesign --verify` on
    /// macOS when cryptographic verification is needed.
    ///
    /// It deliberately does not call Zsign's `CheckIfSigned`: that C++ helper
    /// segfaulted on a Zsign-signed universal macOS binary during testing.
    public static func hasEmbeddedSignature(appURL: URL) throws -> Bool {
        let executable = try mainExecutableURL(appURL: appURL)
        let inspection = try USKMachOInspector.inspect(url: executable)
        return inspection.hasCodeSignature
    }

    public static func inspect(appURL: URL) throws -> USKZsignExecutableInspection {
        let executable = try mainExecutableURL(appURL: appURL)
        let inspection = try USKMachOInspector.inspect(url: executable)
        return USKZsignExecutableInspection(
            executableURL: executable,
            hasEmbeddedSignature: inspection.hasCodeSignature,
            dylibs: Zsign.listDylibs(appExecutable: executable.path)
        )
    }

    @discardableResult
    public static func injectDylib(_ dylibPath: String, intoAppAt appURL: URL, weak: Bool = true) throws -> Bool {
        let executable = try mainExecutableURL(appURL: appURL)
        return Zsign.injectDyLib(appExecutable: executable.path, with: dylibPath, weak: weak)
    }

    @discardableResult
    public static func removeDylibs(_ dylibs: [String], fromAppAt appURL: URL) throws -> Bool {
        let executable = try mainExecutableURL(appURL: appURL)
        return Zsign.removeDylibs(appExecutable: executable.path, using: dylibs)
    }

    @discardableResult
    public static func changeDylibPath(from old: String, to new: String, inAppAt appURL: URL) throws -> Bool {
        let executable = try mainExecutableURL(appURL: appURL)
        return Zsign.changeDylibPath(appExecutable: executable.path, for: old, with: new)
    }
}
