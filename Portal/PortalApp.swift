import SwiftUI
import Nuke
import OSLog

@main
struct PortalApp: App {
	@UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

	@StateObject var downloadManager = DownloadManager.shared
	@StateObject var updateChecker = PortalUpdateChecker.shared
	@StateObject var refreshSettings = RefreshDownloadsSettings.shared
	@AppStorage(LanguageManager.storageKey) private var _appLanguage: String = LanguageManager.systemCode
	let storage = Storage.shared
	
	var body: some Scene {
		WindowGroup {
			VStack {
				UpdateBannerView(updateChecker: updateChecker)
				DownloadHeaderView(downloadManager: downloadManager)
					.transition(.move(edge: .top).combined(with: .opacity))
				VariedTabbarView()
					.environment(\.managedObjectContext, storage.context)
					.onOpenURL(perform: _handleURL)
					.transition(.move(edge: .top).combined(with: .opacity))
					.id(_appLanguage)
			}
			.animation(.smooth, value: downloadManager.manualDownloads.description)
			.task {
				await _checkForUpdatesIfEnabled()
				await _refreshSourcesOnStartupIfEnabled()
			}
			.onChange(of: refreshSettings.automaticUpdateChecksEnabled) { enabled in
				if enabled { Task { await _checkForUpdatesIfEnabled() } }
				else { updateChecker.dismiss() }
			}
			.onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
				if refreshSettings.automaticUpdateChecksEnabled {
					Task { await _checkForUpdatesIfEnabled() }
				}
				Task { @MainActor in
					await AppleAccountSigningManager.shared.generateNewFreeCertificate()
				}
			}
			.onAppear {
				if let style = UIUserInterfaceStyle(rawValue: UserDefaults.standard.integer(forKey: "Portal.userInterfaceStyle")) {
					UIApplication.topViewController()?.view.window?.overrideUserInterfaceStyle = style
				}
				
				UIApplication.topViewController()?.view.window?.tintColor = UIColor(Color(hex: UserDefaults.standard.string(forKey: "Portal.userTintColor") ?? "#848ef9"))
			}
		}
	}
	
	@MainActor
	private func _refreshSourcesOnStartupIfEnabled() async {
		guard refreshSettings.startupRefreshEnabled else { return }
		await SourcesViewModel.shared.refreshStoredSources()
	}
	
	@MainActor
	private func _checkForUpdatesIfEnabled() async {
		guard refreshSettings.automaticUpdateChecksEnabled else { return }
		await updateChecker.checkForUpdate()
		await UpdateManager.shared.checkForUpdates(
			sources: Storage.shared.getSources(),
			localApps: Storage.shared.getApps()
		)
	}
	
	private func _handleURL(_ url: URL) {
		if url.scheme == "portal" {
			if url.host == "import-certificate" {
				guard
					let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
					let queryItems = components.queryItems
				else {
					return
				}
				
				func queryValue(_ name: String) -> String? {
					queryItems.first(where: { $0.name == name })?.value?.removingPercentEncoding
				}
				
				guard
					let p12Base64 = queryValue("p12"),
					let provisionBase64 = queryValue("mobileprovision"),
					let passwordBase64 = queryValue("password"),
					let passwordData = Data(base64Encoded: passwordBase64),
					let password = String(data: passwordData, encoding: .utf8)
				else {
					return
				}
				
				let generator = UINotificationFeedbackGenerator()
				generator.prepare()
				
				guard
					let p12URL = FileManager.default.decodeAndWrite(base64: p12Base64, pathComponent: ".p12"),
					let provisionURL = FileManager.default.decodeAndWrite(base64: provisionBase64, pathComponent: ".mobileprovision"),
					FR.checkPasswordForCertificate(for: p12URL, with: password, using: provisionURL)
				else {
					generator.notificationOccurred(.error)
					return
				}
				
				FR.handleCertificateFiles(
					p12URL: p12URL,
					provisionURL: provisionURL,
					p12Password: password
				) { error in
					if let error = error {
						UIAlertController.showAlertWithOk(title: .localized("Error"), message: error.localizedDescription)
					} else {
						generator.notificationOccurred(.success)
					}
				}
				
				return
			}
			if url.host == "export-certificate" {
				guard
					let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
				else {
					return
				}
				
				let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
				guard let callbackTemplate = queryItems["callback_template"]?.removingPercentEncoding else { return }
				
				FR.exportCertificateAndOpenUrl(using: callbackTemplate)
			}
			if let fullPath = url.validatedScheme(after: "/source/") {
				FR.handleSource(fullPath) { }
			}
			if
				let fullPath = url.validatedScheme(after: "/install/"),
				let downloadURL = URL(string: fullPath)
			{
				UIAlertController.showAlertWithCancel(
					title: .localized("Install"),
					message: .localized("Do you want to download and install this file?") + "\n\n\(downloadURL)",
					actions: [
						UIAlertAction(title: .localized("Install"), style: .default) { _ in
							_ = DownloadManager.shared.startDownload(from: downloadURL)
						}
					]
				)
			}
		} else {
			if url.pathExtension == "ipa" || url.pathExtension == "tipa" {
				let isSecurityScoped = FileManager.default.isFileFromFileProvider(at: url)
				if isSecurityScoped {
					guard url.startAccessingSecurityScopedResource() else { return }
				}
				FR.handlePackageFile(url) { err in
					if isSecurityScoped {
						url.stopAccessingSecurityScopedResource()
					}
					if let err {
						DispatchQueue.main.async {
							UIAlertController.showAlertWithOk(
								title: .localized("Import Failed"),
								message: err.localizedDescription
							)
						}
					}
				}

				return
			}
		}
	}
}

class AppDelegate: NSObject, UIApplicationDelegate {
	func application(
		_ application: UIApplication,
		handleEventsForBackgroundURLSession identifier: String,
		completionHandler: @escaping () -> Void
	) {
		DownloadManager.shared.backgroundSessionCompletionHandler = completionHandler
	}
	
	func application(
		_ application: UIApplication,
		didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
	) -> Bool {
		UserDefaults.standard.register(defaults: ["Portal.serverMethod": 1])
		LanguageManager.shared.activate()
		_createPipeline()
		_createDocumentsDirectories()
		ResetView.clearWorkCache()
		_addDefaultCertificates()
		addUserCert()
		Storage.shared.ensureDefaultSource()
		_ = PortalNotificationManager.shared
		Guidance.configure()
		PortalNotificationManager.shared.scheduleCertificateReminders()
		#if !targetEnvironment(macCatalyst)
		PortalBackgroundRefreshManager.shared.register()
		PortalBackgroundRefreshManager.shared.scheduleNextRefresh()
		#endif
		_updateSSLCertificates()
		_renewAppleAccountCertificateIfNeeded()
		return true
	}
	
	#if !targetEnvironment(macCatalyst)
	func applicationDidEnterBackground(_ application: UIApplication) {
		PortalBackgroundRefreshManager.shared.scheduleNextRefresh()
	}
	#endif

	/// Renews the Apple Account signing certificate in the background when the
	/// Automatic Certificates toggle is on and it is about to expire.
	private func _renewAppleAccountCertificateIfNeeded() {
		Task { @MainActor in
			await AppleAccountSigningManager.shared.generateNewFreeCertificate()
		}
	}
	
	private func _updateSSLCertificates() {
		FR.downloadSSLCertificates(from: "https://backloop.dev/pack.json") { _ in }
	}
	
	private func _createPipeline() {
		DataLoader.sharedUrlCache.diskCapacity = 0
		
		let pipeline = ImagePipeline {
			let dataLoader: DataLoader = {
				let config = URLSessionConfiguration.default
				config.urlCache = nil
				return DataLoader(configuration: config)
			}()
			let dataCache = try? DataCache(name: "com.wsfteam.portal.datacache")
			let imageCache = Nuke.ImageCache()
			dataCache?.sizeLimit = 500 * 1024 * 1024
			imageCache.costLimit = 100 * 1024 * 1024
			$0.dataCache = dataCache
			$0.imageCache = imageCache
			$0.dataLoader = dataLoader
			$0.dataCachePolicy = .automatic
			$0.isStoringPreviewsInMemoryCache = false
		}
		
		ImagePipeline.shared = pipeline
	}
	
	private func _createDocumentsDirectories() {
		let fileManager = FileManager.default

		let directories: [URL] = [
			fileManager.archives,
			fileManager.certificates,
			fileManager.signed,
			fileManager.unsigned
		]
		
		for url in directories {
			try? fileManager.createDirectoryIfNeeded(at: url)
		}
	}
	
	private func _addDefaultCertificates() {
		guard
			UserDefaults.standard.bool(forKey: "portal.didImportDefaultCertificates") == false,
			let signingAssetsURL = Bundle.main.url(forResource: "signing-assets", withExtension: nil)
		else {
			return
		}
		
		do {
			let folderContents = try FileManager.default.contentsOfDirectory(
				at: signingAssetsURL,
				includingPropertiesForKeys: nil,
				options: .skipsHiddenFiles
			)
			
			for folderURL in folderContents {
				guard folderURL.hasDirectoryPath else { continue }
				
				let certName = folderURL.lastPathComponent
				
				let p12Url = folderURL.appendingPathComponent("cert.p12")
				let provisionUrl = folderURL.appendingPathComponent("cert.mobileprovision")
				let passwordUrl = folderURL.appendingPathComponent("cert.txt")
				
				guard
					FileManager.default.fileExists(atPath: p12Url.path),
					FileManager.default.fileExists(atPath: provisionUrl.path),
					FileManager.default.fileExists(atPath: passwordUrl.path)
				else {
					LoggingManager.warning("Skipping \(certName): missing required files", category: "Certificates")
					continue
				}
				
				let password = try String(contentsOf: passwordUrl, encoding: .utf8)
				
				FR.handleCertificateFiles(
					p12URL: p12Url,
					provisionURL: provisionUrl,
					p12Password: password,
					certificateName: certName,
					isDefault: true
				) { _ in
					
				}
			}
			UserDefaults.standard.set(true, forKey: "portal.didImportDefaultCertificates")
		} catch {
			LoggingManager.error("Failed to list signing-assets: \(error)", category: "Certificates")
		}
	}

	func addUserCert() {
		UserCertificateImporter.addUserCert()
	}

}
