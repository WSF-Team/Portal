import Foundation
import OSLog

final class CertificateFileHandler: NSObject {
	private let _fileManager = FileManager.default
	private let _uuid = UUID().uuidString
	
	private let _key: URL
	private let _provision: URL
	private let _keyPassword: String?
	private let _certNickname: String?
	private let _isDefault: Bool
	private let _importedCert: Bool
	
	private var _certPair: Certificate?
	
	init(
		key: URL,
		provision: URL,
		password: String? = nil,
		nickname: String? = nil,
		isDefault: Bool = false,
		importedCert: Bool = false
	) {
		self._key = key
		self._provision = provision
		self._keyPassword = password
		self._certNickname = nickname
		self._isDefault = isDefault
		self._importedCert = importedCert
		
		_certPair = CertificateReader(provision).decoded
		
		super.init()
	}
	
	func copy() async throws {
		guard
			(_certPair != nil)
		else {
			throw CertificateFileHandlerError.certNotValid
		}
		
		let destinationURL = try await _directory()

		try _fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
		let destinationKey = destinationURL.appendingPathComponent(_key.lastPathComponent)
		let destinationProvision = destinationURL.appendingPathComponent(_provision.lastPathComponent)
		try _fileManager.copyItem(at: _key, to: destinationKey)
		try _fileManager.copyItem(at: _provision, to: destinationProvision)

		// Keep the private key and profile protected at rest by the system.
		for url in [destinationKey, destinationProvision] {
			try? _fileManager.setAttributes(
				[.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
				ofItemAtPath: url.path
			)
		}
	}
	
	@MainActor
	func addToDatabase() async throws {
		
		Storage.shared.addCertificate(
			uuid: _uuid,
			password: _keyPassword,
			nickname: _certNickname,
			ppq: _certPair?.PPQCheck ?? false,
			expiration: _certPair?.ExpirationDate ?? Date(),
			isDefault: _isDefault,
			importedCert: _importedCert
		) { _ in
			LoggingManager.info("[\(self._uuid)] Added to database", category: "Certificates")
		}
	}
	
	private func _directory() async throws -> URL {
		_fileManager.certificates(_uuid)
	}
}

private enum CertificateFileHandlerError: Error {
	case certNotValid
}
