import Foundation
import ZsignC
import LegacyKit
import LegacyRuntime
import SWCompression
import UIKit
import OSLog

final class SigningHandler: NSObject {
	struct Result {
		let uuid: String
		let appName: String?
		let appIdentifier: String?
		let appVersion: String?
		let appIcon: String?
	}

	private let _fileManager = FileManager.default
	private let _uuid = UUID().uuidString
	private var _movedAppPath: URL?
	private let _app: SigningAppSnapshot
	private var _options: Options
	private let _uniqueWorkDir: URL
	private let _certificate: SigningCertificateSnapshot?
	var appIcon: UIImage?
	var progressHandler: ((Double, String) async -> Void)?
	
	init(
		app: SigningAppSnapshot,
		options: Options = OptionsManager.shared.options,
		certificate: SigningCertificateSnapshot? = nil
	) {
		self._app = app
		self._options = options
		self._certificate = certificate
		self._uniqueWorkDir = _fileManager.temporaryDirectory
			.appendingPathComponent("PortalSigning_\(_uuid)", isDirectory: true)
		super.init()
	}
	
	func copy() async throws {
		guard let appUrl = _app.appDirectory else {
			throw SigningFileHandlerError.appNotFound
		}

		try _fileManager.createDirectoryIfNeeded(at: _uniqueWorkDir)
		
		let movedAppURL = _uniqueWorkDir.appendingPathComponent(appUrl.lastPathComponent)
		
		try _fileManager.copyItem(at: appUrl, to: movedAppURL)
		_movedAppPath = movedAppURL
		LoggingManager.info("[\(self._uuid)] Copied app to: \(movedAppURL.path)", category: "Signing")
		LoggingManager.verbose("[\(self._uuid)] Source: \(appUrl.path)", category: "Signing")
	}
	
	func modify() async throws {
		guard let movedAppPath = _movedAppPath else {
			throw SigningFileHandlerError.appNotFound
		}
		
		await progressHandler?(0.3, "Modifying")
		let infoPlistURL = movedAppPath.appendingPathComponent("Info.plist")
		guard
			_fileManager.fileExists(atPath: infoPlistURL.path),
			let plistDictionary = NSDictionary(contentsOf: infoPlistURL),
			let infoDictionary = plistDictionary.mutableCopy() as? NSMutableDictionary
		else {
			LoggingManager.error("[\(self._uuid)] Missing or unreadable Info.plist at \(infoPlistURL.path)", category: "Signing")
			throw SigningFileHandlerError.infoPlistNotFound
		}
		LoggingManager.verbose("[\(self._uuid)] Loaded Info.plist", category: "Signing")
		
		if
			let identifier = _options.appIdentifier,
			let oldIdentifier = infoDictionary["CFBundleIdentifier"] as? String
		{
			try await _modifyPluginIdentifiers(old: oldIdentifier, new: identifier, for: movedAppPath)
		}
		
		try await _modifyDict(using: infoDictionary, with: _options, to: movedAppPath)
		
		if let icon = appIcon {
			try await _modifyDict(using: infoDictionary, for: icon, to: movedAppPath)
		}
		
		if let name = _options.appName {
			try await _modifyLocalesForName(name, for: movedAppPath)
		}
		
		if !_options.removeFiles.isEmpty {
			try await _removeFiles(for: movedAppPath, from: _options.removeFiles)
		}
		
		try await _removePresetFiles(for: movedAppPath)
		try await _removeWatchIfNeeded(for: movedAppPath)
		
		if _options.experiment_supportLiquidGlass {
			try await _locateMachosAndChangeToSDK26(for: movedAppPath)
		}
		
		if _options.experiment_replaceSubstrateWithEllekit {
			try await _inject(for: movedAppPath, with: _options)
		} else {
			if !_options.injectionFiles.isEmpty {
				try await _inject(for: movedAppPath, with: _options)
			}
		}
		
		try await _locateMachosAndFixupArm64eSlice(for: movedAppPath)
		
		if _options.legacyAppSupport {
			try await _prepareLegacySupport(for: movedAppPath)
		}

		// _prepareLegacySupport may have repointed _movedAppPath at the
		// compatibility-host bundle — everything below must operate on it.
		guard let signingAppPath = _movedAppPath else {
			throw SigningFileHandlerError.appNotFound
		}

		if _options.mergeEntitlements && _options.appEntitlementsFile == nil {
			try await _mergeEntitlements(for: signingAppPath, with: _options)
		}

		await progressHandler?(0.6, "Signing")
		let handler = ZsignHandler(appUrl: signingAppPath, options: _options, certificate: _certificate)
		try await handler.disinject()
		
		if
			_options.signingOption == .default || _options.signingOption == .appleAccount,
			_certificate != nil
		{
			LoggingManager.info("[\(self._uuid)] Signing app", category: "Signing")
			try await handler.sign()
		} else if _options.signingOption == .onlyModify {
			LoggingManager.info("[\(self._uuid)] Modify only, skipping signing", category: "Signing")
		} else {
			throw SigningFileHandlerError.missingCertifcate
		}
		
		await progressHandler?(0.85, "Finalizing")
		try await self.move()
		
		if let error = handler.hadError {
			throw error
		}
	}
	
	func move() async throws {
		guard let movedAppPath = _movedAppPath else {
			throw SigningFileHandlerError.appNotFound
		}
		
		var destinationURL = try await _directory()
		
		try _fileManager.createDirectoryIfNeeded(at: destinationURL)
		
		destinationURL = destinationURL.appendingPathComponent(movedAppPath.lastPathComponent)
		
		// Replace any old copy so the move never fails with "item already exists".
		try _fileManager.removeFileIfNeeded(at: destinationURL)
		try _fileManager.moveItem(at: movedAppPath, to: destinationURL)
		LoggingManager.info("[\(self._uuid)] Moved app to: \(destinationURL.path)", category: "Signing")
		
		try? _fileManager.removeItem(at: _uniqueWorkDir)
	}

	/// Reads the signed bundle details. Call this after `modify()` succeeds,
	/// then add the result to the database on the main thread.
	func output() -> Result {
		let directory = _fileManager.signed(_uuid)
		guard
			let appUrl = _fileManager.getPath(in: directory, for: "app"),
			let bundle = Bundle(url: appUrl)
		else {
			return Result(uuid: _uuid, appName: _app.name, appIdentifier: _app.identifier, appVersion: _app.version, appIcon: nil)
		}
		return Result(
			uuid: _uuid,
			appName: bundle.name,
			appIdentifier: bundle.bundleIdentifier,
			appVersion: bundle.version,
			appIcon: bundle.iconFileName
		)
	}
	
	private func _directory() async throws -> URL {
		_fileManager.signed(_uuid)
	}
	
	func clean() async throws {
		try _fileManager.removeFileIfNeeded(at: _uniqueWorkDir)
	}
}

extension SigningHandler {
	private func _modifyDict(using infoDictionary: NSMutableDictionary, with options: Options, to app: URL) async throws {
		if options.fileSharing { infoDictionary.setObject(true, forKey: "UISupportsDocumentBrowser" as NSCopying) }
		if options.itunesFileSharing { infoDictionary.setObject(true, forKey: "UIFileSharingEnabled" as NSCopying) }
		if options.proMotion { infoDictionary.setObject(true, forKey: "CADisableMinimumFrameDurationOnPhone" as NSCopying) }
		if options.gameMode { infoDictionary.setObject(true, forKey: "GCSupportsGameMode" as NSCopying)}
		if options.ipadFullscreen { infoDictionary.setObject(true, forKey: "UIRequiresFullScreen" as NSCopying) }
		if options.removeURLScheme { infoDictionary.removeObject(forKey: "CFBundleURLTypes") }
		
		if options.appAppearance != .default {
			infoDictionary.setObject(options.appAppearance.rawValue, forKey: "UIUserInterfaceStyle" as NSCopying)
		}
		if options.minimumAppRequirement != .default {
			infoDictionary.setObject(options.minimumAppRequirement.rawValue, forKey: "MinimumOSVersion" as NSCopying)
		}
		
		if options.experiment_disableLiquidGlass { infoDictionary.setObject(true, forKey: "UIDesignRequiresCompatibility" as NSCopying) }
		if options.experiment_supportLiquidGlass { infoDictionary.setObject(false, forKey: "UIDesignRequiresCompatibility" as NSCopying) }
		
		if infoDictionary["UISupportedDevices"] != nil {
			infoDictionary.removeObject(forKey: "UISupportedDevices")
		}
		
		if let customIdentifier = options.appIdentifier {
			infoDictionary.setObject(customIdentifier, forKey: "CFBundleIdentifier" as NSCopying)
		}
		if let customName = options.appName {
			infoDictionary.setObject(customName, forKey: "CFBundleDisplayName" as NSCopying)
			infoDictionary.setObject(customName, forKey: "CFBundleName" as NSCopying)
		}
		if let customVersion = options.appVersion {
			infoDictionary.setObject(customVersion, forKey: "CFBundleShortVersionString" as NSCopying)
			infoDictionary.setObject(customVersion, forKey: "CFBundleVersion" as NSCopying)
		}
		
		try infoDictionary.write(to: app.appendingPathComponent("Info.plist"))
	}
	
	private func _modifyDict(using infoDictionary: NSMutableDictionary, for image: UIImage, to app: URL) async throws {
		let imageSizes = [
			(width: 120, height: 120, name: "FRIcon60x60@2x.png"),
			(width: 152, height: 152, name: "FRIcon76x76@2x~ipad.png")
		]
		
		for imageSize in imageSizes {
			let resizedImage = image.resize(imageSize.width, imageSize.height)
			let imageData = resizedImage.pngData()
			let fileURL = app.appendingPathComponent(imageSize.name)
			
			try imageData?.write(to: fileURL)
		}
		
		let cfBundleIcons: [String: Any] = [
			"CFBundlePrimaryIcon": [
				"CFBundleIconFiles": ["FRIcon60x60"],
				"CFBundleIconName": "FRIcon"
			]
		]
		
		let cfBundleIconsIpad: [String: Any] = [
			"CFBundlePrimaryIcon": [
				"CFBundleIconFiles": ["FRIcon60x60", "FRIcon76x76"],
				"CFBundleIconName": "FRIcon"
			]
		]
		
		infoDictionary["CFBundleIcons"] = cfBundleIcons
		infoDictionary["CFBundleIcons~ipad"] = cfBundleIconsIpad
		
		try infoDictionary.write(to: app.appendingPathComponent("Info.plist"))
	}
	
	private func _modifyLocalesForName(_ name: String, for app: URL) async throws {
		let localizationBundles = try _fileManager
			.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)
			.filter { $0.pathExtension == "lproj" }
		
		localizationBundles.forEach { bundleURL in
			let plistURL = bundleURL.appendingPathComponent("InfoPlist.strings")
			
			guard
				_fileManager.fileExists(atPath: plistURL.path),
				let dictionary = NSMutableDictionary(contentsOf: plistURL)
			else {
				return
			}
			
			dictionary["CFBundleDisplayName"] = name
			dictionary.write(toFile: plistURL.path, atomically: true)
		}
	}
	
	private func _modifyPluginIdentifiers(
		old oldIdentifier: String,
		new newIdentifier: String,
		for app: URL
	) async throws {
		let pluginBundles = _enumerateFiles(at: app) {
			$0.hasSuffix(".app") || $0.hasSuffix(".appex")
		}
		
		for bundleURL in pluginBundles {
			let infoPlistURL = bundleURL.appendingPathComponent("Info.plist")
			
			guard let infoDict = NSDictionary(contentsOf: infoPlistURL)?.mutableCopy() as? NSMutableDictionary else {
				continue
			}
			
			var didChange = false
			
			if let oldValue = infoDict["CFBundleIdentifier"] as? String {
				let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
				if oldValue != newValue {
					infoDict["CFBundleIdentifier"] = newValue
					didChange = true
				}
			}
			
			if let oldValue = infoDict["WKCompanionAppBundleIdentifier"] as? String {
				let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
				if oldValue != newValue {
					infoDict["WKCompanionAppBundleIdentifier"] = newValue
					didChange = true
				}
			}
			if let extensionDict = (infoDict["NSExtension"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary {
				if
					let attributes = extensionDict["NSExtensionAttributes"] as? NSMutableDictionary,
					let oldValue = attributes["WKAppBundleIdentifier"] as? String
				{
					let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
					if oldValue != newValue {
						attributes["WKAppBundleIdentifier"] = newValue
						didChange = true
					}
				}
                
				if
					let oldValue = extensionDict["NSExtensionFileProviderDocumentGroup"] as? String
				{
					let newValue = oldValue.replacingOccurrences(of: oldIdentifier, with: newIdentifier)
					if oldValue != newValue {
						extensionDict["NSExtensionFileProviderDocumentGroup"] = newValue
						didChange = true
					}
				}
                
				infoDict["NSExtension"] = extensionDict
			}
			
			if didChange {
				infoDict.write(to: infoPlistURL, atomically: true)
			}
		}
	}
	
	private func _removePresetFiles(for app: URL) async throws {
		var files = [
			"_CodeSignature",
			"embedded.mobileprovision",
			"com.apple.WatchPlaceholder",
			"SignedByEsign"
		].map {
			app.appendingPathComponent($0)
		}
		
		await files += try _locateCodeSignatureDirectories(for: app)
		
		for file in files {
			try _fileManager.removeFileIfNeeded(at: file)
		}
	}
	
	private func _removeWatchIfNeeded(for app: URL) async throws {
		let watchDir = app.appendingPathComponent("Watch")
		guard _fileManager.fileExists(atPath: watchDir.path) else { return }
		
		let contents = try _fileManager.contentsOfDirectory(at: watchDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
		
		for app in contents where app.pathExtension == "app" {
			let infoPlist = app.appendingPathComponent("Info.plist")
			if !_fileManager.fileExists(atPath: infoPlist.path) {
				try? _fileManager.removeItem(at: app)
			}
		}
	}
	
	private func _removeFiles(for app: URL, from appendingComponent: [String]) async throws {
		let filesToRemove = appendingComponent.map {
			app.appendingPathComponent($0)
		}
		
		for url in filesToRemove {
			try _fileManager.removeFileIfNeeded(at: url)
		}
	}
	
	private func _inject(for app: URL, with options: Options) async throws {
		let handler = TweakHandler(app: app, options: options)
		try await handler.getInputFiles()
	}
	
	private func _locateMachosAndChangeToSDK26(for app: URL) async throws {
		if let url = Bundle(url: app)?.executableURL {
			LCPatchMachOForSDK26(app.appendingPathComponent(url.relativePath).relativePath)
		}
	}
	
	private func _locateCodeSignatureDirectories(for app: URL) async throws -> [URL] {
		_enumerateFiles(at: app) { $0.hasSuffix("_CodeSignature") }
	}
	
	private func _locateMachosAndFixupArm64eSlice(for app: URL) async throws {
		let machoFiles = _enumerateFiles(at: app) {
			$0.hasSuffix(".dylib") || $0.hasSuffix(".framework")
		}
		
		for fileURL in machoFiles {
			switch fileURL.pathExtension {
			case "dylib":
				LCPatchMachOFixupARM64eSlice(fileURL.path)
			case "framework":
				if
					let bundle = Bundle(url: fileURL),
					let execURL = bundle.executableURL
				{
					LCPatchMachOFixupARM64eSlice(execURL.path)
				}
			default:
				continue
			}
		}
	}
	
	private func _mergeEntitlements(for app: URL, with options: Options) async throws {
		guard let appBinPath = Bundle(url: app)?.executableURL else {
			throw SigningFileHandlerError.appNotFound
		}
		
		guard 
			let binaryProfile = LCGetMachOEntitlements(appBinPath.path),
			let binaryEntitlementsDict = (try? PropertyListSerialization.propertyList(
				from: binaryProfile,
				options: [],
				format: nil
			)) as? [String: Any]
		else {
			return
		}
		
		guard
			let cert = self._certificate,
			let ourEntitlements = cert.entitlements,
			let ourTeamIdentifier = cert.teamIdentifier,
			!ourTeamIdentifier.isEmpty
		else {
			LoggingManager.warning("[\(self._uuid)] Skipping entitlement merge: provisioning profile has no team identifier", category: "Signing")
			return
		}
		
		let ourBundleIdentifer = options.appIdentifier ?? _app.identifier
		
		var baseDictionary: [String: Any] = ourEntitlements.mapValues { $0.value }
		let additionsDictionary: [String: Any] = binaryEntitlementsDict

		
		if let ourBundleIdentifer {
			func replaceWildcards(in value: Any, with newAppID: String) -> Any {
				if let stringValue = value as? String {
					return stringValue.replacingOccurrences(of: "*", with: newAppID)
				} else if let arrayValue = value as? [Any] {
					return arrayValue.map { replaceWildcards(in: $0, with: newAppID) }
				} else if let dictValue = value as? [String: Any] {
					return dictValue.mapValues { replaceWildcards(in: $0, with: newAppID) }
				} else if let anyCodable = value as? AnyCodable {
					let substituted = replaceWildcards(in: anyCodable.value, with: newAppID)
					return AnyCodable(substituted)
				}
				return value
			}
			
			baseDictionary = baseDictionary.reduce(into: [:]) { result, entry in
				let (key, value) = entry

				if 
					key == "com.apple.developer.associated-domains" ||
					key == "application.identifier"
				{
					result[key] = value
					return
				}

				result[key] = replaceWildcards(
					in: value,
					with: ourBundleIdentifer
				)
			}
		}
		
		if let keychainGroups = additionsDictionary["keychain-access-groups"] as? [Any] {
			baseDictionary["keychain-access-groups"] = keychainGroups
		}
		
		let regex = try NSRegularExpression(pattern: "^[A-Z0-9]{10}\\.")
		
		if let groups = baseDictionary["keychain-access-groups"] as? [String] {
			let validGroups = groups.filter { group in
				let range = NSRange(location: 0, length: group.utf16.count)
				return regex.firstMatch(in: group, options: [], range: range) != nil
			}
			
			let updatedGroups = validGroups.map { group -> String in
				let range = NSRange(location: 0, length: group.utf16.count)
				if regex.firstMatch(in: group, options: [], range: range) != nil && group.count >= 11 {
					let suffix = group.suffix(from: group.index(group.startIndex, offsetBy: 11))
					return "\(ourTeamIdentifier).\(suffix)"
				}
				return group
			}
			
			baseDictionary["keychain-access-groups"] = updatedGroups
		}
		
		let plistData = try PropertyListSerialization.data(
			fromPropertyList: baseDictionary,
			format: .xml,
			options: 0
		)

		let tempEntitlementsURL = _uniqueWorkDir
			.appendingPathComponent(UUID().uuidString)
			.appendingPathExtension("plist")
		
		try plistData.write(to: tempEntitlementsURL, options: .atomic)
		
		_options.appEntitlementsFile = tempEntitlementsURL
	}
	
	private func _enumerateFiles(at base: URL, where predicate: (String) -> Bool) -> [URL] {
		guard let fileEnum = _fileManager.enumerator(atPath: base.path) else {
			return []
		}
		
		var results: [URL] = []
		
		while let file = fileEnum.nextObject() as? String {
			if predicate(file) {
				results.append(base.appendingPathComponent(file))
			}
		}
		
		return results
	}
}

enum SigningFileHandlerError: Error, LocalizedError {
	case appNotFound
	case infoPlistNotFound
	case missingCertifcate
	case disinjectFailed
	case signFailed
	case insufficientStorage
	case legacyUnsupported(String)
	case legacyRuntimeUnavailable

	var errorDescription: String? {
		switch self {
		case .appNotFound: "Unable to locate bundle path."
		case .infoPlistNotFound: "Unable to locate info.plist path."
		case .missingCertifcate: "No certificate was specified."
		case .disinjectFailed: "Removing mach-O load paths failed."
		case .signFailed: "Signing failed."
		case .insufficientStorage: "Not enough free storage to package this app."
		case .legacyUnsupported(let reason): "Legacy app cannot be prepared: \(reason)"
		case .legacyRuntimeUnavailable: "The LegacyKit runtime is not built. Run LegacyKit/Scripts/build-xcframework.sh."
		}
	}
}

extension SigningHandler {
	/// Analyzes the app for legacy (32-bit ARM) executables and, when Legacy
	/// App Support is enabled, embeds the guest payload so a compatibility
	/// host can launch it. Native ARM64 apps pass through untouched.
	private func _prepareLegacySupport(for appURL: URL) async throws {
		let analyzer = LKCompatibilityAnalyzer()
		let report = try analyzer.analyzeAppBundle(at: appURL)

		LoggingManager.info("[\(self._uuid)] LegacyKit analysis: \(report.status.rawValue)", category: "Signing")

		// Nothing to do for purely native apps.
		guard report.hasEmulatableSlice else {
			if !report.hasNativeSlice && !report.executables.isEmpty {
				throw SigningFileHandlerError.legacyUnsupported(
					"no ARM64 or emulatable ARM32 slice found"
				)
			}
			return
		}

		if report.status == .unsupported {
			let reasons = report.findings
				.filter { $0.severity == .error }
				.map(\.message)
				.joined(separator: "; ")
			throw SigningFileHandlerError.legacyUnsupported(
				reasons.isEmpty ? "unsupported dependencies" : reasons
			)
		}

		// Replace the guest's 32-bit executable with the ARM64 compatibility
		// host so iOS can install the signed bundle. The host embeds the guest
		// under LegacyResources/OriginalApplication and launches it through
		// the LegacyKit runtime.
		try await _installCompatibilityHost(for: appURL)
	}

	/// Stages an ARM64 compatibility-host .app containing the guest bundle
	/// and repoints `_movedAppPath` at it, so the rest of the signing
	/// pipeline (disinject, sign, move) operates on the host.
	private func _installCompatibilityHost(for appURL: URL) async throws {
		guard let hostResource = LegacyRuntimeResources.hostBinaryResource,
		      _fileManager.fileExists(atPath: hostResource.path) else {
			throw SigningFileHandlerError.legacyRuntimeUnavailable
		}

		// The host binary ships gzipped so no loose Mach-O sits inside
		// Portal's own bundle.
		let hostBinary = _uniqueWorkDir.appendingPathComponent("CompatibilityHost")
		let hostData = try GzipArchive.unarchive(archive: Data(contentsOf: hostResource))
		try hostData.write(to: hostBinary)
		try _fileManager.setAttributes(
			[.posixPermissions: 0o755], ofItemAtPath: hostBinary.path
		)

		let guestInfo = LegacyGuestMetadata.read(appBundleURL: appURL)
		let guestName = appURL.deletingPathExtension().lastPathComponent
		let staging = _uniqueWorkDir
			.appendingPathComponent("LegacyHost_\(self._uuid)", isDirectory: true)

		let builder = LKIPABuilder()
		let result = try builder.build(
			appBundleURL: appURL,
			host: .init(
				url: hostBinary,
				executableName: "CompatibilityHost",
				bundleIdentifier: guestInfo.bundleIdentifier ?? "com.legacykit.host",
				displayName: guestInfo.displayName ?? guestName
			),
			outputURL: _uniqueWorkDir.appendingPathComponent("host.ipa"),
			stagingDirectory: staging,
			configuration: .default,
			runtimeResourcesDirectory: nil,
			// The staged app is signed next; writing host.ipa here would only
			// duplicate the whole bundle and slow down packaging.
			writeIPA: false
		)

		let hostApp = result.appBundleURL

		// The Rust core reads bundled fonts as ./Fonts relative to the app
		// bundle (its working directory), and dylibs are embedded in the
		// host binary already.
		if let fontFiles = LegacyRuntimeResources.fontFilesDirectory,
		   _fileManager.fileExists(atPath: fontFiles.path) {
			let fontsDest = hostApp.appendingPathComponent("Fonts", isDirectory: true)
			try _fileManager.createDirectory(at: fontsDest, withIntermediateDirectories: true)
			for file in try _fileManager.contentsOfDirectory(atPath: fontFiles.path) {
				try _fileManager.copyItem(
					at: fontFiles.appendingPathComponent(file),
					to: fontsDest.appendingPathComponent(file)
				)
			}
		}
		if let optionsFile = LegacyRuntimeResources.defaultOptionsResource,
		   _fileManager.fileExists(atPath: optionsFile.path) {
			try? _fileManager.copyItem(
				at: optionsFile,
				to: hostApp.appendingPathComponent("DefaultOptions.txt")
			)
		}

		// Move the host app into the signing work dir and continue the
		// pipeline with it.
		let destination = _uniqueWorkDir.appendingPathComponent(hostApp.lastPathComponent)
		// The copied guest app in the work dir has the same name as the host
		// app. Remove it so the move replaces it instead of failing.
		try _fileManager.removeFileIfNeeded(at: destination)
		try _fileManager.moveItem(at: hostApp, to: destination)
		_movedAppPath = destination
		LoggingManager.info("[\(self._uuid)] Installed compatibility host at: \(destination.path)", category: "Signing")
	}
}
