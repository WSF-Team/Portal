import Foundation
import UIKit.UIApplication
import Zip
import SwiftUI

final class ArchiveHandler: NSObject {
	@ObservedObject var viewModel: InstallerStatusViewModel
	
	private let _fileManager = FileManager.default
	private let _uuid = UUID().uuidString
	private var _payloadUrl: URL?
	
	private var _app: AppInfoPresentable
	private let _uniqueWorkDir: URL
	private let _activityID: String?
	
	init(app: AppInfoPresentable, viewModel: InstallerStatusViewModel, activityID: String? = nil) {
		self.viewModel = viewModel
		self._app = app
		self._activityID = activityID
		self._uniqueWorkDir = _fileManager.temporaryDirectory
			.appendingPathComponent("PortalInstall_\(_uuid)", isDirectory: true)
		
		super.init()
	}
	
	func move() async throws {
		guard let appUrl = Storage.shared.getAppDirectory(for: _app) else {
			throw SigningFileHandlerError.appNotFound
		}

		let appSize = _fileManager.directorySize(at: appUrl)
		let freeSpace = (try? URL.documentsDirectory.resourceValues(
			forKeys: [.volumeAvailableCapacityForImportantUsageKey]
		).volumeAvailableCapacityForImportantUsage) ?? .max
		if freeSpace < appSize * 2 + 512 * 1024 * 1024 {
			throw SigningFileHandlerError.insufficientStorage
		}

		let payloadUrl = _uniqueWorkDir.appendingPathComponent("Payload")
		let movedAppURL = payloadUrl.appendingPathComponent(appUrl.lastPathComponent)

		try _fileManager.createDirectoryIfNeeded(at: payloadUrl)

		try _fileManager.copyItem(at: appUrl, to: movedAppURL)
		_payloadUrl = payloadUrl
	}
	
	func archive() async throws -> URL {
		return try await Task.detached(priority: .background) { [self] in
			guard let payloadUrl = await self._payloadUrl else {
				throw SigningFileHandlerError.appNotFound
			}
			
			let zipUrl = self._uniqueWorkDir.appendingPathComponent("Archive.zip")
			let ipaUrl = self._uniqueWorkDir.appendingPathComponent("Archive.ipa")
			
			// Fast archiver: raw deflate level 1 in parallel instead of
			// single-threaded level 9 compression.
			try await FastZipArchiver.archive(
				payloadURL: payloadUrl,
				to: ipaUrl,
				workDirectory: self._uniqueWorkDir,
				progress: { progress in
					Task { @MainActor in
						self.viewModel.packageProgress = progress
						#if !targetEnvironment(macCatalyst)
						if #available(iOS 16.1, *), let activityID = self._activityID {
							await PortalLiveActivityManager.shared.update(downloadID: activityID, progress: self.viewModel.overallProgress, status: "Packaging", symbol: "shippingbox.fill")
						}
						#endif
					}
				}
			)
			
			return ipaUrl
		}.value
	}
	
	func moveToArchive(_ package: URL, shouldOpen: Bool = false) async throws -> URL? {
		let appendingString = "\(_app.name!)_\(_app.version!)_\(Int(Date().timeIntervalSince1970)).ipa"
		let dest = _fileManager.archives.appendingPathComponent(appendingString)
		
		try? _fileManager.moveItem(
			at: package,
			to: dest
		)
		
		if shouldOpen {
			await MainActor.run {
				UIApplication.open(FileManager.default.archives.toSharedDocumentsURL()!)
			}
		}
		
		return dest
	}
}
