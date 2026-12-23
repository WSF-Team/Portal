import Foundation
import Security
import OSLog

enum UserCertificateImporter {
	enum ImportError: LocalizedError {
		case missingFile(kind: String, directory: String)
		case unreadableFile(String)
		case malformedProvision(String)
		case invalidP12(String, OSStatus?)
		case incorrectPassword(String, OSStatus?)
		case p12Rejected(String, OSStatus?)
		case importFailed(Error)
		case notPersisted(String)
		
		var errorDescription: String? {
			switch self {
			case .missingFile(let kind, let directory): "No \(kind) found in \(directory)"
			case .unreadableFile(let name): "\(name) is empty or not readable"
			case .malformedProvision(let name): "\(name) is not a valid provisioning profile"
			case .invalidP12(let name, let status): "\(name) is not valid PKCS#12 data\(_describe(status))"
			case .incorrectPassword(let name, let status): "The bundled password does not unlock \(name)\(_describe(status))"
			case .p12Rejected(let name, let status): "\(name) could not be unlocked\(_describe(status))"
			case .importFailed(let error): "Import failed: \(error.localizedDescription)"
			case .notPersisted(let name): "\(name) was imported but is missing from the certificate store"
			}
		}
		
		private func _describe(_ status: OSStatus?) -> String {
			status.map { " (OSStatus \($0))" } ?? ""
		}
	}
	
	private struct BundledCertificate {
		let label: String
		let p12URL: URL
		let provisionURL: URL
		let p12Data: Data
		let provisionData: Data
		let profile: Certificate
		let passwords: [String]
		let nickname: String?
	}
	
	private struct StoredCertificate {
		let uuid: String
		let importedCert: Bool
		let hasPassword: Bool
		let p12Data: Data?
		let provisionData: Data?
		
		func matches(_ bundled: BundledCertificate) -> Bool {
			p12Data == bundled.p12Data && provisionData == bundled.provisionData
		}
	}
	
	private struct PKCS12Result {
		let status: OSStatus
		let certificate: Data?
	}
	
	private static let _excludedNames: Set<String> = ["Frameworks", "PlugIns", "_CodeSignature", "SC_Info", "signing-assets", "Watch", "Extensions"]
	private static let _excludedExtensions: Set<String> = ["lproj", "bundle", "framework", "momd", "storyboardc", "appex", "app", "xcassets"]
	private static let _passwordKeys: Set<String> = ["password", "p12password", "passphrase", "pass"]
	private static let _nicknameKeys: Set<String> = ["name", "nickname"]
	
	@MainActor private static var _isImporting = false
	
	@MainActor
	static func addUserCert() {
		guard !_isImporting else {
			_log("Import already in progress, skipping")
			return
		}
		_isImporting = true
		
		Task.detached(priority: .userInitiated) {
			await _syncCertificates()
			await MainActor.run { _isImporting = false }
		}
	}
	
	private static func _log(_ message: String, type: OSLogType = .info) {
		if type == .error || type == .fault {
			LoggingManager.error("[UserCert] \(message)", category: "Certificates")
		} else if type == .debug {
			LoggingManager.verbose("[UserCert] \(message)", category: "Certificates")
		} else {
			LoggingManager.info("[UserCert] \(message)", category: "Certificates")
		}
	}
	
	private static func _syncCertificates() async {
		_log("Bundle: \(Bundle.main.bundleURL.path)")
		
		var bundled: [BundledCertificate] = []
		var hasUnreadableDirectory = false
		var foundDirectory = false
		
		for (container, directory) in _certificateDirectories() {
			foundDirectory = true
			do {
				bundled.append(try _loadCertificate(in: directory, container: container))
			} catch {
				hasUnreadableDirectory = true
				_log("\(_label(directory, in: container)): \(error.localizedDescription)", type: .error)
			}
		}
		
		guard foundDirectory else {
			_log("No injected certificate directory in the app bundle")
			return
		}
		
		let previousSelection = await _selectedUUID()
		var stored = await _storedCertificates()
		
		let stale = stored.filter { cert in cert.importedCert && !bundled.contains(where: cert.matches) }
		if hasUnreadableDirectory, !stale.isEmpty {
			_log("Keeping \(stale.count) previously imported certificate(s) because a bundled directory could not be read", type: .error)
		} else if !stale.isEmpty {
			await _remove(stale)
			stored = await _storedCertificates()
			_log("Removed \(stale.count) imported certificate(s) no longer in the app bundle")
		}
		
		var firstAdded: BundledCertificate?
		
		for certificate in bundled {
			if let existing = stored.first(where: { $0.matches(certificate) }) {
				if !existing.importedCert {
					await _markImported(existing)
				}
				_log("\(certificate.label): already imported, nothing to do")
				continue
			}
			
			do {
				try await _importCertificate(certificate)
				stored = await _storedCertificates()
				firstAdded = firstAdded ?? certificate
			} catch {
				_log("\(certificate.label): \(error.localizedDescription)", type: .error)
			}
		}
		
		await _updateSelection(previous: previousSelection, added: firstAdded)
	}
	
	private static func _certificateDirectories() -> [(container: URL, directory: URL)] {
		var roots = [Bundle.main.bundleURL]
		if let resources = Bundle.main.resourceURL, resources.standardizedFileURL != roots[0].standardizedFileURL {
			roots.append(resources)
		}
		
		var result: [(container: URL, directory: URL)] = []
		
		for root in roots {
			_log("Searching bundle root: \(root.path)")
			
			for candidate in _subdirectories(of: root) {
				_log("Candidate directory: \(candidate.lastPathComponent)")
				
				let directories = ([candidate] + _subdirectories(of: candidate)).filter { !_certificateFiles(in: $0).isEmpty }
				guard !directories.isEmpty else { continue }
				
				_log("UDID directory found: \(candidate.lastPathComponent) (name is a device UDID: \(_isUDID(candidate.lastPathComponent)))")
				_log("password.txt found: \(_passwordFile(in: candidate) != nil)")
				_log("Distribution found: \(directories.contains { $0.lastPathComponent.lowercased() == "distribution" })")
				
				result += directories.map { (candidate, $0) }
			}
		}
		
		return result
	}
	
	private static func _isUDID(_ name: String) -> Bool {
		name.range(of: "^([0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})$", options: .regularExpression) != nil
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
	
	private static func _certificateFiles(in url: URL) -> [URL] {
		_files(in: url).filter {
			["p12", "mobileprovision"].contains($0.pathExtension.lowercased())
			&& $0.lastPathComponent.lowercased() != "embedded.mobileprovision"
		}
	}
	
	private static func _passwordFile(in url: URL) -> URL? {
		_files(in: url).first { $0.lastPathComponent.lowercased() == "password.txt" }
	}
	
	private static func _contents(of url: URL) -> [URL] {
		((try? FileManager.default.contentsOfDirectory(
			at: url,
			includingPropertiesForKeys: [.isDirectoryKey],
			options: .skipsHiddenFiles
		)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
	}
	
	private static func _label(_ directory: URL, in container: URL) -> String {
		directory == container
			? container.lastPathComponent
			: "\(container.lastPathComponent)/\(directory.lastPathComponent)"
	}
	
	private static func _loadCertificate(in directory: URL, container: URL) throws -> BundledCertificate {
		let label = _label(directory, in: container)
		let files = _certificateFiles(in: directory)
		
		let p12URL = files.first { $0.pathExtension.lowercased() == "p12" }
		let provisionURL = files.first { $0.pathExtension.lowercased() == "mobileprovision" }
		_log("\(label): P12 found: \(p12URL?.lastPathComponent ?? "none")")
		_log("\(label): Provisioning profile found: \(provisionURL?.lastPathComponent ?? "none")")
		
		guard let p12URL else {
			throw ImportError.missingFile(kind: ".p12 file", directory: label)
		}
		guard let provisionURL else {
			throw ImportError.missingFile(kind: ".mobileprovision file", directory: label)
		}
		
		let p12Data = try _read(p12URL)
		let provisionData = try _read(provisionURL)
		
		let profile = CertificateReader(provisionURL).decoded
		_log("\(label): Profile parsed: \(profile != nil)")
		guard let profile else {
			throw ImportError.malformedProvision(provisionURL.lastPathComponent)
		}
		if profile.ExpirationDate < Date() {
			_log("\(label): provisioning profile expired on \(profile.ExpirationDate)", type: .error)
		}
		
		var passwords: [String] = []
		var nickname: String?
		for folder in directory == container ? [directory] : [directory, container] {
			let credentials = _credentials(in: folder)
			passwords += credentials.passwords
			nickname = nickname ?? credentials.nickname
		}
		_log("\(label): Password loaded: \(!passwords.isEmpty)")
		
		let siblings = _subdirectories(of: container).filter { !_certificateFiles(in: $0).isEmpty }
		if nickname == nil, directory != container, siblings.count > 1 {
			nickname = directory.lastPathComponent
		}
		
		return BundledCertificate(
			label: label,
			p12URL: p12URL,
			provisionURL: provisionURL,
			p12Data: p12Data,
			provisionData: provisionData,
			profile: profile,
			passwords: passwords,
			nickname: nickname
		)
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
	
	private static func _credentials(in directory: URL) -> (passwords: [String], nickname: String?) {
		var passwords: [String] = []
		var nickname: String?
		let files = _files(in: directory)
		
		let textFiles = files
			.filter { $0.pathExtension.lowercased() == "txt" }
			.sorted { $0.lastPathComponent.lowercased() == "password.txt" && $1.lastPathComponent.lowercased() != "password.txt" }
		
		for file in textFiles {
			guard let contents = try? String(contentsOf: file, encoding: .utf8) else {
				_log("\(file.lastPathComponent) is not readable UTF-8 text", type: .error)
				continue
			}
			let raw = contents.hasPrefix("\u{FEFF}") ? String(contents.dropFirst()) : contents
			let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
			passwords.append(trimmed)
			
			let newlinesOnly = raw.trimmingCharacters(in: .newlines)
			if newlinesOnly != trimmed {
				passwords.append(newlinesOnly)
			}
		}
		
		for file in files where ["json", "plist"].contains(file.pathExtension.lowercased()) {
			guard
				let data = try? Data(contentsOf: file),
				let object = file.pathExtension.lowercased() == "json"
					? try? JSONSerialization.jsonObject(with: data)
					: try? PropertyListSerialization.propertyList(from: data, format: nil),
				let dictionary = object as? [String: Any]
			else {
				_log("\(file.lastPathComponent) is not a readable configuration dictionary", type: .error)
				continue
			}
			
			for (key, value) in dictionary {
				guard let value = value as? String else { continue }
				if _passwordKeys.contains(key.lowercased()) {
					passwords.append(value)
				} else if _nicknameKeys.contains(key.lowercased()), !value.isEmpty {
					nickname = value
				}
			}
		}
		
		return (passwords, nickname)
	}
	
	private static func _importCertificate(_ certificate: BundledCertificate) async throws {
		let label = certificate.label
		let p12Name = certificate.p12URL.lastPathComponent
		
		let password = ([""] + certificate.passwords).first {
			FR.checkPasswordForCertificate(for: certificate.p12URL, with: $0, using: certificate.provisionURL)
		}
		_log("\(label): Password accepted by signer: \(password != nil)")
		
		let pkcs12 = _importPKCS12(certificate.p12Data, password: password ?? certificate.passwords.first ?? "")
		if let pkcs12 {
			_log("\(label): PKCS12 import status: \(pkcs12.status) (\(_statusMessage(pkcs12.status)))")
			_log("\(label): Identity extracted: \(pkcs12.certificate != nil)")
		} else {
			_log("\(label): PKCS12 import status: skipped (in-memory import unavailable on this system)")
		}
		
		guard let password else {
			if certificate.passwords.isEmpty, certificate.p12Data.first == 0x30, pkcs12?.status != errSecDecode {
				throw ImportError.missingFile(kind: "password.txt", directory: label)
			}
			if certificate.p12Data.first != 0x30 || pkcs12?.status == errSecDecode {
				throw ImportError.invalidP12(p12Name, pkcs12?.status)
			}
			if pkcs12 == nil || pkcs12?.status == errSecAuthFailed {
				throw ImportError.incorrectPassword(p12Name, pkcs12?.status)
			}
			throw ImportError.p12Rejected(p12Name, pkcs12?.status)
		}
		
		if let identity = pkcs12?.certificate, let developerCertificates = certificate.profile.DeveloperCertificates {
			_log("\(label): Identity is listed in the provisioning profile: \(developerCertificates.contains(identity))")
		}
		
		_log("\(label): Saving certificate...")
		
		let error: Error? = await withCheckedContinuation { continuation in
			FR.handleCertificateFiles(
				p12URL: certificate.p12URL,
				provisionURL: certificate.provisionURL,
				p12Password: password,
				certificateName: certificate.nickname ?? "",
				importedCert: true
			) { continuation.resume(returning: $0) }
		}
		if let error {
			throw ImportError.importFailed(error)
		}
		
		guard let saved = await _storedCertificates().first(where: { $0.matches(certificate) }) else {
			throw ImportError.notPersisted(p12Name)
		}
		
		_log("\(label): Certificate registered successfully (\(certificate.profile.Name), store id \(saved.uuid), password stored: \(saved.hasPassword))")
	}
	
	private static func _importPKCS12(_ data: Data, password: String) -> PKCS12Result? {
		var options: [String: Any] = [kSecImportExportPassphrase as String: password]
		
		#if targetEnvironment(macCatalyst)
		guard #available(macCatalyst 18.0, *) else { return nil }
		options[kSecImportToMemoryOnly as String] = true
		#endif
		
		var items: CFArray?
		let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
		
		var certificate: Data?
		if
			status == errSecSuccess,
			let first = (items as? [[String: Any]])?.first,
			let identity = first[kSecImportItemIdentity as String]
		{
			var secCertificate: SecCertificate?
			if SecIdentityCopyCertificate(identity as! SecIdentity, &secCertificate) == errSecSuccess, let secCertificate {
				certificate = SecCertificateCopyData(secCertificate) as Data
			}
		}
		
		return PKCS12Result(status: status, certificate: certificate)
	}
	
	private static func _statusMessage(_ status: OSStatus) -> String {
		switch status {
		case errSecSuccess: "success"
		case errSecAuthFailed: "incorrect password"
		case errSecDecode: "malformed PKCS#12 data"
		case errSecPkcs12VerifyFailure: "PKCS#12 MAC verification failed"
		default: (SecCopyErrorMessageString(status, nil) as String?) ?? "unknown error"
		}
	}
	
	@MainActor
	private static func _storedCertificates() -> [StoredCertificate] {
		Storage.shared.getAllCertificates().compactMap { cert in
			guard let uuid = cert.uuid else { return nil }
			return StoredCertificate(
				uuid: uuid,
				importedCert: cert.importedCert,
				hasPassword: cert.password != nil,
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
		_log("Selected certificate index: \(index) of \(certs.count)")
	}
}
