import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Views

public struct USKMainView: View {
    @StateObject private var model: USKViewModel
    @State private var showImporter = false
    @State private var showSettings = false

    @MainActor
    public init(model: USKViewModel? = nil, otaInstallHandler: USKOTAInstallHandler? = nil) {
        let resolved = model ?? USKViewModel()
        resolved.otaInstallHandler = otaInstallHandler
        _model = StateObject(wrappedValue: resolved)
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("Apple Watch Sideloading") {
                    Text("Sign watchOS applications with your own certificate and provisioning profiles. Portal never creates certificates and never sends your signing assets to a server.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        showImporter = true
                    } label: {
                        Label("Import Watch Application", systemImage: "square.and.arrow.down")
                    }
                }

                if let package = model.imported {
                    Section("Imported Package") {
                        NavigationLink {
                            USKApplicationDetailsView(model: model, package: package)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(package.metadata.name).font(.headline)
                                Text(package.metadata.bundleIdentifier ?? "Unknown bundle")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(package.metadata.packageKind.displayName)
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section("Signing") {
                        USKCertificateSelectionView(model: model)
                        USKProvisioningSelectionView(model: model)
                        USKSigningConfigurationView(model: model)
                        Button {
                            Task { await model.sign() }
                        } label: {
                            Label("Sign Application", systemImage: "signature")
                        }
                        .disabled(model.isBusy)
                    }
                    if let report = model.compatibility {
                        Section("Compatibility") {
                            USKCompatibilityView(report: report)
                        }
                    }
                    if model.isBusy || model.signingResult != nil {
                        Section("Progress") {
                            USKSigningProgressView(model: model)
                        }
                    }
                    if let result = model.signingResult {
                        Section("Signed Result") {
                            ForEach(result.bundles, id: \.identifier) { bundle in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(bundle.bundleIdentifier).font(.subheadline)
                                    Text("\(bundle.kind.rawValue) • \(bundle.isAdHoc ? "ad-hoc" : "CMS signed") • \(bundle.cdHash.prefix(16))…")
                                        .font(.caption2).foregroundStyle(.secondary)
                                    if bundle.removedEntitlements.isEmpty == false {
                                        Text("Removed entitlements: \(bundle.removedEntitlements.joined(separator: ", "))")
                                            .font(.caption2).foregroundStyle(.orange)
                                    }
                                }
                            }
                            ForEach(result.warnings, id: \.self) { warning in
                                Text(warning).font(.caption).foregroundStyle(.secondary)
                            }
                            Button {
                                Task { await model.exportIPA() }
                            } label: {
                                Label("Export Signed IPA", systemImage: "square.and.arrow.up")
                            }
                            .disabled(model.isBusy)
                            if model.exportedIPA != nil {
                                NavigationLink("Installation") {
                                    USKInstallationView(model: model)
                                }
                            }
                        }
                    }
                }

                if let error = model.errorMessage {
                    Section("Error") {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }

                Section("Library") {
                    NavigationLink {
                        USKApplicationLibraryView(model: model)
                    } label: {
                        Label("Application Library (\(model.library.count))", systemImage: "square.grid.2x2")
                    }
                }
                Section("Diagnostics") {
                    NavigationLink {
                        USKDiagnosticsView(model: model)
                    } label: {
                        Label("Diagnostics", systemImage: "stethoscope")
                    }
                    Button {
                        showSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
            .navigationTitle("Watch Sideloading")
            .sheet(isPresented: $showImporter) {
                USKSidebarFileImporter(allowedExtensions: ["ipa", "app", "zip"]) { url in
                    Task { await model.importPackage(url: url) }
                }
            }
            .sheet(isPresented: $showSettings) {
                USKSmokeSettingsView(model: model)
            }
            .task {
                await model.refresh()
            }
        }
    }
}

public struct USKApplicationImportView: View {
    @ObservedObject public var model: USKViewModel
    @State private var showImporter = false

    public init(model: USKViewModel) { self.model = model }

    public var body: some View {
        Form {
            Section {
                Button("Choose .ipa, .app, .xcarchive or .zip") { showImporter = true }
            } footer: {
                Text("Xcode archives can be imported as a directory. The package contents are inspected before signing.")
            }
        }
        .sheet(isPresented: $showImporter) {
            USKSidebarFileImporter(allowedExtensions: ["ipa", "app", "xcarchive", "zip"]) { url in
                Task { await model.importPackage(url: url) }
            }
        }
    }
}

public struct USKApplicationDetailsView: View {
    @ObservedObject public var model: USKViewModel
    public let package: USKImportedPackage

    public init(model: USKViewModel, package: USKImportedPackage) { self.model = model; self.package = package }

    public var body: some View {
        Form {
            Section("Metadata") {
                row("Name", package.metadata.name)
                row("Bundle Identifier", package.metadata.bundleIdentifier ?? "Unknown")
                row("Version", package.metadata.version ?? "Unknown")
                row("Build", package.metadata.buildVersion ?? "Unknown")
                row("Kind", package.metadata.packageKind.displayName)
                row("Minimum iOS/watchOS", package.metadata.minimumOSVersion ?? package.metadata.watchMinimumOSVersion ?? "Unknown")
                row("Architectures", package.metadata.architectures.joined(separator: ", "))
                row("Watch bundle", package.metadata.watchBundleIdentifier ?? "None")
                row("Watch architectures", package.metadata.watchArchitectures.joined(separator: ", "))
                row("Existing signing", package.metadata.existingSigningStatus)
                row("Needs companion app", package.metadata.requiresCompanionApplication ? "Yes" : "No")
            }
            Section("Embedded Frameworks") {
                if package.metadata.embeddedFrameworks.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                } else {
                    ForEach(package.metadata.embeddedFrameworks, id: \.self) { Text($0) }
                }
            }
            Section("Embedded Extensions") {
                if package.metadata.embeddedExtensions.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                } else {
                    ForEach(package.metadata.embeddedExtensions, id: \.self) { Text($0) }
                }
            }
            if !package.graph.issues.isEmpty {
                Section("Warnings") {
                    ForEach(package.graph.issues, id: \.self) { Text($0).foregroundStyle(.orange) }
                }
            }
        }
        .navigationTitle("Application Details")
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
    }
}

public struct USKCertificateSelectionView: View {
    @ObservedObject public var model: USKViewModel
    @State private var showCertificateImporter = false
    @State private var showPasswordSheet = false

    public init(model: USKViewModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Signing Identity").font(.headline)
            if model.certificates.isEmpty {
                Text("No certificate imported. Import your own .p12 file.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Certificate", selection: $model.selectedCertificateID) {
                Text("Ad-hoc (no profile)").tag(String?.none)
                ForEach(model.certificates) { certificate in
                    Text("\(certificate.commonName) (\(certificate.teamIdentifier ?? "no team"))")
                        .tag(String?.some(certificate.id))
                }
            }
            Button("Import .p12 Certificate…") {
                showPasswordSheet = true
            }
            if showPasswordSheet {
                VStack(alignment: .leading, spacing: 6) {
                    SecureField("Certificate password", text: $model.certificatePassword)
                    Button("Choose .p12 file") { showCertificateImporter = true }
                }
            }
        }
        .sheet(isPresented: $showCertificateImporter) {
            USKSidebarFileImporter(allowedExtensions: ["p12", "pfx"]) { url in
                let data = (try? Data(contentsOf: url)) ?? Data()
                Task { await model.importCertificate(data: data, fileName: url.lastPathComponent) }
            }
        }
    }
}

public struct USKProvisioningSelectionView: View {
    @ObservedObject public var model: USKViewModel
    @State private var showProfileImporter = false

    public init(model: USKViewModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Provisioning Profiles").font(.headline)
            if model.profileSummaries.isEmpty {
                Text("No provisioning profile imported. Import your own .mobileprovision files.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.profileSummaries) { profile in
                Toggle(isOn: Binding(
                    get: { model.selectedProfileUUIDs.contains(profile.uuid) },
                    set: { selected in
                        if selected { model.selectedProfileUUIDs.insert(profile.uuid) }
                        else { model.selectedProfileUUIDs.remove(profile.uuid) }
                    }
                )) {
                    VStack(alignment: .leading) {
                        Text(profile.name ?? profile.uuid).font(.subheadline)
                        Text("\(profile.applicationIdentifier ?? "Unknown App ID") • expires \(profile.expirationDate.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Button("Import .mobileprovision…") { showProfileImporter = true }
        }
        .sheet(isPresented: $showProfileImporter) {
            USKSidebarFileImporter(allowedExtensions: ["mobileprovision"]) { url in
                let data = (try? Data(contentsOf: url)) ?? Data()
                Task { await model.importProfile(data: data) }
            }
        }
    }
}

public struct USKDeviceSelectionView: View {
    @ObservedObject public var model: USKViewModel

    public init(model: USKViewModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Devices").font(.headline)
            ForEach(model.devices) { device in
                Text("\(device.name) • \(device.pairingState.rawValue)\(device.deviceIdentifier.map { " • \($0)" } ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("iPhone UDID (manual)", text: $model.iphoneDeviceID)
            TextField("Apple Watch UDID (manual)", text: $model.watchDeviceID)
            Text("iOS does not expose the paired Watch UDID to third-party apps. Enter it manually to check that your profile authorizes the watch.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

public struct USKCompatibilityView: View {
    public let report: USKCompatibilityReport

    public init(report: USKCompatibilityReport) { self.report = report }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(report.summary).font(.caption)
            ForEach(report.checks, id: \.title) { check in
                HStack(alignment: .top) {
                    Image(systemName: icon(for: check.status))
                        .foregroundStyle(color(for: check.status))
                    VStack(alignment: .leading) {
                        Text(check.title).font(.subheadline)
                        Text(check.detail).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            if !report.installationMethods.isEmpty {
                Text("Installation methods: \(report.installationMethods.joined(separator: ", "))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func icon(for status: USKCompatibilityCheck.Status) -> String {
        switch status {
        case .passed: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }

    private func color(for status: USKCompatibilityCheck.Status) -> Color {
        switch status {
        case .passed: return .green
        case .warning: return .orange
        case .failed: return .red
        case .unknown: return .secondary
        }
    }
}

public struct USKSigningConfigurationView: View {
    @ObservedObject public var model: USKViewModel

    public init(model: USKViewModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Signing Options").font(.headline)
            Toggle("Preserve original metadata", isOn: $model.preserveOriginalMetadata)
            if !model.preserveOriginalMetadata {
                TextField("Application display name", text: $model.displayNameOverride)
            }
            TextField("Bundle identifier", text: $model.bundleIdentifierOverride)
            Text("Changing the bundle identifier rewrites the watch app and extension identifiers to keep the companion relationship valid.")
                .font(.caption2).foregroundStyle(.secondary)
            USKDeviceSelectionView(model: model)
        }
    }
}

public struct USKSigningProgressView: View {
    @ObservedObject public var model: USKViewModel

    public init(model: USKViewModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: model.progress)
            Text(model.status).font(.caption).foregroundStyle(.secondary)
        }
    }
}

public struct USKInstallationView: View {
    @ObservedObject public var model: USKViewModel
    @State private var providers: [(id: String, name: String, capabilities: USKInstallationCapabilities)] = []

    public init(model: USKViewModel) { self.model = model }

    public var body: some View {
        Form {
            Section("Installation Method") {
                Picker("Provider", selection: $model.selectedProviderID) {
                    Text("Automatic").tag(String?.none)
                    ForEach(providers, id: \.id) { provider in
                        Text(provider.name).tag(String?.some(provider.id))
                    }
                }
                ForEach(providers, id: \.id) { provider in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.name).font(.subheadline)
                        Text(provider.capabilities.notes.joined(separator: " "))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button {
                    Task { await model.install() }
                } label: {
                    Label("Start Installation", systemImage: "arrow.down.circle")
                }
                .disabled(model.isBusy || model.signingResult == nil)
            }
            if model.isBusy {
                USKSigningProgressView(model: model)
            }
            if let result = model.installationResult {
                Section("Result") {
                    USKInstallationResultView(result: result)
                    if let link = model.installationLink {
                        Text("OTA link: \(link)").font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("Installation")
        .onAppear {
            providers = model.manager.installationCoordinator.installationManager.capabilitiesByProvider()
        }
    }
}

public struct USKInstallationProgressView: View {
    @ObservedObject public var model: USKViewModel
    public init(model: USKViewModel) { self.model = model }
    public var body: some View { USKSigningProgressView(model: model) }
}

public struct USKInstallationResultView: View {
    public let result: USKInstallationResult

    public init(result: USKInstallationResult) { self.result = result }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(result.message).font(.subheadline)
            Text("Outcome: \(result.outcome.rawValue)").font(.caption).foregroundStyle(.secondary)
            Text(result.isWatchInstallationVerified ? "Watch installation verified" : "Watch installation is not verified by Portal")
                .font(.caption)
                .foregroundStyle(result.isWatchInstallationVerified ? .green : .orange)
            ForEach(result.diagnostics, id: \.self) { line in
                Text(line).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

