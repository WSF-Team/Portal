import Foundation

// MARK: - Integrity validator

public enum USKIntegrityValidator {
    public struct Report: Sendable, Equatable {
        public let isValid: Bool
        public let bundleReports: [BundleReport]
    }

    public struct BundleReport: Sendable, Equatable {
        public let bundleIdentifier: String
        public let isAdHoc: Bool
        public let hasCMSSignature: Bool
        public let pageHashesValid: Bool
        public let resourceSealMatches: Bool?
        public let infoPlistMatches: Bool?
        public let error: String?
    }

    /// Verifies every executable in a signed package, plus the Info.plist and
    /// resource seal special slots.
    public static func validateSignedApplication(at applicationURL: URL) throws -> Report {
        let workspaceRoot = applicationURL.deletingLastPathComponent().deletingLastPathComponent()
        let graph = try USKBundleInspector.inspectPackage(at: workspaceRoot)
        var reports: [BundleReport] = []
        var allValid = true
        for node in graph.signingOrder() {
            guard let executableRel = node.executableRelativePath else { continue }
            let executableURL = workspaceRoot.appendingPathComponent(executableRel)
            let bundleURL = workspaceRoot.appendingPathComponent(node.relativePath)
            do {
                let validation = try USKSignatureValidator.validate(executable: executableURL, requireCMSSignature: false)
                let data = try Data(contentsOf: executableURL)
                let file = try USKMachOParser.parse(data: data, url: executableURL)
                guard let slice = file.slices.first, slice.hasCodeSignature else {
                    throw USKError(.signatureValidationFailure, "Signature missing.")
                }
                let sigStart = slice.sliceOffset + Int(slice.codeSignatureOffset)
                let sigEnd = sigStart + Int(slice.codeSignatureSize)
                let blob = data.subdata(in: sigStart..<sigEnd)
                let slots = USKCodeSignatureReader.readSpecialSlotHashes(blob)?.slotHashes ?? [:]
                let infoPlistURL = USKInfoPlistManager.url(in: bundleURL)
                var infoMatches: Bool?
                if let infoData = try? Data(contentsOf: infoPlistURL) {
                    infoMatches = slots[1] == USKHash.sha256(infoData)
                }
                let resourcesURL = bundleURL.appendingPathComponent("_CodeSignature/CodeResources")
                var resourceMatches: Bool?
                if let seal = try? Data(contentsOf: resourcesURL) {
                    resourceMatches = slots[3] == USKHash.sha256(seal)
                } else {
                    resourceMatches = slots[3] == nil
                }
                let valid = validation.pageHashesValid && infoMatches != false && resourceMatches != false
                if !valid { allValid = false }
                reports.append(BundleReport(
                    bundleIdentifier: node.bundleIdentifier ?? node.signingIdentifier,
                    isAdHoc: validation.isAdHoc,
                    hasCMSSignature: validation.hasCMSSignature,
                    pageHashesValid: validation.pageHashesValid,
                    resourceSealMatches: resourceMatches,
                    infoPlistMatches: infoMatches,
                    error: nil
                ))
            } catch {
                allValid = false
                reports.append(BundleReport(
                    bundleIdentifier: node.bundleIdentifier ?? node.signingIdentifier,
                    isAdHoc: false,
                    hasCMSSignature: false,
                    pageHashesValid: false,
                    resourceSealMatches: nil,
                    infoPlistMatches: nil,
                    error: error.localizedDescription
                ))
            }
        }
        return Report(isValid: allValid && !reports.isEmpty, bundleReports: reports)
    }
}
