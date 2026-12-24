import Foundation
import Combine
import UIKit

class Download: Identifiable, @unchecked Sendable {
	@Published var progress: Double = 0.0
	@Published var bytesDownloaded: Int64 = 0
	@Published var totalBytes: Int64 = 0
	@Published var unpackageProgress: Double = 0.0
	
	var overallProgress: Double {
		onlyArchiving
		? unpackageProgress
		: (0.3 * unpackageProgress) + (0.7 * progress)
	}
	
	var task: URLSessionDownloadTask?
	var resumeData: Data?
	
	let id: String
	let url: URL
	let fileName: String
	let onlyArchiving: Bool
	var sourceProvenance: SourceAppProvenance?
	/// UUID of the imported app this download created, set when the package is added to the database.
	var importedAppUUID: String?
	
	init(
		id: String,
		url: URL,
		onlyArchiving: Bool = false,
		sourceProvenance: SourceAppProvenance? = nil
	) {
		self.id = id
		self.url = url
		self.onlyArchiving = onlyArchiving
		self.sourceProvenance = sourceProvenance
		self.fileName = url.lastPathComponent
	}
}

class DownloadManager: NSObject, ObservableObject {
	static let shared = DownloadManager()
	
	@Published var downloads: [Download] = []
	
	/// Completion handler from `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
	var backgroundSessionCompletionHandler: (() -> Void)?
	
	var manualDownloads: [Download] {
		downloads.filter { isManualDownload($0.id) }
	}
	
	private var _session: URLSession!
	private static let _backgroundMapKey = "Portal.backgroundDownloads"
	
	#if !targetEnvironment(macCatalyst)
	private func _updateBackgroundAudioState() {
		if #unavailable(iOS 26.0) {
			if !downloads.isEmpty {
				BackgroundAudioManager.shared.start()
			} else {
				BackgroundAudioManager.shared.stop()
			}
		}
	}
	#endif
	
	override init() {
		super.init()
		_configureSession()
	}
	
	private func _configureSession() {
		let identifier = "\(Bundle.main.bundleIdentifier ?? "com.wsfteam.portal").downloads"
		let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
		configuration.sessionSendsLaunchEvents = true
		configuration.isDiscretionary = false
		configuration.waitsForConnectivity = true
		configuration.allowsCellularAccess = true
		_session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
	}
	
	private func _request(for url: URL) -> URLRequest {
		var request = URLRequest(url: url)
		request.allowsCellularAccess = RefreshDownloadsSettings.shared.allowsCellularDownloads
		return request
	}
	
	// MARK: - Persisted download IDs
	
	private func _rememberDownload(_ download: Download) {
		var map = UserDefaults.standard.dictionary(forKey: Self._backgroundMapKey) as? [String: String] ?? [:]
		map[download.id] = download.url.absoluteString
		UserDefaults.standard.set(map, forKey: Self._backgroundMapKey)
	}
	
	private func _forgetDownload(id: String) {
		var map = UserDefaults.standard.dictionary(forKey: Self._backgroundMapKey) as? [String: String] ?? [:]
		map.removeValue(forKey: id)
		UserDefaults.standard.set(map, forKey: Self._backgroundMapKey)
	}
	
	private func _resolveDownload(for downloadTask: URLSessionDownloadTask) -> Download? {
		if let existing = getDownloadTask(by: downloadTask) {
			return existing
		}
		let stored = UserDefaults.standard.dictionary(forKey: Self._backgroundMapKey) as? [String: String] ?? [:]
		let urlString = downloadTask.originalRequest?.url?.absoluteString
		let storedID = stored.first(where: { $0.value == urlString })?.key
		guard let url = downloadTask.originalRequest?.url ?? URL(string: stored[downloadTask.taskDescription ?? ""] ?? "") else {
			return nil
		}
		let id = downloadTask.taskDescription ?? storedID ?? "PortalDownload_\(UUID().uuidString)"
		if let existing = downloads.first(where: { $0.id == id }) {
			existing.task = downloadTask
			return existing
		}
		let download = Download(id: id, url: url)
		download.task = downloadTask
		downloads.append(download)
		return download
	}
	
	func startDownload(
		from url: URL,
		id: String = UUID().uuidString,
		sourceProvenance: SourceAppProvenance? = nil
	) -> Download {
		let requestHasSourceProvenance = sourceProvenance != nil
		if let existingDownload = downloads.first(where: {
			$0.url == url && ($0.sourceProvenance != nil) == requestHasSourceProvenance
		}) {
			resumeDownload(existingDownload)
			return existingDownload
		}
		
		let download = Download(id: id, url: url, sourceProvenance: sourceProvenance)
		
		let task = _session.downloadTask(with: _request(for: url))
		task.taskDescription = download.id
		download.task = task
		task.resume()
		
		downloads.append(download)
		_rememberDownload(download)
		#if !targetEnvironment(macCatalyst)
		Task { @MainActor in
			if #available(iOS 16.1, *) {
				await PortalLiveActivityManager.shared.start(downloadID: download.id, title: download.fileName)
			}
		}
		#endif
		PortalNotificationManager.shared.notifyDownloadStarted(download.fileName)
		
		#if !targetEnvironment(macCatalyst)
		_updateBackgroundAudioState()
		#endif
		
		return download
	}
	
	func startArchive(
		from url: URL,
		id: String = UUID().uuidString
	) -> Download {
		let download = Download(id: id, url: url, onlyArchiving: true)
		downloads.append(download)
		
		#if !targetEnvironment(macCatalyst)
		_updateBackgroundAudioState()
		#endif
		
		return download
	}
	
	func resumeDownload(_ download: Download) {
		if let resumeData = download.resumeData {
			let task = _session.downloadTask(withResumeData: resumeData)
			task.taskDescription = download.id
			download.task = task
			task.resume()
			_rememberDownload(download)
			
			#if !targetEnvironment(macCatalyst)
			_updateBackgroundAudioState()
			#endif
		} else if let url = download.task?.originalRequest?.url {
			let task = _session.downloadTask(with: _request(for: url))
			task.taskDescription = download.id
			download.task = task
			task.resume()
			_rememberDownload(download)
			
			#if !targetEnvironment(macCatalyst)
			_updateBackgroundAudioState()
			#endif
		}
	}
	
	func cancelDownload(_ download: Download) {
		download.task?.cancel()
		_forgetDownload(id: download.id)
		
		if let index = downloads.firstIndex(where: { $0.id == download.id }) {
			downloads.remove(at: index)
			#if !targetEnvironment(macCatalyst)
			Task { @MainActor in
				if #available(iOS 16.1, *) {
					await PortalLiveActivityManager.shared.finish(downloadID: download.id, succeeded: false)
				}
			}
			_updateBackgroundAudioState()
			#endif
		}
	}
	
	func isManualDownload(_ string: String) -> Bool {
		return string.contains("PortalManualDownload")
	}
	
	func getDownload(by id: String) -> Download? {
		return downloads.first(where: { $0.id == id })
	}
	
	func isDownloadCompleted(sourceVersionID: String?) -> Bool {
		guard let sourceVersionID else { return false }
		let completedIDs = UserDefaults.standard.stringArray(forKey: "Portal.completedSourceDownloads") ?? []
		return completedIDs.contains(sourceVersionID)
	}
	
	private func markDownloadCompleted(_ download: Download) {
		let sourceVersionID = download.sourceProvenance?.sourceVersionID ?? download.id
		var completedIDs = UserDefaults.standard.stringArray(forKey: "Portal.completedSourceDownloads") ?? []
		if !completedIDs.contains(sourceVersionID) {
			completedIDs.append(sourceVersionID)
			UserDefaults.standard.set(completedIDs, forKey: "Portal.completedSourceDownloads")
		}
		var dates = UserDefaults.standard.dictionary(forKey: "Portal.completedSourceDownloadDates") as? [String: Double] ?? [:]
		dates[sourceVersionID] = Date().timeIntervalSince1970
		UserDefaults.standard.set(dates, forKey: "Portal.completedSourceDownloadDates")
	}
	
	/// The time the last download for this app finished, if it finished on this device.
	func downloadCompletedDate(sourceVersionID: String?) -> Date? {
		guard let sourceVersionID else { return nil }
		let dates = UserDefaults.standard.dictionary(forKey: "Portal.completedSourceDownloadDates") as? [String: Double] ?? [:]
		guard let timestamp = dates[sourceVersionID] else { return nil }
		return Date(timeIntervalSince1970: timestamp)
	}
	
	func getDownloadIndex(by id: String) -> Int? {
		return downloads.firstIndex(where: { $0.id == id })
	}
	
	func getDownloadTask(by task: URLSessionDownloadTask) -> Download? {
		return downloads.first(where: { $0.task == task })
	}
}

extension DownloadManager: URLSessionDownloadDelegate {
	
	func handlePachageFile(url: URL, dl: Download) throws {
		DispatchQueue.main.async {
			let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "PortalImport")
			FR.handlePackageFile(url, download: dl) { err in
				DispatchQueue.main.async {
					UIApplication.shared.endBackgroundTask(backgroundTask)
				}
				if err != nil {
					let generator = UINotificationFeedbackGenerator()
					generator.notificationOccurred(.error)
				} else {
					self.markDownloadCompleted(dl)
					PortalNotificationManager.shared.notifyDownloadCompleted(dl.fileName, downloadURL: dl.url)
					self._autoSignIfNeeded(dl)
				}
				#if !targetEnvironment(macCatalyst)
				if let err {
					Task { @MainActor in
						if #available(iOS 16.1, *) {
							await PortalLiveActivityManager.shared.finish(downloadID: dl.id, succeeded: false)
						}
					}
					PortalNotificationManager.shared.notifyDownloadFailed(dl.fileName, error: err.localizedDescription, downloadURL: dl.url)
				}
				#endif
				
				DispatchQueue.main.async {
					if let err {
						let generator = UINotificationFeedbackGenerator()
						generator.notificationOccurred(.error)
						UIAlertController.showAlertWithOk(
							title: .localized("Import Failed"),
							message: err.localizedDescription
						)
					}
					
					self._forgetDownload(id: dl.id)
					if let index = DownloadManager.shared.getDownloadIndex(by: dl.id) {
						DownloadManager.shared.downloads.remove(at: index)
						
						#if !targetEnvironment(macCatalyst)
						self._updateBackgroundAudioState()
						#endif
					}
				}
			}
		}
	}
	
	/// Signs the imported app right away when the user turned on Auto Sign After Download.
	private func _autoSignIfNeeded(_ download: Download) {
		guard
			UserDefaults.standard.bool(forKey: "Portal.autoSignAfterDownload"),
			let uuid = download.importedAppUUID,
			let app = Storage.shared.getImportedApp(with: uuid),
			let certificate = Storage.shared.getCertificate(for: UserDefaults.standard.integer(forKey: "portal.selectedCert"))
		else { return }
		
		let options = OptionsManager.shared.options
		LoggingManager.info("Auto signing \(app.name ?? uuid) after download", category: "Signing")
		FR.signPackageFile(app, using: options, icon: nil, certificate: certificate) { error in
			if error == nil, options.post_installAppAfterSigned {
				DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
					NotificationCenter.default.post(name: Notification.Name("Portal.installApp"), object: nil)
				}
			}
		}
	}
	
	func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
		guard let download = _resolveDownload(for: downloadTask) else { return }
		
		let tempDirectory = FileManager.default.temporaryDirectory
		let customTempDir = tempDirectory.appendingPathComponent("PortalDownloads", isDirectory: true)
		
		do {
			try FileManager.default.createDirectoryIfNeeded(at: customTempDir)
			
			let suggestedFileName = downloadTask.response?.suggestedFilename ?? download.fileName
			let destinationURL = customTempDir.appendingPathComponent(suggestedFileName)
			
			try FileManager.default.removeFileIfNeeded(at: destinationURL)
			try FileManager.default.moveItem(at: location, to: destinationURL)
			
			try handlePachageFile(url: destinationURL, dl: download)
		} catch {
			print("Error handling downloaded file: \(error.localizedDescription)")
		}
	}
	
	func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
		guard let download = _resolveDownload(for: downloadTask) else { return }
		
		DispatchQueue.main.async {
			download.progress = totalBytesExpectedToWrite > 0
			? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
			: 0
			download.bytesDownloaded = totalBytesWritten
			download.totalBytes = totalBytesExpectedToWrite
			#if !targetEnvironment(macCatalyst)
			Task { @MainActor in
				if #available(iOS 16.1, *) {
					await PortalLiveActivityManager.shared.update(
						downloadID: download.id,
						progress: download.overallProgress,
						status: "Downloading",
						symbol: "arrow.down.circle.fill"
					)
				}
			}
			#endif
		}
	}
	
	func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
		guard
			let error,
			let downloadTask = task as? URLSessionDownloadTask,
			let download = _resolveDownload(for: downloadTask)
		else {
			return
		}
		
		DispatchQueue.main.async {
			self._forgetDownload(id: download.id)
			if let index = self.getDownloadIndex(by: download.id) {
				self.downloads.remove(at: index)
			}
			#if !targetEnvironment(macCatalyst)
			Task { @MainActor in
				if #available(iOS 16.1, *) {
					await PortalLiveActivityManager.shared.finish(downloadID: download.id, succeeded: false)
				}
			}
			self._updateBackgroundAudioState()
			#endif
			PortalNotificationManager.shared.notifyDownloadFailed(download.fileName, error: error.localizedDescription, downloadURL: download.url)
		}
	}
	
	func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
		DispatchQueue.main.async {
			DownloadManager.shared.backgroundSessionCompletionHandler?()
			DownloadManager.shared.backgroundSessionCompletionHandler = nil
		}
	}
}
