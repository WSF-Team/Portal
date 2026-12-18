//
//  AppBackupsView.swift
//  Portal
//
//  Created by Codex on 12/18/25.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Zip

extension PortalAppBackup: Identifiable {
    public var id: String { path }
}

private struct BackupAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

private struct PendingRestore {
    let backup: PortalAppBackup
    let target: [String: Any]
}

struct AppBackupsView: View {
    @State private var backups: [PortalAppBackup] = []
    @State private var isLoading = false
    @State private var alert: BackupAlert?
    @State private var pendingRestore: PendingRestore?
    @State private var restoreTargetPickerBackup: PortalAppBackup?
    @State private var installedApps: [[String: Any]] = []
    @State private var isLoadingApps = false
    @State private var showCarrierPicker = false
    @State private var showBackupPicker = false
    @State private var carrierStatus = ""

    var body: some View {
        List {
            Section {
                Button {
                    showCarrierPicker = true
                } label: {
                    Label("Set Up App Data Access", systemImage: "folder.badge.gearshape")
                }
                Text(carrierStatus.isEmpty ? "Choose any folder under On My iPhone to enable backup access on iOS 18+. The folder itself is not read." : carrierStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    beginBackupPicker()
                } label: {
                    Label("Back Up Installed App", systemImage: "plus.circle")
                }
            } header: {
                Text("Access")
            }

            if isLoading {
                HStack {
                    ProgressView()
                    Text(.localized("Loading backups…"))
                }
            } else if backups.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "externaldrive.badge.questionmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No App Backups")
                        .font(.headline)
                    Text("Backups created for installed apps will appear here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
                .listRowBackground(Color.clear)
            } else {
                ForEach(backups, id: \.path) { backup in
                    backupRow(backup)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                delete(backup)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button {
                                export(backup)
                            } label: {
                                Label("Export", systemImage: "square.and.arrow.up")
                            }
                            Button {
                                beginRestore(backup)
                            } label: {
                                Label("Restore", systemImage: "arrow.uturn.backward")
                            }
                            Button(role: .destructive) {
                                delete(backup)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
        }
        .navigationTitle("App Backups")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            refreshCarrierStatus()
            await loadBackups()
        }
        .refreshable {
            refreshCarrierStatus()
            await loadBackups()
        }
        .sheet(isPresented: $showBackupPicker) {
            NavigationStack {
                InstalledAppsPickerView(apps: installedApps, isLoading: isLoadingApps, title: "Choose App to Back Up") { app in
                    showBackupPicker = false
                    backupApp(app)
                }
            }
        }
        .sheet(isPresented: $showCarrierPicker) {
            DocumentFolderPicker { url in
                let saved = wq_hotdog_set_carrier_url(url)
                refreshCarrierStatus()
                alert = BackupAlert(
                    title: saved ? "Access Configured" : "Access Setup Failed",
                    message: saved
                        ? "Portal can now use the saved FileProvider bookmark for app data access."
                        : "The selected item did not provide a FileProvider bookmark. Choose a folder under On My iPhone or another file provider."
                )
            }
        }
        .sheet(item: $restoreTargetPickerBackup) { backup in
            NavigationStack {
                InstalledAppsPickerView(apps: installedApps, isLoading: isLoadingApps, title: "Choose App to Restore") { app in
                    pendingRestore = PendingRestore(backup: backup, target: app)
                    restoreTargetPickerBackup = nil
                }
            }
        }
        .alert("Restore Backup?", isPresented: restoreConfirmationPresented) {
            Button("Cancel", role: .cancel) {
                pendingRestore = nil
            }
            Button("Restore", role: .destructive) {
                if let pending = pendingRestore {
                    performRestore(pending)
                }
                pendingRestore = nil
            }
        } message: {
            if let pending = pendingRestore {
                Text("This will replace the Documents and Library data of \(displayName(for: pending.target)) with this backup. A safety backup of the current data will be created first.")
            }
        }
        .alert(item: $alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message), dismissButton: .default(Text("OK")))
        }
    }

    private var restoreConfirmationPresented: Binding<Bool> {
        Binding(
            get: { pendingRestore != nil },
            set: { if !$0 { pendingRestore = nil } }
        )
    }

    private func backupRow(_ backup: PortalAppBackup) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(backup.name ?? backup.bundleID)
                        .font(.body.weight(.medium))
                    Text(backup.bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(formattedSize(backup))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if let version = backup.version, !version.isEmpty {
                    Text(version)
                }
                Text(backup.created, style: .date)
                if backup.verified {
                    Image(systemName: "checkmark.seal")
                } else {
                    Image(systemName: "exclamationmark.triangle")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            if let reason = backup.reason, !reason.isEmpty {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }

    private func formattedSize(_ backup: PortalAppBackup) -> String {
        guard backup.sizeKnown else { return "Size unknown" }
        return ByteCountFormatter.string(fromByteCount: Int64(bitPattern: backup.bytes), countStyle: .file)
    }

    private func displayName(for app: [String: Any]) -> String {
        (app["Name"] as? String) ?? (app["BundleID"] as? String) ?? "the selected app"
    }

    private func loadBackups() async {
        isLoading = true
        backups = await Task.detached {
            PortalAppBackupManager.shared().allBackups()
        }.value
        isLoading = false
    }

    private func refreshCarrierStatus() {
        carrierStatus = wq_hotdog_has_carrier()
            ? "FileProvider carrier configured."
            : wq_hotdog_status()
    }

    private func beginBackupPicker() {
        showBackupPicker = true
        isLoadingApps = true
        Task {
            installedApps = await Task.detached {
                PortalAppBackupManager.shared().installedApps()
            }.value
            isLoadingApps = false
        }
    }

    private func backupApp(_ app: [String: Any]) {
        guard let bundleID = app["BundleID"] as? String else { return }
        let name = app["Name"] as? String
        let version = app["Version"] as? String
        isLoading = true
        PortalAppBackupManager.shared().backupApp(
            withBundleID: bundleID,
            name: name,
            version: version
        ) { path, error in
            isLoading = false
            alert = BackupAlert(
                title: path != nil ? "Backup Created" : "Backup Failed",
                message: error?.localizedDescription ?? path ?? ""
            )
            Task { await loadBackups() }
        }
    }

    private func beginRestore(_ backup: PortalAppBackup) {
        restoreTargetPickerBackup = backup
        isLoadingApps = true
        Task {
            installedApps = await Task.detached {
                PortalAppBackupManager.shared().installedApps()
            }.value
            isLoadingApps = false
        }
    }

    private func performRestore(_ pending: PendingRestore) {
        guard let bundleID = pending.target["BundleID"] as? String else { return }
        isLoading = true
        PortalAppBackupManager.shared().restoreBackup(
            atPath: pending.backup.path,
            targetBundleID: bundleID
        ) { restored, title, message, _ in
            isLoading = false
            alert = BackupAlert(
                title: title ?? (restored ? "Restored" : "Restore failed"),
                message: message ?? ""
            )
            if restored {
                Task { await loadBackups() }
            }
        }
    }

    private func export(_ backup: PortalAppBackup) {
        Task {
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("PortalBackup-\(UUID().uuidString).zip")
            do {
                try Zip.zipFiles(
                    paths: [URL(fileURLWithPath: backup.path)],
                    zipFilePath: destination,
                    password: nil,
                    compression: .BestCompression,
                    progress: nil
                )
                await MainActor.run {
                    UIActivityViewController.show(activityItems: [destination])
                }
            } catch {
                alert = BackupAlert(title: "Export Failed", message: error.localizedDescription)
            }
        }
    }

    private func delete(_ backup: PortalAppBackup) {
        Task {
            let deleted = await Task.detached { () -> Bool in
                PortalAppBackupManager.shared().deleteBackup(atPath: backup.path)
            }.value
            if !deleted {
                alert = BackupAlert(title: "Delete Failed", message: "The backup could not be deleted.")
            } else {
                await loadBackups()
            }
        }
    }
}

private struct InstalledAppsPickerView: View {
    let apps: [[String: Any]]
    let isLoading: Bool
    let title: String
    let onSelect: ([String: Any]) -> Void

    var body: some View {
        List {
            if isLoading {
                HStack {
                    ProgressView()
                    Text(.localized("Loading installed apps…"))
                }
            } else if apps.isEmpty {
                Text(.localized("No installed apps were found."))
            } else {
                ForEach(apps.indices, id: \.self) { index in
                    let app = apps[index]
                    Button {
                        onSelect(app)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text((app["Name"] as? String) ?? (app["BundleID"] as? String) ?? "Unknown app")
                                .font(.body.weight(.medium))
                            Text(app["BundleID"] as? String ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            let detail = versionDetail(app)
                            if !detail.isEmpty {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func versionDetail(_ app: [String: Any]) -> String {
        let version = app["Version"] as? String ?? ""
        let build = app["Build"] as? String ?? ""
        if version.isEmpty { return build }
        if build.isEmpty { return version }
        return "\(version) (\(build))"
    }
}

private struct DocumentFolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {}
    }
}
