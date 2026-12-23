import CoreData

extension Storage {
	func getApps() -> [AppInfoPresentable] {
		let signedRequest: NSFetchRequest<Signed> = Signed.fetchRequest()
		let importedRequest: NSFetchRequest<Imported> = Imported.fetchRequest()
		let signed = (try? context.fetch(signedRequest)) ?? []
		let imported = (try? context.fetch(importedRequest)) ?? []
		return signed.map { $0 as AppInfoPresentable } + imported.map { $0 as AppInfoPresentable }
	}
	
	func getUuidDirectory(for app: AppInfoPresentable) -> URL? {
		guard let uuid = app.uuid else { return nil }
		return app.isSigned
			? FileManager.default.signed(uuid)
			: FileManager.default.unsigned(uuid)
	}
	
	func getAppDirectory(for app: AppInfoPresentable) -> URL? {
		guard let url = getUuidDirectory(for: app) else { return nil }
		return FileManager.default.getPath(in: url, for: "app")
	}
	
	func deleteApp(for app: AppInfoPresentable) {
		do {
			if let url = getUuidDirectory(for: app) {
				try? FileManager.default.removeItem(at: url)
			}
			deleteSourceMetadata(for: app.uuid)
			if let object = app as? NSManagedObject {
				context.delete(object)
			}
			saveContext()
		}
	}
	
	func getCertificate(from app: AppInfoPresentable) -> CertificatePair? {
		if let signed = app as? Signed {
			return signed.certificate
		}
		return nil
	}
}

struct AnyApp: Identifiable {
	let base: AppInfoPresentable
	var archive: Bool = false
	
	var id: String {
		base.uuid ?? UUID().uuidString
	}
}

/// A plain copy of an app record, safe to use on a background thread.
struct SigningAppSnapshot: Sendable {
	let uuid: String
	let appDirectory: URL?
	let source: URL?
	let isSigned: Bool
	let name: String?
	let version: String?
	let identifier: String?
	
	@MainActor
	init?(app: AppInfoPresentable) {
		guard let uuid = app.uuid else { return nil }
		self.uuid = uuid
		self.appDirectory = Storage.shared.getAppDirectory(for: app)
		self.source = app.source
		self.isSigned = app.isSigned
		self.name = app.name
		self.version = app.version
		self.identifier = app.identifier
	}
}

protocol AppInfoPresentable {
	var name: String? { get }
	var version: String? { get }
	var identifier: String? { get }
	var date: Date? { get }
	var icon: String? { get }
	var uuid: String? { get }
	var source: URL? { get }
	var isSigned: Bool { get }
	
}

extension Signed: AppInfoPresentable {
	var isSigned: Bool { true }
}

extension Imported: AppInfoPresentable {
	var isSigned: Bool { false }
}
