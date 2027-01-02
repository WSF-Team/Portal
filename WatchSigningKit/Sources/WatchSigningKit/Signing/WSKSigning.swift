import Foundation
import Security

// MARK: - Recursive signer

public final class WSKRecursiveSigner: @unchecked Sendable {
    public init() {}

    /// Signs one bundle and every nested executable inside it, following the
    /// bundle graph (nested first).
    public func sign(
        bundleGraph: WSKBundleGraph,
        workspaceRoot: URL,
        configuration: WSKSigningConfiguration,
        certificate: WSKCertificateIdentity?,
        profiles: [WSKProvisioningProfile],
        progress: WSKProgressReporter? = nil
    ) async throws -> WSKSigningResult {
        let plan = WSKSigningPlanBuilder.makePlan(graph: bundleGraph, configuration: configuration)
        return try await execute(
            graph: bundleGraph,
            plan: plan,
            workspaceRoot: workspaceRoot,
            configuration: configuration,
            certificate: certificate,
            profiles: profiles,
            progress: progress
        )
    }

    func execute(
        graph: WSKBundleGraph,
        plan: WSKSigningPlan,
        workspaceRoot: URL,
        configuration: WSKSigningConfiguration,
        certificate: WSKCertificateIdentity?,
        profiles: [WSKProvisioningProfile],
        progress: WSKProgressReporter?
    ) async throws -> WSKSigningResult {
        let total = max(1, plan.steps.count)
        var summaries: [WSKBundleSigningSummary] = []
        var globalWarnings: [String] = []
        let fm = FileManager.default

        for (index, step) in plan.steps.enumerated() {
            try Task.checkCancellation()
            progress?.report(Double(index) / Double(total), "Signing \(step.bundleIdentifier)")
            guard let node = graph.nodes[step.nodeID],
                  let executableRelative = node.executableRelativePath else {
                throw WSKError(.invalidApplicationStructure, "Signing plan references a missing executable.", affectedBundle: step.bundleIdentifier, failedOperation: "Sign bundle")
            }
            let bundleURL = workspaceRoot.appendingPathComponent(node.relativePath)
            let executableURL = workspaceRoot.appendingPathComponent(executableRelative)
            guard fm.fileExists(atPath: executableURL.path) else {
                throw WSKError(.invalidApplicationStructure, "The bundle executable is missing.", diagnosticDetail: executableRelative, affectedBundle: step.bundleIdentifier, failedOperation: "Sign bundle")
            }

            var matchedProfile: WSKProfileMatch?
            if step.requiresProvisioningProfile, let certificate {
                guard !profiles.isEmpty else {
                    throw WSKError(
                        .invalidProvisioningProfile,
                        "No provisioning profile was supplied for \(step.bundleIdentifier).",
                        affectedBundle: step.bundleIdentifier,
                        failedOperation: "Resolve provisioning profile",
                        recoverySuggestion: "Import your own development or ad hoc provisioning profile."
                    )
                }
                let match = try WSKProfileMatchingEngine.match(
                    bundleIdentifier: step.bundleIdentifier,
                    platform: step.profilePlatform,
                    certificate: certificate,
                    profiles: profiles,
                    requiredDeviceIDs: step.requiredDeviceIDs,
                    date: configuration.signDate
                )
                try WSKCertificateValidator.validate(certificate, date: configuration.signDate, teamIdentifier: certificate.summary.teamIdentifier, profile: match.profile)
                matchedProfile = match
            } else if step.requiresProvisioningProfile && certificate == nil {
                globalWarnings.append("\(step.bundleIdentifier) is signed ad-hoc without a provisioning profile.")
            }

            let existingEntitlementsXML = WSKEmbeddedEntitlementsReader.readXML(from: executableURL)
            let existingEntitlements: WSKEntitlementDictionary? = existingEntitlementsXML.flatMap {
                try? WSKEntitlementParser.parse(plistData: $0)
            }

            var finalEntitlements: WSKEntitlementDictionary
            var removed: [String] = []
            var authorizedList: [String] = []
            var warnings: [String] = []
            var entitlementsBlob: Data?

            if let certificate, let matchedProfile {
                let teamID = certificate.summary.teamIdentifier ?? matchedProfile.profile.teamIdentifiers.first ?? ""
                let requested = existingEntitlements ?? matchedProfile.profile.entitlements
                let resolution = try WSKEntitlementResolver.resolve(
                    bundleIdentifier: node.bundleIdentifier ?? node.signingIdentifier,
                    teamIdentifier: teamID,
                    profile: matchedProfile.profile,
                    requested: requested
                )
                finalEntitlements = resolution.finalEntitlements
                removed = resolution.removed
                authorizedList = resolution.authorized
                warnings.append(contentsOf: resolution.warnings)
                let capabilityEngine = WSKCapabilityCompatibilityEngine()
                for issue in capabilityEngine.issues(resolution: resolution) {
                    warnings.append("\(issue.key): \(issue.explanation)")
                }
                if let xml = try? WSKEntitlementParser.plistData(from: finalEntitlements) {
                    entitlementsBlob = xml
                }
                // Embed the user's provisioning profile unchanged.
                let embeddedProvisionURL = bundleURL.appendingPathComponent("embedded.mobileprovision")
                try matchedProfile.profile.rawData.write(to: embeddedProvisionURL, options: .atomic)
            } else {
                finalEntitlements = existingEntitlements ?? [:]
                authorizedList = finalEntitlements.keys.sorted()
                if let xml = existingEntitlementsXML {
                    entitlementsBlob = xml
                }
            }

            // Prepare code signature directory and resource seal.
            let codeSignatureDir = bundleURL.appendingPathComponent("_CodeSignature")
            if fm.fileExists(atPath: codeSignatureDir.path) {
                try fm.removeItem(at: codeSignatureDir)
            }
            let seal = try WSKResourceSealManager.writeSeal(bundleURL: bundleURL, executableRelativePath: executableRelative)
            let infoPlistURL = WSKInfoPlistManager.url(in: bundleURL)
            let infoPlistHash = (try? Data(contentsOf: infoPlistURL)).map { WSKHash.sha256($0) }
            let resourceHash = seal.map { WSKHash.sha256($0) }

            let identifier = node.bundleIdentifier ?? node.signingIdentifier
            let signer = certificate.map { WSKCMSSigner(identity: $0) }
            let options = WSKSignatureOptions(
                identifier: identifier,
                teamIdentifier: certificate?.summary.teamIdentifier ?? matchedProfile?.profile.teamIdentifiers.first,
                flags: certificate == nil ? WSKCodeSignatureConstants.adHocFlag : 0,
                entitlementsXML: entitlementsBlob,
                infoPlistHash: infoPlistHash,
                resourceDirectoryHash: resourceHash,
                signer: signer
            )
            _ = try WSKCodeSignatureWriter.sign(fileAt: executableURL, options: options)

            // Validate the written signature and sealed special slots.
            let validation = try WSKSignatureValidator.validate(executable: executableURL, requireCMSSignature: certificate != nil)
            try validateSpecialSlots(
                executableURL: executableURL,
                infoPlistHash: infoPlistHash,
                resourceHash: resourceHash,
                entitlementsBlob: entitlementsBlob
            )
            if !validation.signatureValid {
                throw WSKError(.signatureValidationFailure, "The written signature did not validate.", affectedBundle: identifier, failedOperation: "Validate signature")
            }

            summaries.append(WSKBundleSigningSummary(
                bundleIdentifier: identifier,
                kind: node.kind,
                relativePath: node.relativePath,
                identifier: validation.identifier,
                cdHash: validation.cdHash,
                isAdHoc: validation.isAdHoc,
                hasCMSSignature: validation.hasCMSSignature,
                profileUUID: matchedProfile?.profile.uuid,
                profileName: matchedProfile?.profile.name,
                authorizedEntitlements: authorizedList,
                removedEntitlements: removed,
                warnings: warnings
            ))
            progress?.report(Double(index + 1) / Double(total), "Signed \(identifier)")
        }

        guard let root = graph.nodes[graph.rootID] else {
            throw WSKError(.invalidApplicationStructure, "The root application is missing.")
        }
        let appURL = workspaceRoot.appendingPathComponent(root.relativePath)
        let rootSummary = summaries.last
        return WSKSigningResult(
            rootBundleIdentifier: root.bundleIdentifier ?? root.signingIdentifier,
            packageKind: graph.packageKind,
            signedApplicationURL: appURL,
            bundles: summaries,
            warnings: globalWarnings + plan.notes + summaries.flatMap(\.warnings),
            plan: plan,
            completedAt: Date()
        )
    }

    private func validateSpecialSlots(
        executableURL: URL,
        infoPlistHash: Data?,
        resourceHash: Data?,
        entitlementsBlob: Data?
    ) throws {
        let data = try Data(contentsOf: executableURL)
        guard let file = try? WSKMachOParser.parse(data: data, url: executableURL),
              !file.slices.isEmpty else {
            throw WSKError(.signatureValidationFailure, "Signature missing after writing.")
        }
        for slice in file.slices {
            guard slice.hasCodeSignature else {
                throw WSKError(.signatureValidationFailure, "Signature missing after writing.")
            }
            let start = slice.sliceOffset + Int(slice.codeSignatureOffset)
            let end = start + Int(slice.codeSignatureSize)
            guard start >= 0, end <= data.count else {
                throw WSKError(.signatureValidationFailure, "Signature region out of range.")
            }
            let blob = data.subdata(in: start..<end)
            let sliceData = data.subdata(in: slice.sliceOffset..<(slice.sliceOffset + slice.codeLimitOrSliceSize))
            let cdInfo = try WSKCodeSignatureReader.parseSuperBlob(blob).codeDirectory
            let codeLimit = Int(cdInfo.codeLimit)
            guard codeLimit <= sliceData.count else {
                throw WSKError(.signatureValidationFailure, "Code limit exceeds the slice.")
            }
            let sliceForHashing = sliceData.subdata(in: 0..<codeLimit)
            _ = try WSKSignatureValidator.validateSignatureBlob(
                blob,
                sliceData: sliceForHashing,
                infoPlistHash: infoPlistHash,
                entitlementsBlob: entitlementsBlob,
                resourceDirectoryHash: resourceHash
            )
        }
    }
}

private extension WSKMachOSlice {
    var codeLimitOrSliceSize: Int {
        hasCodeSignature ? Int(codeSignatureOffset) : sliceSize
    }
}

// MARK: - Signing engine

public final class WSKSigningEngine: @unchecked Sendable {
    private let signer = WSKRecursiveSigner()

    public init() {}

    /// Signs an imported package workspace. Re-inspects the package after any
    /// metadata rewrite, builds the dependency graph and signs nested
    /// executables before their containing bundles.
    public func sign(
        workspaceRoot: URL,
        configuration: WSKSigningConfiguration = WSKSigningConfiguration(),
        certificate: WSKCertificateIdentity? = nil,
        profiles: [WSKProvisioningProfile] = [],
        progress: WSKProgressReporter? = nil
    ) async throws -> WSKSigningResult {
        progress?.report(0.02, "Validating package")
        try Task.checkCancellation()

        var graph = try WSKBundleInspector.inspectPackage(at: workspaceRoot)
        guard let root = graph.nodes[graph.rootID] else {
            throw WSKError(.invalidApplicationStructure, "No root application found.")
        }
        guard graph.packageKind != .simulatorApplication, graph.packageKind != .unsupported, graph.packageKind != .invalid else {
            throw WSKError(
                .unsupportedFeature,
                "This package type cannot be signed: \(graph.packageKind.displayName).",
                affectedBundle: root.bundleIdentifier,
                failedOperation: "Sign package"
            )
        }
        guard graph.nodes.values.contains(where: { $0.kind == .watchApplication || $0.kind == .watchKitApplication }) else {
            throw WSKError(.invalidApplicationStructure, "The package contains no watchOS application.", affectedBundle: root.bundleIdentifier, failedOperation: "Sign package")
        }
        if let override = configuration.bundleIdentifier, !override.isEmpty, override != root.bundleIdentifier {
            // Rewrite on disk, then re-inspect so the graph reflects the new IDs.
            _ = try WSKBundleIDManager.rewriteBundleIdentifiers(workspaceRoot: workspaceRoot, graph: graph, newRootIdentifier: override)
            graph = try WSKBundleInspector.inspectPackage(at: workspaceRoot)
        }
        if !configuration.preserveOriginalMetadata, let displayName = configuration.displayName, !displayName.isEmpty, let refreshedRoot = graph.nodes[graph.rootID] {
            let appURL = workspaceRoot.appendingPathComponent(refreshedRoot.relativePath)
            try WSKApplicationMetadataEditor.setDisplayName(displayName, bundleURL: appURL)
        }
        let plan = WSKSigningPlanBuilder.makePlan(graph: graph, configuration: configuration)
        let result = try await signer.execute(
            graph: graph,
            plan: plan,
            workspaceRoot: workspaceRoot,
            configuration: configuration,
            certificate: certificate,
            profiles: profiles,
            progress: progress
        )
        progress?.report(1.0, "Signing complete")
        return result
    }
}
