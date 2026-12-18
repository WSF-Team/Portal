//
//  AppBackupPickerView.swift
//  Portal
//
//  Created by Codex on 12/18/25.
//

import SwiftUI

struct AppBackupPickerView: View {
    @Environment(\.dismiss) private var dismiss

    let appIdentifier: String?
    @Binding var selection: PortalAppBackup?

    @State private var backups: [PortalAppBackup] = []
    @State private var isLoading = false

    var body: some View {
        List {
            if isLoading {
                HStack {
                    ProgressView()
                    Text(.localized("Loading backups…"))
                }
            } else if backups.isEmpty {
                Text(.localized("No backups were found for this app."))
            } else {
                ForEach(backups, id: \.path) { backup in
                    Button {
                        selection = backup
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(backup.name ?? backup.bundleID)
                                .font(.body.weight(.medium))
                            HStack(spacing: 6) {
                                if let version = backup.version, !version.isEmpty {
                                    Text(version)
                                }
                                Text(backup.created, style: .date)
                                    .foregroundStyle(.secondary)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(bitPattern: backup.bytes), countStyle: .file))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle("Restore from Backup")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadBackups()
        }
    }

    private func loadBackups() async {
        isLoading = true
        let identifier = appIdentifier ?? ""
        backups = await Task.detached {
            PortalAppBackupManager.shared().backups(forBundleID: identifier)
        }.value
        isLoading = false
    }
}
