import CoreData
import CoreFoundation
import Foundation
import Zip

@MainActor
enum PortalBackupManager {
	private static let _entityNames = ["AltSource", "CertificatePair", "Imported", "Signed", "AppSourceMetadata"]
	private static let _managedDirectories = ["Archives", "Signed", "Unsigned", "Certificates"]
	private static let _manifestName = "manifest.json"
	
	static func createBackup(password: String) async throws -> URL {
		guard !password.isEmpty else { throw PortalBackupError.passwordRequired }
		let manifest = try _makeManifest()
		let managedDirectories = _managedDirectories
		let manifestName = _manifestName
		return try await Task.detached(priority: .userInitiated) {
			let fileManager = FileManager.default
			let workDirectory = fileManager.temporaryDirectory.appendingPathComponent("PortalBackup-\(UUID().uuidString)", isDirectory: true)
			defer { try? fileManager.removeItem(at: workDirectory) }
			let backupDirectory = workDirectory.appendingPathComponent("PortalBackup", isDirectory: true)
			let filesDirectory = backupDirectory.appendingPathComponent("Files", isDirectory: true)
			let archiveURL = fileManager.temporaryDirectory.appendingPathComponent("Portal-Backup-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).zip")
			
			try fileManager.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
			let encoder = JSONEncoder()
			encoder.dateEncodingStrategy = .iso8601
			encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
			try encoder.encode(manifest).write(to: backupDirectory.appendingPathComponent(manifestName), options: .atomic)
			
			let documentItems = try fileManager.contentsOfDirectory(at: URL.documentsDirectory, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [])
			for source in documentItems {
				guard (try? source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { continue }
				try fileManager.copyItem(at: source, to: filesDirectory.appendingPathComponent(source.lastPathComponent))
			}
			for name in managedDirectories {
				let destination = filesDirectory.appendingPathComponent(name, isDirectory: true)
				if !fileManager.fileExists(atPath: destination.path) {
					try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
				}
			}
			try Zip.zipFiles(paths: [backupDirectory], zipFilePath: archiveURL, password: password, compression: .BestCompression, progress: { _ in })
			return archiveURL
		}.value
	}
	
	static func restore(from archiveURL: URL, password: String) async throws {
		guard !password.isEmpty else { throw PortalBackupError.passwordRequired }
		let entityNames = _entityNames
		let managedDirectories = _managedDirectories
		let manifestName = _manifestName
		let manifest = try await Task.detached(priority: .userInitiated) {
			let fileManager = FileManager.default
			let extractionDirectory = fileManager.temporaryDirectory.appendingPathComponent("PortalRestore-\(UUID().uuidString)", isDirectory: true)
			defer { try? fileManager.removeItem(at: extractionDirectory) }
			try fileManager.createDirectory(at: extractionDirectory, withIntermediateDirectories: true)
			try Zip.unzipFile(archiveURL, destination: extractionDirectory, overwrite: true, password: password, progress: { _ in })
			
			let root = extractionDirectory.appendingPathComponent("PortalBackup", isDirectory: true)
			guard let rootValues = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
			      rootValues.isDirectory == true,
			      rootValues.isSymbolicLink != true,
			      root.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(extractionDirectory.standardizedFileURL.path + "/")
			else { throw PortalBackupError.invalidBackup }
			let decoder = JSONDecoder()
			decoder.dateDecodingStrategy = .iso8601
			let manifest = try decoder.decode(PortalBackupManifest.self, from: Data(contentsOf: root.appendingPathComponent(manifestName)))
			guard manifest.formatVersion == 1 else { throw PortalBackupError.unsupportedVersion }
			guard Set(manifest.records.map(\.entityName)).isSubset(of: Set(entityNames)) else { throw PortalBackupError.invalidBackup }
			
			let stagedFiles = root.appendingPathComponent("Files", isDirectory: true)
			guard let stagedValues = try? stagedFiles.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
			      stagedValues.isDirectory == true,
			      stagedValues.isSymbolicLink != true,
			      stagedFiles.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(extractionDirectory.standardizedFileURL.path + "/")
			else { throw PortalBackupError.invalidBackup }
			for name in managedDirectories {
				let directory = stagedFiles.appendingPathComponent(name, isDirectory: true)
				guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
				      values.isDirectory == true,
				      values.isSymbolicLink != true
				else { throw PortalBackupError.invalidBackup }
			}
			let stagedItems = try fileManager.contentsOfDirectory(at: stagedFiles, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [])
			guard stagedItems.allSatisfy({
				$0.deletingLastPathComponent().standardizedFileURL == stagedFiles.standardizedFileURL
					&& (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
			}) else { throw PortalBackupError.invalidBackup }
			let documentsURL = URL.documentsDirectory
			for existing in try fileManager.contentsOfDirectory(at: documentsURL, includingPropertiesForKeys: nil, options: []) {
				try fileManager.removeItem(at: existing)
			}
			for source in stagedItems {
				try fileManager.copyItem(at: source, to: documentsURL.appendingPathComponent(source.lastPathComponent))
			}
			return manifest
		}.value
		
		try _restoreDatabase(from: manifest)
		let defaults = UserDefaults.standard
		for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("Portal.") {
			defaults.removeObject(forKey: key)
		}
		defaults.removeObject(forKey: "portal.selectedCert")
		defaults.removeObject(forKey: AppleAccountSigningManager.automaticCertificatesKey)
		for (key, value) in manifest.settings {
			defaults.set(value.foundationValue, forKey: key)
		}
		Storage.shared.saveContext()
		PortalNotificationManager.shared.scheduleCertificateReminders()
	}
	
	private static func _makeManifest() throws -> PortalBackupManifest {
		let context = Storage.shared.context
		var records = [PortalBackupRecord]()
		for name in _entityNames {
			let request = NSFetchRequest<NSManagedObject>(entityName: name)
			for object in try context.fetch(request) {
				var attributes = [String: PortalBackupValue]()
				for (key, description) in object.entity.attributesByName {
					if let value = object.value(forKey: key), let encoded = PortalBackupValue(value, attributeType: description.attributeType) {
						attributes[key] = encoded
					}
				}
				var relationships = [String: String]()
				if name == "Signed",
				   let certificate = object.value(forKey: "certificate") as? NSManagedObject,
				   let uuid = certificate.value(forKey: "uuid") as? String {
					relationships["certificate"] = uuid
				}
				records.append(PortalBackupRecord(entityName: name, attributes: attributes, relationships: relationships))
			}
		}
		
		let defaults = UserDefaults.standard.dictionaryRepresentation()
		let settings = defaults.compactMapValues(PortalBackupValue.init(settingValue:))
			.filter { key, _ in
				key.hasPrefix("Portal.") || key == "portal.selectedCert" || key == AppleAccountSigningManager.automaticCertificatesKey
			}
		return PortalBackupManifest(formatVersion: 1, createdAt: Date(), appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown", records: records, settings: settings)
	}
	
	private static func _restoreDatabase(from manifest: PortalBackupManifest) throws {
		let context = Storage.shared.context
		for name in _entityNames {
			let request = NSFetchRequest<NSManagedObject>(entityName: name)
			try context.fetch(request).forEach(context.delete)
		}
		
		var certificatesByUUID = [String: NSManagedObject]()
		let orderedRecords = manifest.records.sorted { left, right in
			let order = ["AltSource", "CertificatePair", "Imported", "Signed", "AppSourceMetadata"]
			return (order.firstIndex(of: left.entityName) ?? 0) < (order.firstIndex(of: right.entityName) ?? 0)
		}
		for record in orderedRecords {
			guard let entity = NSEntityDescription.entity(forEntityName: record.entityName, in: context) else {
				throw PortalBackupError.invalidBackup
			}
			let object = NSManagedObject(entity: entity, insertInto: context)
			for (key, value) in record.attributes {
				guard let description = entity.attributesByName[key] else { continue }
				object.setValue(value.managedObjectValue(for: description.attributeType), forKey: key)
			}
			if record.entityName == "CertificatePair", let uuid = record.attributes["uuid"]?.stringValue {
				certificatesByUUID[uuid] = object
			}
			if record.entityName == "Signed", let uuid = record.relationships["certificate"] {
				object.setValue(certificatesByUUID[uuid], forKey: "certificate")
			}
		}
		if context.hasChanges { try context.save() }
	}
}

private struct PortalBackupManifest: Codable, Sendable {
	let formatVersion: Int
	let createdAt: Date
	let appVersion: String
	let records: [PortalBackupRecord]
	let settings: [String: PortalBackupValue]
}

private struct PortalBackupRecord: Codable, Sendable {
	let entityName: String
	let attributes: [String: PortalBackupValue]
	let relationships: [String: String]
}

private enum PortalBackupValue: Codable, Sendable {
	case string(String)
	case number(Double)
	case boolean(Bool)
	case date(Date)
	case data(Data)
	case url(String)
	
	private enum Keys: String, CodingKey { case type, value }
	private enum ValueType: String, Codable { case string, number, boolean, date, data, url }
	
	init?(settingValue: Any) {
		if let value = settingValue as? String { self = .string(value) }
		else if let value = settingValue as? Data { self = .data(value) }
		else if let value = settingValue as? NSNumber {
			if CFGetTypeID(value) == CFBooleanGetTypeID() { self = .boolean(value.boolValue) }
			else { self = .number(value.doubleValue) }
		} else { return nil }
	}
	
	init?(_ value: Any, attributeType: NSAttributeType) {
		switch attributeType {
		case .stringAttributeType:
			guard let value = value as? String else { return nil }
			self = .string(value)
		case .dateAttributeType:
			guard let value = value as? Date else { return nil }
			self = .date(value)
		case .booleanAttributeType:
			guard let value = value as? NSNumber else { return nil }
			self = .boolean(value.boolValue)
		case .URIAttributeType:
			if let value = value as? URL { self = .url(value.absoluteString) }
			else if let value = value as? NSURL { self = .url(value.absoluteString ?? "") }
			else { return nil }
		case .binaryDataAttributeType:
			guard let value = value as? Data else { return nil }
			self = .data(value)
		case .integer16AttributeType, .integer32AttributeType, .integer64AttributeType, .decimalAttributeType, .doubleAttributeType, .floatAttributeType:
			guard let value = value as? NSNumber else { return nil }
			self = .number(value.doubleValue)
		default:
			return nil
		}
	}
	
	init(from decoder: Decoder) throws {
		let values = try decoder.container(keyedBy: Keys.self)
		switch try values.decode(ValueType.self, forKey: .type) {
		case .string: self = .string(try values.decode(String.self, forKey: .value))
		case .number: self = .number(try values.decode(Double.self, forKey: .value))
		case .boolean: self = .boolean(try values.decode(Bool.self, forKey: .value))
		case .date: self = .date(try values.decode(Date.self, forKey: .value))
		case .data: self = .data(try values.decode(Data.self, forKey: .value))
		case .url: self = .url(try values.decode(String.self, forKey: .value))
		}
	}
	
	func encode(to encoder: Encoder) throws {
		var values = encoder.container(keyedBy: Keys.self)
		switch self {
		case .string(let value): try values.encode(ValueType.string, forKey: .type); try values.encode(value, forKey: .value)
		case .number(let value): try values.encode(ValueType.number, forKey: .type); try values.encode(value, forKey: .value)
		case .boolean(let value): try values.encode(ValueType.boolean, forKey: .type); try values.encode(value, forKey: .value)
		case .date(let value): try values.encode(ValueType.date, forKey: .type); try values.encode(value, forKey: .value)
		case .data(let value): try values.encode(ValueType.data, forKey: .type); try values.encode(value, forKey: .value)
		case .url(let value): try values.encode(ValueType.url, forKey: .type); try values.encode(value, forKey: .value)
		}
	}
	
	var stringValue: String? { if case .string(let value) = self { value } else { nil } }
	var foundationValue: Any {
		switch self {
		case .string(let value): value
		case .number(let value): NSNumber(value: value)
		case .boolean(let value): NSNumber(value: value)
		case .date(let value): value
		case .data(let value): value
		case .url(let value): value
		}
	}
	
	func managedObjectValue(for type: NSAttributeType) -> Any {
		if type == .URIAttributeType, case .url(let value) = self { return URL(string: value) ?? URL(fileURLWithPath: value) }
		return switch self {
		case .string(let value): value
		case .number(let value): NSNumber(value: value)
		case .boolean(let value): NSNumber(value: value)
		case .date(let value): value
		case .data(let value): value
		case .url(let value): value
		}
	}
}

private enum PortalBackupError: LocalizedError, Sendable {
	case passwordRequired
	case invalidBackup
	case unsupportedVersion
	
	var errorDescription: String? {
		switch self {
		case .passwordRequired: "Enter a backup password to protect certificate data."
		case .invalidBackup: "This file is not a valid Portal backup."
		case .unsupportedVersion: "This backup was created by a newer version of Portal."
		}
	}
}
