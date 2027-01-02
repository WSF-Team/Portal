import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - View model

/// Host-supplied handler that serves a signed IPA through the host's OTA
/// server and returns the `itms-services` link (or opens it itself).
public typealias USKOTAInstallHandler = @MainActor @Sendable (USKSigningResult, URL) async throws -> String

@MainActor
public final class USKViewModel: ObservableObject {
    /// Optional host hook used by the install flow for `wsk.ota` results.
    public var otaInstallHandler: USKOTAInstallHandler?
    @Published public var installationLink: String?
    public let manager: USKManager

    @Published public var imported: USKImportedPackage?
    @Published public var signingResult: USKSigningResult?
    @Published public var installationResult: USKInstallationResult?
    @Published public var library: [USKLibraryEntry] = []
    @Published public var certificates: [USKCertificateSummary] = []
    @Published public var profileSummaries: [USKProvisioningSummary] = []
    @Published public var devices: [USKDeviceDescriptor] = []
    @Published public var selectedCertificateID: String?
    @Published public var selectedProfileUUIDs: Set<String> = []
    @Published public var selectedProviderID: String?
    @Published public var watchDeviceID: String = ""
    @Published public var iphoneDeviceID: String = ""
    @Published public var bundleIdentifierOverride: String = ""
    @Published public var displayNameOverride: String = ""
    @Published public var preserveOriginalMetadata: Bool = true
    @Published public var certificatePassword: String = ""
    @Published public var progress: Double = 0
    @Published public var status: String = "Ready"
    @Published public var isBusy: Bool = false
    @Published public var errorMessage: String?
    @Published public var exportedIPA: URL?
    @Published public var compatibility: USKCompatibilityReport?

    public init(manager: USKManager = USKManager()) {
        self.manager = manager
        self.library = manager.library.entries()
        self.certificates = manager.certificateManager.store.summaries()
        self.profileSummaries = manager.provisioningManager.summaries()
    }

    public func refresh() async {
        library = manager.library.entries()
        certificates = manager.certificateManager.store.summaries()
        profileSummaries = manager.provisioningManager.summaries()
        devices = await manager.deviceManager.discoverDevices()
    }

    public func importPackage(url: URL) async {
        await run {
            let package = try await self.manager.importPackage(at: url)
            self.imported = package
            self.signingResult = nil
            self.installationResult = nil
            self.bundleIdentifierOverride = package.metadata.bundleIdentifier ?? ""
            self.displayNameOverride = package.metadata.name
            self.compatibility = USKDeviceCompatibilityEngine.evaluate(
                device: self.devices.first(where: \.isWatch),
                metadata: package.metadata
            )
            let entry = USKLibraryEntry(
                name: package.metadata.name,
                bundleIdentifier: package.metadata.bundleIdentifier,
                version: package.metadata.version,
                packageKind: package.metadata.packageKind,
                originalPackageReference: url.path,
                iconPath: package.metadata.iconPath,
                status: .imported,
                watchBundleIdentifier: package.metadata.watchBundleIdentifier
            )
            self.manager.library.upsert(entry)
            self.library = self.manager.library.entries()
        }
    }

    public func importCertificate(data: Data, fileName: String) async {
        await run {
            let summary = try self.manager.certificateManager.importIdentity(data: data, password: self.certificatePassword, fileName: fileName)
            self.selectedCertificateID = summary.id
            self.certificates = self.manager.certificateManager.store.summaries()
            self.certificatePassword = ""
        }
    }

    public func importProfile(data: Data) async {
        await run {
            let profile = try self.manager.provisioningManager.importProfile(data: data)
            self.selectedProfileUUIDs.insert(profile.uuid)
            self.profileSummaries = self.manager.provisioningManager.summaries()
        }
    }

    public func sign() async {
        guard let package = imported else { return }
        await run {
            let configuration = USKSigningConfiguration(
                bundleIdentifier: self.bundleIdentifierOverride.isEmpty ? nil : self.bundleIdentifierOverride,
                displayName: self.displayNameOverride.isEmpty ? nil : self.displayNameOverride,
                preserveOriginalMetadata: self.preserveOriginalMetadata,
                iphoneDeviceID: self.iphoneDeviceID.isEmpty ? nil : self.iphoneDeviceID,
                watchDeviceID: self.watchDeviceID.isEmpty ? nil : self.watchDeviceID
            )
            let profiles = self.selectedProfileUUIDs.isEmpty ? nil : Array(self.selectedProfileUUIDs)
            let reporter = USKProgressReporter { [weak self] progress, stage in
                Task { @MainActor in
                    self?.progress = progress
                    self?.status = stage
                }
            }
            let result = try await self.manager.sign(
                package: package,
                certificateID: self.selectedCertificateID,
                profileUUIDs: profiles,
                configuration: configuration,
                progress: reporter
            )
            self.signingResult = result
            let matchingProfile = self.manager.provisioningManager.profiles().first { profile in
                result.bundles.contains { $0.profileUUID == profile.uuid }
            }
            self.updateLibrary(bundleIdentifier: package.metadata.bundleIdentifier) { entry in
                entry.status = .signed
                entry.signingDate = Date()
                entry.signingIdentityReference = self.selectedCertificateID
                entry.provisioningExpirationDate = matchingProfile?.expirationDate
                entry.signedPackageReference = result.signedApplicationURL.path
                entry.signingDiagnostics = result.warnings
                entry.name = self.displayNameOverride.isEmpty ? entry.name : self.displayNameOverride
                entry.bundleIdentifier = result.rootBundleIdentifier
            }
        }
    }

    public func exportIPA() async {
        guard let result = signingResult else { return }
        await run {
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("UniversalSigningKit_\(UUID().uuidString).ipa")
            _ = try await self.manager.export(result: result, format: .ipa, to: destination)
            self.exportedIPA = destination
            self.updateLibrary(bundleIdentifier: result.rootBundleIdentifier) { entry in
                entry.status = .exported
                entry.exportedPackageReference = destination.path
            }
        }
    }

    public func install() async {
        guard let result = signingResult else { return }
        await run {
            let request = self.manager.installationCoordinator.prepareRequest(
                result: result,
                exportedIPA: self.exportedIPA,
                deviceID: self.iphoneDeviceID.isEmpty ? nil : self.iphoneDeviceID
            )
            let installation = try await self.manager.installationCoordinator.install(
                request: request,
                providerID: self.selectedProviderID
            )
            self.installationResult = installation
            // For the OTA provider, let the host serve the manifest through its
            // own server and open the itms-services link when a hook is set.
            if installation.providerID == "wsk.ota", installation.manifest != nil,
               let handler = self.otaInstallHandler, let ipa = self.exportedIPA {
                self.installationLink = try await handler(result, ipa)
            } else {
                self.installationLink = nil
            }
            let status: USKApplicationLibraryStatus
            switch installation.outcome {
            case .watchInstalledVerified: status = .installed
            case .failed: status = .failed
            default: status = .installationUnverified
            }
            self.updateLibrary(bundleIdentifier: result.rootBundleIdentifier) { entry in
                entry.installationAttempts += 1
                entry.lastInstallationOutcome = installation.outcome
                // Only a verified watch installation counts as installed;
                // an iOS companion install alone stays unverified.
                entry.status = status
            }
        }
    }

    /// Applies a change to all library entries for a bundle identifier and
    /// refreshes the published list.
    private func updateLibrary(bundleIdentifier: String?, _ mutate: (inout USKLibraryEntry) -> Void) {
        manager.library.entries()
            .filter { $0.bundleIdentifier == bundleIdentifier }
            .forEach { entry in
                manager.library.update(id: entry.id, mutate)
            }
        library = manager.library.entries()
    }

    private func run(_ operation: @escaping () async throws -> Void) async {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            try await operation()
        } catch let error as USKError {
            errorMessage = error.sanitizedReport
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

