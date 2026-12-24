import SwiftUI
import NimbleViews
import UniformTypeIdentifiers
import Zip

struct CertificatesAddView: View {
	@Environment(\.dismiss) private var dismiss
	
	@State private var _p12URL: URL? = nil
	@State private var _provisionURL: URL? = nil
	@State private var _p12Password: String = ""
	@State private var _certificateName: String = ""
	
	@State private var _isImportingP12Presenting = false
	@State private var _isImportingMobileProvisionPresenting = false
	@State private var _isImportingZipPresenting = false
	@State private var _importedFromZip = false
	
	var saveButtonDisabled: Bool {
		_p12URL == nil || _provisionURL == nil
	}
	
	var body: some View {
		NBNavigationView(.localized("New Certificate"), displayMode: .inline) {
			Form {
				NBSection(.localized("Nickname")) {
					TextField(.localized("Nickname"), text: $_certificateName)
				}
				NBSection(.localized("Files")) {
					if _importedFromZip {
						if let p12 = _p12URL {
							Text(p12.lastPathComponent)
								.foregroundColor(.secondary)
						}
						if let provision = _provisionURL {
							Text(provision.lastPathComponent)
								.foregroundColor(.secondary)
						}
					} else {
						_importButton(.localized("Import Certificate File"), file: _p12URL) {
							_isImportingP12Presenting = true
						}
						_importButton(.localized("Import Provisioning File"), file: _provisionURL) {
							_isImportingMobileProvisionPresenting = true
						}
						if _p12URL == nil && _provisionURL == nil {
							Button(.localized("Import ZIP File")) {
								_isImportingZipPresenting = true
							}
						}
					}
				}
				NBSection(.localized("Password")) {
					SecureField(.localized("Enter Password"), text: $_p12Password)
				}
			}
			.toolbar {
				NBToolbarButton(role: .cancel)
				
				NBToolbarButton(
					.localized("Save"),
					style: .text,
					placement: .confirmationAction,
					isDisabled: saveButtonDisabled
				) {
					_saveCertificate()
				}
			}
			.sheet(isPresented: $_isImportingP12Presenting) {
				FileImporterRepresentableView(
					allowedContentTypes: [.p12],
					onDocumentsPicked: { urls in
						guard let selectedFileURL = urls.first else { return }
						self._p12URL = selectedFileURL
					}
				)
				.ignoresSafeArea()
			}
			.sheet(isPresented: $_isImportingMobileProvisionPresenting) {
				FileImporterRepresentableView(
					allowedContentTypes: [.mobileProvision],
					onDocumentsPicked: { urls in
						guard let selectedFileURL = urls.first else { return }
						self._provisionURL = selectedFileURL
					}
				)
				.ignoresSafeArea()
			}
			.sheet(isPresented: $_isImportingZipPresenting) {
				FileImporterRepresentableView(
					allowedContentTypes: [.zip],
					onDocumentsPicked: { urls in
						guard let selectedFileURL = urls.first else { return }
						self._handleZipImport(selectedFileURL)
					}
				)
				.ignoresSafeArea()
			}
		}
	}
}

extension CertificatesAddView {
	@ViewBuilder
	private func _importButton(
		_ title: String,
		file: URL?,
		action: @escaping () -> Void
	) -> some View {
		Button(file?.lastPathComponent ?? title) {
			action()
		}
		.foregroundColor(file == nil ? .accentColor : .disabled())
		.disabled(file != nil)
		.animation(.easeInOut(duration: 0.3), value: file != nil)
	}
}

extension CertificatesAddView {
	private func _handleZipImport(_ url: URL) {
		let destination = FileManager.default.temporaryDirectory
			.appendingPathComponent("PortalCertImport_\(UUID().uuidString)")
		
		do {
			try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
			try Zip.unzipFile(url, destination: destination, overwrite: true, password: nil)
		} catch {
			UIAlertController.showAlertWithOk(
				title: .localized("Import Failed"),
				message: error.localizedDescription
			)
			return
		}
		
		var p12: URL?
		var provision: URL?
		
		let enumerator = FileManager.default.enumerator(
			at: destination,
			includingPropertiesForKeys: nil,
			options: [.skipsHiddenFiles]
		)
		
		while let file = enumerator?.nextObject() as? URL {
			switch file.pathExtension.lowercased() {
			case "p12": p12 = file
			case "mobileprovision": provision = file
			default: break
			}
		}
		
		guard let p12, let provision else {
			UIAlertController.showAlertWithOk(
				title: .localized("Invalid ZIP"),
				message: .localized("The ZIP file must contain a .p12 and a .mobileprovision file.")
			)
			return
		}
		
		_p12URL = p12
		_provisionURL = provision
		_importedFromZip = true
	}
}

extension CertificatesAddView {
	private func _saveCertificate() {
		guard
			let p12URL = _p12URL,
			let provisionURL = _provisionURL,
			FR.checkPasswordForCertificate(for: p12URL, with: _p12Password, using: provisionURL)
		else {
			UIAlertController.showAlertWithOk(
				title: .localized("Bad Password"),
				message: .localized("Please check the password and try again.")
			)
			return
		}
		
		FR.handleCertificateFiles(
			p12URL: p12URL,
			provisionURL: provisionURL,
			p12Password: _p12Password,
			certificateName: _certificateName
		) { _ in
			dismiss()
		}
	}
}

