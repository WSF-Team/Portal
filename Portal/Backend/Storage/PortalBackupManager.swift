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
			try PortalBackupZip.createArchive(sourceDirectory: backupDirectory, destination: archiveURL, password: password)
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

// MARK: - Backup ZIP writer

/// Writes a standard password-protected ZIP archive (traditional PKWARE
/// encryption) that common unzip tools can open with the same password.
///
/// The `Zip` package's bundled minizip corrupts the encryption header when
/// writing a password, so external tools reject the correct password.
private enum PortalBackupZip {
	private struct Entry {
		let archivePath: String
		let isDirectory: Bool
		let method: UInt16
		let crc: UInt32
		let compressedSize: UInt64
		let uncompressedSize: UInt64
		let tempURL: URL?
	}

	private enum ArchiveError: LocalizedError {
		case cannotCreateArchive
		case cannotRead(String)
		case cannotCompress(String)

		var errorDescription: String? {
			switch self {
			case .cannotCreateArchive: "Could not create the backup archive."
			case .cannotRead(let name): "Could not read \(name) for the backup."
			case .cannotCompress(let name): "Could not compress \(name) for the backup."
			}
		}
	}

	static func createArchive(sourceDirectory: URL, destination: URL, password: String) throws {
		let fileManager = FileManager.default
		let workDirectory = fileManager.temporaryDirectory.appendingPathComponent("PortalBackupZip-\(UUID().uuidString)", isDirectory: true)
		try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
		defer { try? fileManager.removeItem(at: workDirectory) }

		let rootName = sourceDirectory.lastPathComponent
		let resolvedRoot = sourceDirectory.standardizedFileURL.resolvingSymlinksInPath()
		let prefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
		var directories = [String]()
		var files = [(url: URL, relativePath: String)]()
		if let enumerator = fileManager.enumerator(at: sourceDirectory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) {
			while let url = enumerator.nextObject() as? URL {
				guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
				      values.isSymbolicLink != true else { continue }
				let resolvedPath = url.standardizedFileURL.resolvingSymlinksInPath().path
				guard resolvedPath.hasPrefix(prefix) else { continue }
				let relativePath = String(resolvedPath.dropFirst(prefix.count))
				if values.isDirectory == true {
					directories.append(relativePath + "/")
				} else {
					files.append((url, relativePath))
				}
			}
		}
		directories.sort()
		files.sort { $0.relativePath < $1.relativePath }

		var entries = [Entry]()
		entries.append(Entry(archivePath: rootName + "/", isDirectory: true, method: 0, crc: 0, compressedSize: 0, uncompressedSize: 0, tempURL: nil))
		for directory in directories {
			entries.append(Entry(archivePath: rootName + "/" + directory, isDirectory: true, method: 0, crc: 0, compressedSize: 0, uncompressedSize: 0, tempURL: nil))
		}
		for (index, file) in files.enumerated() {
			let tempURL = workDirectory.appendingPathComponent("\(index).deflate")
			let archivePath = rootName + "/" + file.relativePath
			entries.append(try _compressFile(from: file.url, archivePath: archivePath, tempURL: tempURL))
		}

		let (dosDate, dosTime) = _dosDateTime(for: Date())
		try? fileManager.removeItem(at: destination)
		guard fileManager.createFile(atPath: destination.path, contents: nil) else {
			throw ArchiveError.cannotCreateArchive
		}
		let output = try FileHandle(forWritingTo: destination)
		defer { try? output.close() }

		var centralDirectory = Data()
		var offset: UInt64 = 0

		for entry in entries {
			let nameData = Data(entry.archivePath.utf8)
			let isEncrypted = !entry.isDirectory
			let flags: UInt16 = 0x0800 | (isEncrypted ? 0x0001 : 0)
			let storedSize = entry.compressedSize + (isEncrypted ? 12 : 0)
			let localOffset = offset

			var header = Data()
			header.appendLE32(0x0403_4b50)
			header.appendLE16(20)
			header.appendLE16(flags)
			header.appendLE16(entry.method)
			header.appendLE16(dosTime)
			header.appendLE16(dosDate)
			header.appendLE32(entry.crc)
			header.appendLE32(UInt32(storedSize))
			header.appendLE32(UInt32(entry.uncompressedSize))
			header.appendLE16(UInt16(nameData.count))
			header.appendLE16(0)
			header.append(nameData)

			try output.write(contentsOf: header)
			offset += UInt64(header.count)

			if let tempURL = entry.tempURL {
				var crypto = _ZipCrypto(password: password)
				let encryptionHeader = crypto.makeHeader(crc: entry.crc)
				try output.write(contentsOf: encryptionHeader)
				offset += UInt64(encryptionHeader.count)
				try _writeEncryptedFile(from: tempURL, to: output, crypto: &crypto, bytesWritten: &offset)
			}

			centralDirectory.appendLE32(0x0201_4b50)
			centralDirectory.appendLE16(20)
			centralDirectory.appendLE16(20)
			centralDirectory.appendLE16(flags)
			centralDirectory.appendLE16(entry.method)
			centralDirectory.appendLE16(dosTime)
			centralDirectory.appendLE16(dosDate)
			centralDirectory.appendLE32(entry.crc)
			centralDirectory.appendLE32(UInt32(storedSize))
			centralDirectory.appendLE32(UInt32(entry.uncompressedSize))
			centralDirectory.appendLE16(UInt16(nameData.count))
			centralDirectory.appendLE16(0)
			centralDirectory.appendLE16(0)
			centralDirectory.appendLE16(0)
			centralDirectory.appendLE16(0)
			centralDirectory.appendLE32(entry.isDirectory ? 0x10 : 0)
			centralDirectory.appendLE32(UInt32(localOffset))
			centralDirectory.append(nameData)
		}

		let centralOffset = offset
		try output.write(contentsOf: centralDirectory)
		offset += UInt64(centralDirectory.count)

		var eocd = Data()
		eocd.appendLE32(0x0605_4b50)
		eocd.appendLE16(0)
		eocd.appendLE16(0)
		eocd.appendLE16(UInt16(entries.count))
		eocd.appendLE16(UInt16(entries.count))
		eocd.appendLE32(UInt32(centralDirectory.count))
		eocd.appendLE32(UInt32(centralOffset))
		eocd.appendLE16(0)
		try output.write(contentsOf: eocd)
	}

	private static func _compressFile(from sourceURL: URL, archivePath: String, tempURL: URL) throws -> Entry {
		let name = sourceURL.lastPathComponent
		guard let input = try? FileHandle(forReadingFrom: sourceURL) else {
			throw ArchiveError.cannotRead(name)
		}
		defer { try? input.close() }

		FileManager.default.createFile(atPath: tempURL.path, contents: nil)
		guard let output = try? FileHandle(forWritingTo: tempURL) else {
			throw ArchiveError.cannotCreateArchive
		}
		defer { try? output.close() }

		var stream = z_stream()
		let initResult = deflateInit2_(
			&stream,
			Z_DEFAULT_COMPRESSION,
			Z_DEFLATED,
			-MAX_WBITS,
			8,
			Z_DEFAULT_STRATEGY,
			ZLIB_VERSION,
			Int32(MemoryLayout<z_stream>.size)
		)
		guard initResult == Z_OK else {
			throw ArchiveError.cannotCompress(name)
		}
		defer { deflateEnd(&stream) }

		let bufferSize = 262_144
		var outputBuffer = [UInt8](repeating: 0, count: bufferSize)
		var crc: UInt32 = 0xFFFF_FFFF
		var uncompressedSize: UInt64 = 0
		var compressedSize: UInt64 = 0

		while true {
			var chunk = try input.read(upToCount: bufferSize) ?? Data()
			if chunk.isEmpty { break }
			let chunkCount = chunk.count
			uncompressedSize += UInt64(chunkCount)
			try chunk.withUnsafeMutableBytes { raw in
				guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
				for index in 0..<chunkCount {
					crc = _crcTable[Int((crc ^ UInt32(base[index])) & 0xff)] ^ (crc >> 8)
				}
				stream.next_in = base
				stream.avail_in = uInt(chunkCount)
				while stream.avail_in > 0 {
					try outputBuffer.withUnsafeMutableBytes { outRaw in
						guard let outBase = outRaw.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
						stream.next_out = outBase
						stream.avail_out = uInt(bufferSize)
						let status = deflate(&stream, Z_NO_FLUSH)
						let produced = bufferSize - Int(stream.avail_out)
						if produced > 0 {
							try output.write(contentsOf: Data(bytes: outBase, count: produced))
						}
						compressedSize += UInt64(produced)
						if status != Z_OK && status != Z_BUF_ERROR {
							throw ArchiveError.cannotCompress(name)
						}
					}
				}
			}
		}

		while true {
			var produced = 0
			var status: Int32 = Z_OK
			try outputBuffer.withUnsafeMutableBytes { raw in
				guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
				stream.next_out = base
				stream.avail_out = uInt(bufferSize)
				status = deflate(&stream, Z_FINISH)
				produced = bufferSize - Int(stream.avail_out)
				if produced > 0 {
					try output.write(contentsOf: Data(bytes: base, count: produced))
				}
			}
			compressedSize += UInt64(produced)
			if status == Z_STREAM_END { break }
			if status != Z_OK && status != Z_BUF_ERROR {
				throw ArchiveError.cannotCompress(name)
			}
			if produced == 0 { break }
		}

		return Entry(
			archivePath: archivePath,
			isDirectory: false,
			method: 8,
			crc: crc ^ 0xFFFF_FFFF,
			compressedSize: compressedSize,
			uncompressedSize: uncompressedSize,
			tempURL: tempURL
		)
	}

	private static func _writeEncryptedFile(
		from sourceURL: URL,
		to output: FileHandle,
		crypto: inout _ZipCrypto,
		bytesWritten: inout UInt64
	) throws {
		guard let input = try? FileHandle(forReadingFrom: sourceURL) else {
			throw ArchiveError.cannotCreateArchive
		}
		defer { try? input.close() }
		while true {
			let chunk = try input.read(upToCount: 262_144) ?? Data()
			if chunk.isEmpty { break }
			var buffer = [UInt8](chunk)
			crypto.encrypt(&buffer)
			try output.write(contentsOf: Data(buffer))
			bytesWritten += UInt64(buffer.count)
		}
	}

	fileprivate static let _crcTable: [UInt32] = (0..<256).map { index in
		var value = UInt32(index)
		for _ in 0..<8 {
			value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
		}
		return value
	}

	private static func _dosDateTime(for date: Date) -> (date: UInt16, time: UInt16) {
		let calendar = Calendar(identifier: .gregorian)
		let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
		let year = max(0, min(127, (components.year ?? 1980) - 1980))
		let dosDate = UInt16(year << 9 | (components.month ?? 1) << 5 | (components.day ?? 1))
		let dosTime = UInt16((components.hour ?? 0) << 11 | (components.minute ?? 0) << 5 | ((components.second ?? 0) / 2))
		return (dosDate, dosTime)
	}
}

/// Traditional PKWARE ZIP encryption (ZipCrypto).
private struct _ZipCrypto {
	private var key0: UInt32 = 0x1234_5678
	private var key1: UInt32 = 0x2345_6789
	private var key2: UInt32 = 0x3456_7890

	init(password: String) {
		for byte in Array(password.utf8) {
			updateKeys(byte)
		}
	}

	mutating func makeHeader(crc: UInt32) -> Data {
		var header = [UInt8](repeating: 0, count: 12)
		for index in 0..<10 {
			header[index] = UInt8.random(in: 0...255)
		}
		header[10] = UInt8((crc >> 16) & 0xff)
		header[11] = UInt8((crc >> 24) & 0xff)
		for index in 0..<12 {
			header[index] = encryptByte(header[index])
		}
		return Data(header)
	}

	mutating func encrypt(_ bytes: inout [UInt8]) {
		for index in bytes.indices {
			bytes[index] = encryptByte(bytes[index])
		}
	}

	private mutating func encryptByte(_ plain: UInt8) -> UInt8 {
		let temp = UInt32((key2 & 0xffff) | 2)
		let streamByte = UInt8(((temp &* (temp ^ 1)) >> 8) & 0xff)
		updateKeys(plain)
		return plain ^ streamByte
	}

	private mutating func updateKeys(_ byte: UInt8) {
		key0 = PortalBackupZip._crcTable[Int((key0 ^ UInt32(byte)) & 0xff)] ^ (key0 >> 8)
		key1 = (key1 &+ (key0 & 0xff)) &* 134_775_813 &+ 1
		key2 = PortalBackupZip._crcTable[Int((key2 ^ ((key1 >> 24) & 0xff)) & 0xff)] ^ (key2 >> 8)
	}
}

private extension Data {
	mutating func appendLE16(_ value: UInt16) {
		var v = value.littleEndian
		Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
	}
	mutating func appendLE32(_ value: UInt32) {
		var v = value.littleEndian
		Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
	}
}
