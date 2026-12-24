import Foundation
import OSLog
import Zip
import SwiftUI
import Zsign

final class AppFileHandler: NSObject, @unchecked Sendable {
	private let _fileManager = FileManager.default
	private let _uuid = UUID().uuidString
	private let _uniqueWorkDir: URL
	var uniqueWorkDirPayload: URL?

	private var _ipa: URL
	private let _install: Bool
	private let _download: Download?
	private let _sourceProvenance: SourceAppProvenance?
	
	init(
		file ipa: URL,
		install: Bool = false,
		download: Download? = nil,
		sourceProvenance: SourceAppProvenance? = nil
	) {
		self._ipa = ipa
		self._install = install
		self._download = download
		self._sourceProvenance = sourceProvenance ?? download?.sourceProvenance
		self._uniqueWorkDir = _fileManager.temporaryDirectory
			.appendingPathComponent("PortalImport_\(_uuid)", isDirectory: true)
		
		super.init()
	}
	
	func copy() async throws {
		try _fileManager.createDirectoryIfNeeded(at: _uniqueWorkDir)
		
		let destinationURL = _uniqueWorkDir.appendingPathComponent(_ipa.lastPathComponent)

		try _fileManager.removeFileIfNeeded(at: destinationURL)
		
		try _fileManager.copyItem(at: _ipa, to: destinationURL)
		_ipa = destinationURL
	}
	
	func extract() async throws {
		if _ipa.pathExtension == "ipa" {
			Zip.addCustomFileExtension("ipa")
		}
		if _ipa.pathExtension == "tipa" {
			Zip.addCustomFileExtension("tipa")
		}
		
		let download = self._download
		
		try await withCheckedThrowingContinuation { continuation in
			DispatchQueue.global(qos: .utility).async {
				do {
					do {
						try Zip.unzipFile(
							self._ipa,
							destination: self._uniqueWorkDir,
							overwrite: true,
							password: nil,
							progress: { progress in
								if let download = download {
									DispatchQueue.main.async {
										download.unpackageProgress = progress
										#if !targetEnvironment(macCatalyst)
										Task { @MainActor in
											if #available(iOS 16.1, *) {
												await PortalLiveActivityManager.shared.update(
													downloadID: download.id,
													progress: download.overallProgress,
													status: "Preparing",
													symbol: "shippingbox.fill"
												)
											}
										}
										#endif
									}
								}
							}
						)
					} catch {
						// Minizip rejects some valid archives (data descriptors,
						// prepended data, unusual flags). Retry with the tolerant
						// extractor before giving up.
						LoggingManager.warning("[\(self._uuid)] Zip.unzipFile failed (\(error)); trying tolerant extractor", category: "Import")
						try TolerantZipExtractor.extract(zipAt: self._ipa, to: self._uniqueWorkDir)
					}
					
					self.uniqueWorkDirPayload = self._uniqueWorkDir.appendingPathComponent("Payload")
					continuation.resume()
				} catch {
					continuation.resume(throwing: error)
				}
			}
		}
	}
	
	func move() async throws {
		guard let payloadURL = uniqueWorkDirPayload else {
			throw ImportedFileHandlerError.payloadNotFound
		}
		
		let destinationURL = try await _directory()
		
		guard _fileManager.fileExists(atPath: payloadURL.path) else {
			throw ImportedFileHandlerError.payloadNotFound
		}
		
		try _fileManager.moveItem(at: payloadURL, to: destinationURL)
		
		try? _fileManager.removeItem(at: _uniqueWorkDir)
	}
	
	func addAutoDylibs() async throws {
		let options = OptionsManager.shared.options
		let autoDylibs = options.autoDylibs.filter { _fileManager.fileExists(atPath: $0.path) }
		
		guard !autoDylibs.isEmpty else { return }
		
		let directory = try await _directory()
		guard
			let appURL = _fileManager.getPath(in: directory, for: "app"),
			let appexe = Bundle(url: appURL)?.executableURL
		else {
			return
		}
		
		for url in autoDylibs {
			var destinationURL = appURL
			var injectFolder = options.injectFolder
			
			if options.injectFolder == .frameworks {
				destinationURL = destinationURL.appendingPathComponent("Frameworks")
			}
			
			if options.injectPath == .rpath && options.injectFolder == .frameworks {
				injectFolder = .root
			}
			
			try _fileManager.createDirectoryIfNeeded(at: destinationURL)
			
			let dylibURL = destinationURL.appendingPathComponent(url.lastPathComponent)
			try _fileManager.removeFileIfNeeded(at: dylibURL)
			try _fileManager.copyItem(at: url, to: dylibURL)
			
			_ = Zsign.changeDylibPath(
				appExecutable: dylibURL.path,
				for: "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
				with: "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
			)
			_ = Zsign.injectDyLib(
				appExecutable: appexe.path,
				with: "\(options.injectPath.rawValue)\(injectFolder.rawValue)\(dylibURL.lastPathComponent)"
			)
		}
	}
	
	func addToDatabase() async throws {
		let app = try await _directory()
		
		guard let appUrl = _fileManager.getPath(in: app, for: "app") else {
			return
		}
		
		let bundle = Bundle(url: appUrl)
		
		Storage.shared.addImported(
			uuid: _uuid,
			source: _sourceProvenance?.sourceRepositoryURL,
			appName: bundle?.name,
			appIdentifier: bundle?.bundleIdentifier,
			appVersion: bundle?.version,
			appIcon: bundle?.iconFileName
		) { _ in }
		
		if let sourceProvenance = _sourceProvenance {
			Storage.shared.addSourceMetadata(
				for: _uuid,
				kind: .imported,
				provenance: sourceProvenance
			)
		}
		
		if let download = _download {
			download.importedAppUUID = _uuid
			#if !targetEnvironment(macCatalyst)
			if #available(iOS 16.1, *) {
				await PortalLiveActivityManager.shared.importedAppIsReady(appID: _uuid, downloadID: download.id)
			}
			#endif
		}
	}
	
	private func _directory() async throws -> URL {
		_fileManager.unsigned(_uuid)
	}
	
	func clean() async throws {
		try _fileManager.removeFileIfNeeded(at: _uniqueWorkDir)
	}
}

private enum ImportedFileHandlerError: Error {
	case payloadNotFound
}
