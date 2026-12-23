import CoreData
import UIKit.UIImpactFeedbackGenerator

/// A plain copy of a certificate and its file paths, safe to use on a
/// background thread. Read it on the main thread before signing starts.
struct SigningCertificateSnapshot: @unchecked Sendable {
	let uuid: String
	let password: String
	let p12Path: String
	let provisionPath: String
	let teamIdentifier: String?
	let entitlements: [String: AnyCodable]?
	
	@MainActor
	init?(cert: CertificatePair) {
		guard let uuid = cert.uuid else { return nil }
		let provisionURL = Storage.shared.getFile(.provision, from: cert)
		let decoded = CertificateReader(provisionURL).decoded
		self.uuid = uuid
		self.password = cert.password ?? ""
		self.p12Path = Storage.shared.getFile(.certificate, from: cert)?.path ?? ""
		self.provisionPath = provisionURL?.path ?? ""
		self.teamIdentifier = decoded?.TeamIdentifier.first
		self.entitlements = decoded?.Entitlements
	}
}

extension Storage {
	func addCertificate(
		uuid: String,
		password: String? = nil,
		nickname: String? = nil,
		ppq: Bool = false,
		expiration: Date,
		isDefault: Bool = false,
		importedCert: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		let generator = UIImpactFeedbackGenerator(style: .light)
		
		let new = CertificatePair(context: context)
		new.uuid = uuid
		new.date = Date()
		new.password = password
		new.ppQCheck = ppq
		new.expiration = expiration
		new.nickname = nickname
		new.isDefault = isDefault
		new.importedCert = importedCert
		saveContext()
		PortalNotificationManager.shared.scheduleCertificateReminders()
		generator.impactOccurred()
		completion(nil)
	}
	
	func deleteCertificate(for cert: CertificatePair, allowingImported: Bool = false) {
		guard allowingImported || !cert.importedCert else { return }
		if let url = getUuidDirectory(for: cert) {
			try? FileManager.default.removeItem(at: url)
		}
		context.delete(cert)
		saveContext()
		PortalNotificationManager.shared.scheduleCertificateReminders()
	}
	
	func getCertificate(for index: Int) -> CertificatePair? {
		let fetchRequest: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
		fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]

		guard
			let results = try? context.fetch(fetchRequest),
			index >= 0 && index < results.count
		else {
			return nil
		}
		
		return results[index]
	}
	
	enum FileRequest: String {
		case certificate = "p12"
		case provision = "mobileprovision"
	}
	
	func getFile(_ type: FileRequest, from cert: CertificatePair) -> URL? {
		guard let url = getUuidDirectory(for: cert) else {
			return nil
		}
		
		return FileManager.default.getPath(in: url, for: type.rawValue)
	}
	
	func getProvisionFileDecoded(for cert: CertificatePair) -> Certificate? {
		guard let url = getFile(.provision, from: cert) else {
			return nil
		}
		
		let read = CertificateReader(url)
		return read.decoded
	}
	
	func getUuidDirectory(for cert: CertificatePair) -> URL? {
		guard let uuid = cert.uuid else {
			return nil
		}
		
		return FileManager.default.certificates(uuid)
	}
	
	func getAllCertificates() -> [CertificatePair] {
		let fetchRequest: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
		fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]
		return (try? context.fetch(fetchRequest)) ?? []
	}
}
