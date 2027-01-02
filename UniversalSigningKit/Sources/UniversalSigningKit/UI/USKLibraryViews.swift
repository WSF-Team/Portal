import Foundation
import SwiftUI
import UniformTypeIdentifiers

public struct USKApplicationLibraryView: View {
    @ObservedObject public var model: USKViewModel

    public init(model: USKViewModel) { self.model = model }

    public var body: some View {
        List {
            ForEach(model.library) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name).font(.headline)
                    Text(entry.bundleIdentifier ?? "Unknown bundle").font(.caption).foregroundStyle(.secondary)
                    Text("Status: \(entry.status.rawValue) • attempts: \(entry.installationAttempts)")
                        .font(.caption2).foregroundStyle(.secondary)
                    if let last = entry.lastInstallationOutcome {
                        Text("Last installation result: \(last.rawValue)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { offsets in
                for index in offsets {
                    model.manager.library.remove(id: model.library[index].id)
                }
                model.library = model.manager.library.entries()
            }
        }
        .navigationTitle("Application Library")
        .toolbar {
            Button("Refresh") { Task { await model.refresh() } }
        }
    }
}

public struct USKDiagnosticsView: View {
    @ObservedObject public var model: USKViewModel

    public init(model: USKViewModel) { self.model = model }

    public var body: some View {
        Form {
            Section("Capabilities") {
                ForEach(model.manager.capabilityRegistry.allCapabilities()) { capability in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(capability.name).font(.subheadline)
                        Text("\(capability.status.rawValue) • \(capability.platform)")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text(capability.detail).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Sanitized Report") {
                Text(model.manager.diagnostics.exportSanitizedReport().isEmpty ? "No diagnostics recorded." : model.manager.diagnostics.exportSanitizedReport())
                    .font(.caption2)
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("Diagnostics")
    }
}

public struct USKSettingView: View {
    @AppStorage(USKConfiguration.featureFlagKey) private var enabled = false

    public init() {}

    public var body: some View {
        Form {
            Section("Feature Flag") {
                Toggle("Enable Apple Watch Sideloading", isOn: $enabled)
            }
            Section("Notes") {
                Text("The feature flag defaults to off. Keep it off for production users until the computer-free installation gate is verified on hardware.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Security") {
                Text("Signing assets stay on this device. Certificate passwords are stored in the Keychain. Portal does not sell or create certificates.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Watch Sideloading Settings")
    }
}

public typealias USKSettingsView = USKSettingView

struct USKSmokeSettingsView: View {
    @ObservedObject var model: USKViewModel
    var body: some View { NavigationStack { USKSettingView() } }
}

// MARK: - Document picker

public struct USKSidebarFileImporter: View {
    public let allowedExtensions: [String]
    public let onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isPresented = true

    public init(allowedExtensions: [String], onPick: @escaping (URL) -> Void) {
        self.allowedExtensions = allowedExtensions
        self.onPick = onPick
    }

    public var body: some View {
        Color.clear
            .fileImporter(
                isPresented: $isPresented,
                allowedContentTypes: contentTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        let scoped = url.startAccessingSecurityScopedResource()
                        onPick(url)
                        if scoped { url.stopAccessingSecurityScopedResource() }
                    }
                case .failure:
                    break
                }
                dismiss()
            }
    }

    private var contentTypes: [UTType] {
        var types: [UTType] = [.data, .folder, .archive, .zip]
        for ext in allowedExtensions {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }
}
