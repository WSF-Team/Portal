import Foundation
import CryptoKit
import Security
import OSLog

enum UserCertificateImporter {
	enum ImportError: LocalizedError {
		case bundleUnavailable
		case missingFile(kind: String, directory: String)
		case unreadableFile(String)
		case malformedProvision(String)
		case invalidP12(String)
		case incorrectPassword(String)
		case p12Rejected(String)
		case importFailed(Error)
		
		var errorDescription: String? {
			switch self {
			case .bundleUnavailable: "The app bundle resources could not be located"
			case .missingFile(let kind, let directory): "No \(kind) file found in \(directory)"
			case .unreadableFile(let name): "\(name) is empty or not readable"
			case .malformedProvision(let name): "\(name) is not a valid provisioning profile"
			case .invalidP12(let name): "\(name) is not valid PKCS#12 data"
			case .incorrectPassword(let name): "None of the bundled passwords unlock \(name)"
			case .p12Rejected(let name): "\(name) could not be unlocked (wrong password or corrupt file)"
			case .importFailed(let error): "Import failed: \(error.localizedDescription)"
			}
		}
	}
	
	private struct Credentials {
		var passwords: [String] = []
		var nickname: String?
	}
	
	private struct BundledCertificate {
		let directory: String
		let p12URL: URL
		let provisionURL: URL
		let p12Data: Data
		let provisionData: Data
		let profileName: String
		let credentials: Credentials
	}
	
	private struct StoredCertificate {
		let uuid: String
		let importedCert: Bool
		let p12Data: Data?
		let provisionData: Data?
		
		func matches(_ bundled: BundledCertificate) -> Bool {
			p12Data == bundled.p12Data && provisionData == bundled.provisionData
		}
	}
	
	private static let _excludedNames: Set<String> = ["Frameworks", "PlugIns", "_CodeSignature", "SC_Info", "signing-assets"]
	private static let _excludedExtensions: Set<String> = ["lproj", "bundle", "framework", "momd", "storyboardc", "appex", "app"]
	private static let _passwordKeys: Set<String> = ["password", "p12password", "passphrase", "pass"]
	private static let _nicknameKeys: Set<String> = ["name", "nickname"]
	
	@MainActor private static var _isImporting = false
	
	@MainActor
	static func addUserCert() {
		guard !_isImporting else { return }
		_isImporting = true
		
		Task.detached(priority: .userInitiated) {
			do {
				try await _syncCertificates()
			} catch {
				Logger.misc.error("User certificate: \(error.localizedDescription)")
			}
			
			await MainActor.run { _isImporting = false }
		}
	}
	
	private static func _syncCertificates() async throws {
		let directories = try _certificateDirectories()
		guard !directories.isEmpty else {
			Logger.misc.info("No injected user certificate directory in the app bundle")
			return
		}
		
		var bundled: [BundledCertificate] = []
		var hasUnreadableDirectory = false
		
		for directory in directories {
			do {
				bundled.append(try _loadCertificate(in: directory))
			} catch {
				hasUnreadableDirectory = true
				Logger.misc.error("User certificate (\(_label(for: directory))): \(error.localizedDescription)")
			}
		}
		
		let previousSelection = await _selectedUUID()
		var stored = await _storedCertificates()
		
		let stale = stored.filter { cert in cert.importedCert && !bundled.contains(where: cert.matches) }
		if hasUnreadableDirectory, !stale.isEmpty {
			Logger.misc.warning("User certificate: keeping \(stale.count) previously imported certificate(s) because a bundled directory could not be read")
		} else if !stale.isEmpty {
			await _remove(stale)
			stored = await _storedCertificates()
			Logger.misc.info("User certificate: removed \(stale.count) imported certificate(s) no longer in the app bundle")
		}
		
		var firstAdded: BundledCertificate?
		
		for certificate in bundled {
			if let existing = stored.first(where: { $0.matches(certificate) }) {
				if !existing.importedCert {
					await _markImported(existing)
					Logger.misc.info("User certificate (\(certificate.directory)): already in the certificate store, marked as imported")
				}
				continue
			}
			
			do {
				try await _importCertificate(certificate)
				stored = await _storedCertificates()
				firstAdded = firstAdded ?? certificate
			} catch {
				Logger.misc.error("User certificate (\(certificate.directory)): \(error.localizedDescription)")
			}
		}
		
		await _updateSelection(previous: previousSelection, added: firstAdded)
	}
	
	private static func _certificateDirectories() throws -> [URL] {
		guard let root = Bundle.main.resourceURL else {
			throw ImportError.bundleUnavailable
		}
		
		let topLevel = _subdirectories(of: root)
		return (topLevel + topLevel.flatMap(_subdirectories)).filter { directory in
			_files(in: directory).contains { ["p12", "mobileprovision"].contains($0.pathExtension.lowercased()) }
		}
	}
	
	private static func _subdirectories(of url: URL) -> [URL] {
		_contents(of: url).filter {
			$0.hasDirectoryPath
			&& !_excludedNames.contains($0.lastPathComponent)
			&& !_excludedExtensions.contains($0.pathExtension.lowercased())
		}
	}
	
	private static func _files(in url: URL) -> [URL] {
		_contents(of: url).filter { !$0.hasDirectoryPath }
	}
	
	private static func _contents(of url: URL) -> [URL] {
		((try? FileManager.default.contentsOfDirectory(
			at: url,
			includingPropertiesForKeys: [.isDirectoryKey],
			options: .skipsHiddenFiles
		)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
	}
	
	private static func _label(for directory: URL) -> String {
		let parent = directory.deletingLastPathComponent()
		guard parent.standardizedFileURL != Bundle.main.resourceURL?.standardizedFileURL else {
			return directory.lastPathComponent
		}
		return "\(parent.lastPathComponent)/\(directory.lastPathComponent)"
	}
	
	private static func _loadCertificate(in directory: URL) throws -> BundledCertificate {
		let label = _label(for: directory)
		let files = _files(in: directory)
		
		guard let p12URL = files.first(where: { $0.pathExtension.lowercased() == "p12" }) else {
			throw ImportError.missingFile(kind: ".p12", directory: label)
		}
		guard let provisionURL = files.first(where: { $0.pathExtension.lowercased() == "mobileprovision" }) else {
			throw ImportError.missingFile(kind: ".mobileprovision", directory: label)
		}
		
		let p12Data = try _read(p12URL)
		let provisionData = try _read(provisionURL)
		
		guard let profile = CertificateReader(provisionURL).decoded else {
			throw ImportError.malformedProvision(provisionURL.lastPathComponent)
		}
		if profile.ExpirationDate < Date() {
			Logger.misc.warning("User certificate (\(label)): provisioning profile expired on \(profile.ExpirationDate)")
		}
		
		var credentials = _credentials(from: files)
		if credentials.nickname == nil, label != directory.lastPathComponent {
			credentials.nickname = directory.lastPathComponent
		}
		
		return BundledCertificate(
			directory: label,
			p12URL: p12URL,
			provisionURL: provisionURL,
			p12Data: p12Data,
			provisionData: provisionData,
			profileName: profile.Name,
			credentials: credentials
		)
	}
	
	private static func _importCertificate(_ certificate: BundledCertificate) async throws {
		let password = try _resolvePassword(
			certificate.credentials,
			p12URL: certificate.p12URL,
			p12Data: certificate.p12Data,
			provisionURL: certificate.provisionURL,
			directory: certificate.directory
		)
		
		let error: Error? = await withCheckedContinuation { continuation in
			FR.handleCertificateFiles(
				p12URL: certificate.p12URL,
				provisionURL: certificate.provisionURL,
				p12Password: password,
				certificateName: certificate.credentials.nickname ?? "",
				importedCert: true
			) { continuation.resume(returning: $0) }
		}
		if let error {
			throw ImportError.importFailed(error)
		}
		
		Logger.misc.info("User certificate (\(certificate.directory)): imported \(certificate.profileName)")
	}
	
	private static func _read(_ url: URL) throws -> Data {
		guard
			FileManager.default.isReadableFile(atPath: url.path),
			let data = try? Data(contentsOf: url),
			!data.isEmpty
		else {
			throw ImportError.unreadableFile(url.lastPathComponent)
		}
		return data
	}
	
	private static func _credentials(from files: [URL]) -> Credentials {
		var credentials = Credentials()
		
		let textFiles = files
			.filter { $0.pathExtension.lowercased() == "txt" }
			.sorted { $0.lastPathComponent.lowercased().contains("pass") && !$1.lastPathComponent.lowercased().contains("pass") }
		
		for file in textFiles {
			guard let contents = try? String(contentsOf: file, encoding: .utf8) else {
				Logger.misc.warning("User certificate: \(file.lastPathComponent) is not readable UTF-8 text")
				continue
			}
			credentials.passwords.append(contents.trimmingCharacters(in: .newlines))
		}
		
		for file in files where ["json", "plist"].contains(file.pathExtension.lowercased()) {
			guard
				let data = try? Data(contentsOf: file),
				let object = file.pathExtension.lowercased() == "json"
					? try? JSONSerialization.jsonObject(with: data)
					: try? PropertyListSerialization.propertyList(from: data, format: nil),
				let dictionary = object as? [String: Any]
			else {
				Logger.misc.warning("User certificate: \(file.lastPathComponent) is not a readable configuration dictionary")
				continue
			}
			
			for (key, value) in dictionary {
				guard let value = value as? String else { continue }
				if _passwordKeys.contains(key.lowercased()) {
					credentials.passwords.append(value)
				} else if _nicknameKeys.contains(key.lowercased()), !value.isEmpty {
					credentials.nickname = value
				}
			}
		}
		
		return credentials
	}
	
	private static func _resolvePassword(
		_ credentials: Credentials,
		p12URL: URL,
		p12Data: Data,
		provisionURL: URL,
		directory: String
	) throws -> String {
		for password in [""] + credentials.passwords {
			if FR.checkPasswordForCertificate(for: p12URL, with: password, using: provisionURL) {
				return password
			}
		}
		
		let failure = _p12Failure(p12Data, password: credentials.passwords.first ?? "", name: p12URL.lastPathComponent)
		if credentials.passwords.isEmpty, case .invalidP12 = failure {
			throw failure
		}
		if credentials.passwords.isEmpty {
			throw ImportError.missingFile(kind: "password or configuration", directory: directory)
		}
		throw failure
	}
	
	private static func _p12Failure(_ data: Data, password: String, name: String) -> ImportError {
		guard data.first == 0x30 else {
			return .invalidP12(name)
		}
		
		#if targetEnvironment(macCatalyst)
		return .p12Rejected(name)
		#else
		var items: CFArray?
		let options = [kSecImportExportPassphrase as String: password] as CFDictionary
		switch SecPKCS12Import(data as CFData, options, &items) {
		case errSecDecode: return .invalidP12(name)
		case errSecAuthFailed: return .incorrectPassword(name)
		default: return .p12Rejected(name)
		}
		#endif
	}
	
	@MainActor
	private static func _storedCertificates() -> [StoredCertificate] {
		Storage.shared.getAllCertificates().compactMap { cert in
			guard let uuid = cert.uuid else { return nil }
			return StoredCertificate(
				uuid: uuid,
				importedCert: cert.importedCert,
				p12Data: Storage.shared.getFile(.certificate, from: cert).flatMap { try? Data(contentsOf: $0) },
				provisionData: Storage.shared.getFile(.provision, from: cert).flatMap { try? Data(contentsOf: $0) }
			)
		}
	}
	
	@MainActor
	private static func _selectedUUID() -> String? {
		Storage.shared.getCertificate(for: UserDefaults.standard.integer(forKey: "portal.selectedCert"))?.uuid
	}
	
	@MainActor
	private static func _remove(_ certificates: [StoredCertificate]) {
		let uuids = Set(certificates.map(\.uuid))
		for cert in Storage.shared.getAllCertificates() where uuids.contains(cert.uuid ?? "") {
			Storage.shared.deleteCertificate(for: cert, allowingImported: true)
		}
	}
	
	@MainActor
	private static func _markImported(_ certificate: StoredCertificate) {
		Storage.shared.getAllCertificates().first { $0.uuid == certificate.uuid }?.importedCert = true
		Storage.shared.saveContext()
	}
	
	@MainActor
	private static func _updateSelection(previous: String?, added: BundledCertificate?) {
		let certs = Storage.shared.getAllCertificates()
		let stored = _storedCertificates()
		
		let previousIndex = previous.flatMap { uuid in certs.firstIndex { $0.uuid == uuid } }
		let addedIndex = added.flatMap { added in
			stored.first { $0.matches(added) }.flatMap { match in certs.firstIndex { $0.uuid == match.uuid } }
		}
		
		let index: Int
		if let previousIndex, addedIndex == nil || certs[previousIndex].importedCert {
			index = previousIndex
		} else {
			index = addedIndex ?? certs.firstIndex(where: \.importedCert) ?? 0
		}
		
		UserDefaults.standard.set(index, forKey: "portal.selectedCert")
	}
}
