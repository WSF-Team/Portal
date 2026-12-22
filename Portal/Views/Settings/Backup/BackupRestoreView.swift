import SwiftUI
import UniformTypeIdentifiers
import MultipeerConnectivity

struct BackupRestoreView: View {
	@StateObject private var _deviceShare = PortalDeviceShareService.shared
	@State private var _exportPassword = ""
	@State private var _restorePassword = ""
	@State private var _showExportPassword = false
	@State private var _showRestorePassword = false
	@State private var _showFileImporter = false
	@State private var _showRestoreConfirmation = false
	@State private var _isWorking = false
	@State private var _backupURL: URL?
	@State private var _selectedRestoreURL: URL?
	@State private var _errorMessage: String?
	@State private var _showError = false
	@State private var _showDeviceShare = false
	@State private var _deviceSharePassword = ""
	@State private var _isPreparingShare = false
	
	var body: some View {
		Form {
			Section {
				Button { _showExportPassword = true } label: {
					Label("Create Encrypted Backup", systemImage: "lock.doc")
				}
				.disabled(_isWorking)
				Button { _showFileImporter = true } label: {
					Label("Restore from Backup File", systemImage: "arrow.counterclockwise")
				}
				.disabled(_isWorking)
				if let backupURL = _backupURL {
					ShareLink(item: backupURL) { Label("Export Latest Backup…", systemImage: "square.and.arrow.up") }
				}
				if _isWorking { ProgressView("Preparing backup…") }
			} header: { Text("Backup & Restore") } footer: {
				Text("Backups contain sources, app settings and themes, certificates and their passwords, plus Portal-managed files. The archive is password-protected; keep the password safe because it cannot be recovered.")
			}
			
			Section {
				Button { _showDeviceShare = true } label: {
					Label("Device Share", systemImage: "iphone.radiowaves.left.and.right")
				}
				.disabled(_isWorking)
			} footer: {
				Text("Send a protected backup directly between nearby Apple devices using MultipeerConnectivity. The archive and password are exchanged over an encrypted peer session.")
			}
		}
		.navigationTitle("Backup & Restore")
		.fileImporter(isPresented: $_showFileImporter, allowedContentTypes: [.zip], allowsMultipleSelection: false, onCompletion: _selectedBackupFile)
		.sheet(isPresented: $_showExportPassword) { _passwordSheet(title: "Protect Backup", prompt: "Create a password for this backup.", password: $_exportPassword, actionTitle: "Create") { _createBackup(password: _exportPassword) } }
		.sheet(isPresented: $_showRestorePassword) { _passwordSheet(title: "Unlock Backup", prompt: "Enter the password used when this backup was created.", password: $_restorePassword, actionTitle: "Continue") { _showRestorePassword = false; _showRestoreConfirmation = true } }
		.sheet(isPresented: $_showDeviceShare) {
			_deviceShareSheet
				.presentationDetents([.medium, .large])
		}
		.confirmationDialog("Restore this backup?", isPresented: $_showRestoreConfirmation, titleVisibility: .visible) {
			Button("Restore and Replace Current Data", role: .destructive) { _restoreSelectedBackup() }
			Button("Cancel", role: .cancel) { _selectedRestoreURL = nil }
		} message: {
			Text("Current sources, settings, certificates and managed files will be replaced by the backup contents.")
		}
		.alert("Backup", isPresented: $_showError) {
			Button("OK", role: .cancel) { _errorMessage = nil }
		} message: { Text(_errorMessage ?? "An unknown error occurred.") }
	}
	
	private func _passwordSheet(title: String, prompt: String, password: Binding<String>, actionTitle: String, action: @escaping () -> Void) -> some View {
		NavigationStack {
			Form {
				Section { SecureField("Password", text: password) }
				Section { Text(prompt).font(.footnote).foregroundStyle(.secondary) }
			}
			.navigationTitle(title)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Cancel") { _showExportPassword = false; _showRestorePassword = false; password.wrappedValue = "" }
				}
				ToolbarItem(placement: .confirmationAction) {
					Button(actionTitle, action: action).disabled(password.wrappedValue.isEmpty)
				}
			}
		}
		.presentationDetents([.medium])
	}
	
	private var _deviceShareSheet: some View {
		NavigationStack {
			Form {
				Section {
					Text(_deviceShare.status).foregroundStyle(.secondary)
					Button("Make This Device Available") { _deviceShare.startReceiving() }
					Button("Find Nearby Devices") { _deviceShare.startBrowsing() }
					ForEach(_deviceShare.discoveredPeers, id: \.displayName) { peer in
						Button { _prepareDeviceTransfer(to: peer) } label: {
							Label(peer.displayName, systemImage: "iphone")
						}
					}
				} header: { Text("Nearby Devices") } footer: {
				Text("On the receiving device, choose Make This Device Available. On this device, choose Find Nearby Devices and select the receiver.")
			}
				if let peer = _deviceShare.invitationPeer {
					Section {
						Text("Allow a secure connection from \(peer.displayName)?")
						Button("Allow Connection") { _deviceShare.acceptInvitation() }
						Button("Decline", role: .destructive) { _deviceShare.declineInvitation() }
					} header: { Text("Connection Request") }
				}
				if let url = _deviceShare.receivedBackupURL {
					Section {
					Text("An encrypted backup is ready to restore.")
					Button("Review Restore…") {
						_selectedRestoreURL = url
						_restorePassword = _deviceShare.receivedBackupPassword ?? ""
						_showRestoreConfirmation = true
					}
				} header: { Text("Received Backup") }
				}
				if let error = _deviceShare.errorMessage {
					Section { Text(error).foregroundStyle(.red) }
				}
				if _isPreparingShare { Section { ProgressView("Creating protected backup…") } }
				Section {
					SecureField("Backup password", text: $_deviceSharePassword)
					Text("The receiver gets this password over the encrypted device session.")
						.font(.footnote).foregroundStyle(.secondary)
				}
			} 
			.navigationTitle("Device Share")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .confirmationAction) { Button("Done") { _deviceShare.stop(); _showDeviceShare = false } }
			}
		}
	}
	
	private func _createBackup(password: String) {
		_showExportPassword = false
		_isWorking = true
		Task {
			defer { _isWorking = false; _exportPassword = "" }
			do { _backupURL = try await PortalBackupManager.createBackup(password: password) }
			catch { _showFailure(error) }
		}
	}
	
	private func _selectedBackupFile(_ result: Result<[URL], Error>) {
		do {
			guard let url = try result.get().first else { return }
			let hasAccess = url.startAccessingSecurityScopedResource()
			defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
			let copy = FileManager.default.temporaryDirectory.appendingPathComponent("Portal-Selected-\(UUID().uuidString).zip")
			try FileManager.default.copyItem(at: url, to: copy)
			_selectedRestoreURL = copy
			_showRestorePassword = true
		} catch { _showFailure(error) }
	}
	
	private func _restoreSelectedBackup() {
		guard let url = _selectedRestoreURL else { return }
		_isWorking = true
		Task {
			defer { _isWorking = false; _restorePassword = "" }
			do {
				try await PortalBackupManager.restore(from: url, password: _restorePassword)
				_selectedRestoreURL = nil
				if _deviceShare.receivedBackupURL == url { _deviceShare.clearReceivedBackup() }
				else { try? FileManager.default.removeItem(at: url) }
			} catch { _showFailure(error) }
		}
	}
	
	private func _prepareDeviceTransfer(to peer: MCPeerID) {
		guard !_deviceSharePassword.isEmpty else { _showFailure(BackupShareError.passwordRequired); return }
		_isPreparingShare = true
		Task {
			defer { _isPreparingShare = false }
			do {
				let password = _deviceSharePassword
				let url = try await PortalBackupManager.createBackup(password: password)
				_deviceShare.sendBackup(at: url, password: password, to: peer)
				_deviceSharePassword = ""
			} catch { _showFailure(error) }
		}
	}
	
	private func _showFailure(_ error: Error) {
		_errorMessage = error.localizedDescription
		_showError = true
	}
}

private enum BackupShareError: LocalizedError {
	case passwordRequired
	var errorDescription: String? { "Enter a backup password before sending to another device." }
}
