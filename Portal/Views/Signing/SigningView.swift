import SwiftUI
import PhotosUI
import NimbleViews
import LegacyKit

struct SigningView: View {
	@Environment(\.dismiss) var dismiss
	@StateObject private var _optionsManager = OptionsManager.shared
	@StateObject private var _appleAccountManager = AppleAccountSigningManager.shared
	
	@State private var _temporaryOptions: Options = OptionsManager.shared.options
	@State private var _temporaryCertificate: Int
	@State private var _isAltPickerPresenting = false
	@State private var _isFilePickerPresenting = false
	@State private var _isImagePickerPresenting = false
	@State private var _isSigning = false
	@State private var _installingAssets = false
	@State private var _showQuotaAlert = false
	@State private var _showManageCertificates = false
	@State private var _quotaError: PACertificateError?
	@State private var _selectedPhoto: PhotosPickerItem? = nil
	@State var appIcon: UIImage?
	
	@FetchRequest(
		entity: CertificatePair.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)],
		animation: .snappy
	) private var certificates: FetchedResults<CertificatePair>
	
	private func _selectedCert() -> CertificatePair? {
		guard certificates.indices.contains(_temporaryCertificate) else { return nil }
		return certificates[_temporaryCertificate]
	}
	
	var app: AppInfoPresentable
	
	init(app: AppInfoPresentable) {
		self.app = app
		let storedCert = UserDefaults.standard.integer(forKey: "portal.selectedCert")
		__temporaryCertificate = State(initialValue: storedCert)
	}
		
	var body: some View {
		NBNavigationView("", displayMode: .inline) {
			Form {
				_customizationOptions(for: app)
				_cert()
				_customizationProperties(for: app)
				
				Rectangle()
					.foregroundStyle(.clear)
					.frame(height: 30)
					.listRowBackground(EmptyView())
			}
			.overlay {
				VStack(spacing: 0) {
					Spacer()
					NBVariableBlurView()
						.frame(height: UIDevice.current.userInterfaceIdiom == .pad ? 60 : 80)
						.rotationEffect(.degrees(180))
						.overlay {
							Button {
								_start()
							} label: {
								NBSheetButton(title: .localized("Start Signing"), style: .prominent)
									.padding()
							}
							.buttonStyle(.plain)
							.guidanceTip(.signing)
							.offset(y: UIDevice.current.userInterfaceIdiom == .pad ? -20 : -40)
						}
				}
				.ignoresSafeArea(edges: .bottom)
			}
			.overlay {
				if _installingAssets {
					VStack(spacing: 12) {
						ProgressView()
						Text(.localized("Installing Assets..."))
							.font(.headline)
					}
					.padding(24)
					.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
				}
			}

			.toolbar {
				NBToolbarButton(role: .dismiss)
				ToolbarItem(placement: .principal) {
					Image("Glyph")
						.resizable()
						.scaledToFit()
						.frame(height: 38)
				}
				NBToolbarButton(
					.localized("Reset"),
					style: .text,
					placement: .topBarTrailing
				) {
					_temporaryOptions = OptionsManager.shared.options
					appIcon = nil
				}
			}
			.sheet(isPresented: $_isAltPickerPresenting) { SigningAlternativeIconView(app: app, appIcon: $appIcon, isModifing: .constant(true)) }
			.sheet(isPresented: $_isFilePickerPresenting) {
				FileImporterRepresentableView(
					allowedContentTypes:  [.image],
					onDocumentsPicked: { urls in
						guard let selectedFileURL = urls.first else { return }
						self.appIcon = UIImage.fromFile(selectedFileURL)?.resizeToSquare()
					}
				)
				.ignoresSafeArea()
			}
			.photosPicker(isPresented: $_isImagePickerPresenting, selection: $_selectedPhoto)
			.onChange(of: _selectedPhoto) { newValue in
				guard let newValue else { return }
				
				Task {
					if let data = try? await newValue.loadTransferable(type: Data.self),
					   let image = UIImage(data: data)?.resizeToSquare() {
						appIcon = image
					}
				}
			}
			.disabled(_isSigning)
			.animation(.smooth, value: _isSigning)
		}
		.onAppear {
			if
				_optionsManager.options.ppqProtection,
				let identifier = app.identifier,
				let cert = _selectedCert(),
				cert.ppQCheck
			{
				_temporaryOptions.appIdentifier = "\(identifier).\(_optionsManager.options.ppqString)"
			}
			
			if
				let currentBundleId = app.identifier,
				let newBundleId = _temporaryOptions.identifiers[currentBundleId]
			{
				_temporaryOptions.appIdentifier = newBundleId
			}
			
			if
				let currentName = app.name,
				let newName = _temporaryOptions.displayNames[currentName]
			{
				_temporaryOptions.appName = newName
			}
		}
	}
}

extension SigningView {
	@ViewBuilder
	private func _customizationOptions(for app: AppInfoPresentable) -> some View {
		NBSection(.localized("Customization")) {
			Menu {
				Button(.localized("Select Alternative Icon"), systemImage: "app.dashed") { _isAltPickerPresenting = true }
				Button(.localized("Choose Files"), systemImage: "folder") { _isFilePickerPresenting = true }
				Button(.localized("Choose Photos"), systemImage: "photo") { _isImagePickerPresenting = true }
			} label: {
				if let icon = appIcon {
					Image(uiImage: icon)
						.appIconStyle()
				} else {
					FRAppIconView(app: app, size: 56)
				}
			}
			
			_infoCell(.localized("Name"), desc: _temporaryOptions.appName ?? app.name) {
				SigningPropertiesView(
					title: .localized("Name"),
					initialValue: _temporaryOptions.appName ?? (app.name ?? ""),
					bindingValue: $_temporaryOptions.appName
				)
			}
			_infoCell(.localized("Identifier"), desc: _temporaryOptions.appIdentifier ?? app.identifier) {
				SigningPropertiesView(
					title: .localized("Identifier"),
					initialValue: _temporaryOptions.appIdentifier ?? (app.identifier ?? ""),
					bindingValue: $_temporaryOptions.appIdentifier
				)
			}
			_infoCell(.localized("Version"), desc: _temporaryOptions.appVersion ?? app.version) {
				SigningPropertiesView(
					title: .localized("Version"),
					initialValue: _temporaryOptions.appVersion ?? (app.version ?? ""),
					bindingValue: $_temporaryOptions.appVersion
				)
			}
		}
	}
	
	@ViewBuilder
	private func _cert() -> some View {
		NBSection(.localized("Signing")) {
			if _temporaryOptions.signingOption == .appleAccount {
				if let cert = _appleAccountManager.certificate {
					LabeledContent(.localized("Apple Account Signing")) {
						Text(cert.nickname ?? .localized("Certificate"))
					}
				} else {
					NavigationLink {
						AppleAccountSigningView()
					} label: {
						Text(.localized("Set Up Apple Account Signing"))
							.font(.footnote)
							.foregroundColor(.disabled())
					}
				}
			} else if let cert = _selectedCert() {
				NavigationLink {
					CertificatesView(selectedCert: $_temporaryCertificate)
				} label: {
					CertificatesCellView(
						cert: cert
					)
				}
				.guidanceTip(.signingCertificate)
			} else {
				Text(.localized("No Certificate"))
					.font(.footnote)
					.foregroundColor(.disabled())
			}
		}
	}
	
	@ViewBuilder
	private func _customizationProperties(for app: AppInfoPresentable) -> some View {
		NBSection(.localized("Advanced")) {
			DisclosureGroup(.localized("Modify")) {
				NavigationLink(.localized("Existing Dylibs")) {
					SigningDylibView(
						app: app,
						options: $_temporaryOptions.optional()
					)
				}
				
				NavigationLink(.localized("Frameworks & Plugins")) {
					SigningFrameworksView(
						app: app,
						options: $_temporaryOptions.optional()
					)
				}
			
				NavigationLink(.localized("Entitlements") + " (BETA)") {
					SigningEntitlementsView(
						bindingValue: $_temporaryOptions.appEntitlementsFile
					)
				}
				
				NavigationLink(.localized("Tweaks")) {
					SigningTweaksView(
						options: $_temporaryOptions
					)
				}
			}
			
			NavigationLink(.localized("Properties")) {
				Form { SigningOptionsView(
					options: $_temporaryOptions,
					temporaryOptions: _optionsManager.options
				)}
				.navigationTitle(.localized("Properties"))
			}
			.guidanceTip(.signingProperties)
		}
	}
	
	@ViewBuilder
	private func _infoCell<V: View>(_ title: String, desc: String?, @ViewBuilder destination: () -> V) -> some View {
		NavigationLink {
			destination()
		} label: {
			LabeledContent(title) {
				Text(desc ?? .localized("Unknown"))
			}
		}
	}
}

	extension SigningView {
	private func _start() {
		LoggingManager.info("Start Signing tapped: app=\(app.name ?? "unknown") id=\(app.identifier ?? "unknown") option=\(_temporaryOptions.signingOption.rawValue)", category: "Signing")
		if _temporaryOptions.legacyAppSupport && !LegacyRuntimeInstaller.isInstalled {
			_installingAssets = true
			Task {
				do {
					try await LegacyRuntimeInstaller.installIfNeeded()
					await MainActor.run {
						_installingAssets = false
						_start()
					}
				} catch {
					await MainActor.run {
						_installingAssets = false
						UIAlertController.showAlertWithOk(
							title: .localized("Legacy App Support"),
							message: error.localizedDescription
						)
					}
				}
			}
			return
		}

		if _temporaryOptions.signingOption == .appleAccount {
			_startAppleAccountSigning()
			return
		}

		guard
			_selectedCert() != nil || _temporaryOptions.signingOption != .default
		else {
			UIAlertController.showAlertWithOk(
				title: .localized("No Certificate"),
				message: .localized("Please go to Settings and import a certificate."),
				isCancel: true
			)
			return
		}

		let generator = UIImpactFeedbackGenerator(style: .light)
		generator.impactOccurred()
		_isSigning = true

		_sign(with: _selectedCert())
	}

	/// Signs with the Apple Account's certificate. Portal reuses a valid
	/// signing identity, or asks Apple for one, then fetches the app's
	/// provisioning profile. A reached certificate limit offers recovery in
	/// Manage Certificates and resumes this signing operation after revocation.
	@MainActor
	private func _startAppleAccountSigning() {
		guard _appleAccountManager.isSignedIn else {
			UIAlertController.showAlertWithOk(
				title: .localized("Apple Account Signing"),
				message: .localized("Sign in with your Apple Account in Settings › Certificates first."),
				isCancel: true
			)
			return
		}

		let identifier = _appleAccountManager.signingIdentifier(
			for: _temporaryOptions.appIdentifier ?? (app.identifier ?? "")
		)
		_temporaryOptions.appIdentifier = identifier
		_isSigning = true

		Task {
			try await _ensureIdentityAndSign(identifier: identifier)
		}
	}

	@MainActor
	private func _ensureIdentityAndSign(identifier: String) async throws {
		do {
			let cert = try await _appleAccountManager.createCertificate()
			try await _appleAccountManager.provisionProfile(for: identifier, cert: cert)
			_quotaError = nil
			_sign(with: cert)
		} catch let error as PACertificateError {
			_isSigning = false
			if error.isQuotaError {
				_quotaError = error
				_showQuotaAlert = true
			} else {
				UIAlertController.showAlertWithOk(title: error.errorTitle, message: error.errorDescription ?? "")
			}
			throw error
		} catch {
			_isSigning = false
			UIAlertController.showAlertWithOk(
				title: .localized("Apple Account Signing"),
				message: error.localizedDescription
			)
			throw error
		}
	}

	/// Resumes signing after the user revoked a certificate in the certificate
	/// limit recovery sheet.
	@MainActor
	private func _resumeAppleAccountSigningAfterRevocation() async throws {
		let identifier = _appleAccountManager.signingIdentifier(
			for: _temporaryOptions.appIdentifier ?? (app.identifier ?? "")
		)
		_temporaryOptions.appIdentifier = identifier
		_isSigning = true
		do {
			try await _ensureIdentityAndSign(identifier: identifier)
			_showManageCertificates = false
			_showQuotaAlert = false
		} catch {
			_isSigning = false
			throw error
		}
	}

	private func _sign(with certificate: CertificatePair?) {
		_isSigning = true
		LoggingManager.info("Starting signing pipeline for \(app.name ?? "unknown")", category: "Signing")

		FR.signPackageFile(
			app,
			using: _temporaryOptions,
			icon: appIcon,
			certificate: certificate
		) { error in
			if let error {
				let ok = UIAlertAction(title: .localized("Dismiss"), style: .cancel) { _ in
					dismiss()
				}
				
				UIAlertController.showAlert(
					title: "Error",
					message: error.localizedDescription,
					actions: [ok]
				)
			} else {
				if
					_temporaryOptions.post_deleteAppAfterSigned,
					!app.isSigned
				{
					Storage.shared.deleteApp(for: app)
				}
				
				if _temporaryOptions.post_installAppAfterSigned {
					DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
						NotificationCenter.default.post(name: Notification.Name("Portal.installApp"), object: nil)
					}
				}
				dismiss()
			}
		}
	}
}
