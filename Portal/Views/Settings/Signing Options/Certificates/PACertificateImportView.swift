//
//  PACertificateImportView.swift
//  Portal
//
//  Imports a password-protected .p12 signing identity after validation.
//

import SwiftUI
import NimbleViews
import UniformTypeIdentifiers

struct PACertificateImportView: View {
	@Environment(\.dismiss) private var dismiss
	@StateObject private var _manager = PACertificateManager.shared

	@State private var _fileURL: URL?
	@State private var _password = ""
	@State private var _isPicking = false
	@State private var _isImporting = false
	@State private var _error: PACertificateError?
	@State private var _importedMessage: String?
	@State private var _showImported = false

	var body: some View {
		Form {
			NBSection(.localized("Selected Team"), systemName: "person.2") {
				LabeledContent(.localized("Team")) {
					Text(_manager.selectedTeam?.name ?? .localized("Unknown"))
				}
				LabeledContent(.localized("Account Type")) {
					Text(_manager.capabilities?.accountType.displayName ?? .localized("Unknown"))
				}
			}

			NBSection(.localized("Signing Identity"), systemName: "doc.badge.plus") {
				Button {
					_isPicking = true
				} label: {
					Label(_fileURL?.lastPathComponent ?? .localized("Choose .p12 File"), systemImage: "doc")
				}
				SecureField(.localized("Password"), text: $_password)
					.textContentType(.password)
			} footer: {
				Text(.localized("Portal checks the certificate integrity, the private key, the key and certificate pairing, the expiration date, the developer team, and signing compatibility before saving the identity. Portal never reconstructs a missing private key."))
			}

			Section {
				Button {
					_import()
				} label: {
					Label(_isImporting ? .localized("Validating…") : .localized("Import Identity"), systemImage: "square.and.arrow.down")
				}
				.disabled(_fileURL == nil || _isImporting)
			}
		}
		.navigationTitle(.localized("Import .p12"))
		.toolbar {
			NBToolbarButton(role: .cancel)
		}
		.sheet(isPresented: $_isPicking) {
			FileImporterRepresentableView(
				allowedContentTypes: [.p12],
				onDocumentsPicked: { urls in
					if let url = urls.first {
						_fileURL = url
					}
				}
			)
			.ignoresSafeArea()
		}
		.alert(
			_error?.errorTitle ?? String.localized("Import Failed"),
			isPresented: Binding(
				get: { _error != nil },
				set: { if !$0 { _error = nil } }
			)
		) {
			Button(.localized("OK"), role: .cancel) { _error = nil }
		} message: {
			Text(_error?.errorDescription ?? "")
		}
		.alert(.localized("Certificate Imported"), isPresented: $_showImported) {
			Button(.localized("OK"), role: .cancel) {
				dismiss()
			}
		} message: {
			Text(_importedMessage ?? "")
		}
	}
}

extension PACertificateImportView {
	private func _import() {
		guard let url = _fileURL, !_isImporting else { return }
		_isImporting = true
		let password = _password

		Task {
			defer { _isImporting = false }
			let isScoped = url.startAccessingSecurityScopedResource()
			defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
			do {
				let data = try Data(contentsOf: url)
				let pair = try await _manager.importIdentity(
					data: data,
					fileName: url.lastPathComponent,
					password: password
				)
				_password = ""
				_importedMessage = String.localized("Portal imported \"%@\" for this developer team. You can now use it to sign applications.", arguments: pair.nickname ?? .localized("the identity"))
				_showImported = true
			} catch let error as PACertificateError {
				_error = error
			} catch {
				_error = PACertificateError.importFailed(error.localizedDescription)
			}
		}
	}
}
