import Foundation
import UIKit

/// Imports an app file or URL, signs it with the current signing options and
/// prepares it for install. All Core Data work happens on the main thread.
@MainActor
final class QuickSignManager: ObservableObject {
	static let shared = QuickSignManager()

	@Published var isWorking = false
	@Published var stage = ""
	@Published var appToInstall: AnyApp?
	@Published var errorMessage: String?
	@Published var showError = false

	private init() {}

	func quickSignFile(from url: URL) {
		Task { await _quickSign(fileURL: url, remoteURL: nil) }
	}

	func quickSignURL(_ url: URL) {
		Task { await _quickSign(fileURL: nil, remoteURL: url) }
	}

	private func _quickSign(fileURL: URL?, remoteURL: URL?) async {
		guard !isWorking else { return }
		isWorking = true
		errorMessage = nil
		defer {
			isWorking = false
			stage = ""
		}

		LoggingManager.info("Quick Sign started", category: "QuickSign")
		do {
			stage = "Preparing file…"
			let localURL: URL
			if let fileURL {
				localURL = try _copyToTemporary(fileURL)
			} else if let remoteURL {
				localURL = try await _download(remoteURL)
			} else {
				throw QuickSignError.missingInput
			}

			stage = "Importing…"
			let existingAppUUIDs = Set(Storage.shared.getApps().compactMap(\.uuid))
			try await _import(localURL)
			guard let imported = Storage.shared.getApps()
				.compactMap({ $0 as? Imported })
				.filter({ !existingAppUUIDs.contains($0.uuid ?? "") })
				.sorted(by: { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) })
				.first
			else {
				throw QuickSignError.importFailed
			}
			LoggingManager.info("Quick Sign imported \(imported.name ?? "app")", category: "QuickSign")

			var options = OptionsManager.shared.options
			let certificate: CertificatePair?
			if options.signingOption == .appleAccount {
				let manager = AppleAccountSigningManager.shared
				guard manager.isSignedIn else {
					throw QuickSignError.appleAccountNotSignedIn
				}
				guard let appleCert = manager.certificate else {
					throw QuickSignError.noCertificate
				}
				let identifier = manager.signingIdentifier(for: options.appIdentifier ?? (imported.identifier ?? ""))
				options.appIdentifier = identifier
				stage = "Fetching provisioning profile…"
				try await manager.provisionProfile(for: identifier, cert: appleCert)
				certificate = appleCert
			} else if options.signingOption == .default {
				let selectedIndex = UserDefaults.standard.integer(forKey: "portal.selectedCert")
				certificate = Storage.shared.getCertificate(for: selectedIndex) ?? Storage.shared.getAllCertificates().first
				guard certificate != nil else {
					throw QuickSignError.noCertificate
				}
			} else {
				certificate = nil
			}

			stage = "Signing…"
			let existingSignedUUIDs = Set(Storage.shared.getApps().compactMap(\.uuid))
			try await _sign(imported, options: options, certificate: certificate)
			guard let signed = Storage.shared.getApps()
				.compactMap({ $0 as? Signed })
				.filter({ !existingSignedUUIDs.contains($0.uuid ?? "") })
				.sorted(by: { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) })
				.first
			else {
				throw QuickSignError.signFailed
			}

			if options.post_deleteAppAfterSigned {
				Storage.shared.deleteApp(for: imported)
			}

			LoggingManager.info("Quick Sign signed \(signed.name ?? "app")", category: "QuickSign")
			stage = "Starting install…"
			appToInstall = AnyApp(base: signed)
		} catch {
			LoggingManager.error(error, category: "QuickSign", context: "Quick Sign failed")
			errorMessage = error.localizedDescription
			showError = true
		}
	}

	private func _copyToTemporary(_ url: URL) throws -> URL {
		let accessed = url.startAccessingSecurityScopedResource()
		defer {
			if accessed {
				url.stopAccessingSecurityScopedResource()
			}
		}
		let directory = FileManager.default.temporaryDirectory
			.appendingPathComponent("PortalQuickSign_\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		let destination = directory.appendingPathComponent(url.lastPathComponent)
		try FileManager.default.copyItem(at: url, to: destination)
		return destination
	}

	private func _download(_ url: URL) async throws -> URL {
		var request = URLRequest(url: url)
		request.timeoutInterval = 60
		let (temporaryURL, response) = try await URLSession.shared.download(for: request)
		guard
			let http = response as? HTTPURLResponse,
			(200..<300).contains(http.statusCode)
		else {
			throw QuickSignError.downloadFailed
		}
		var name = response.suggestedFilename ?? url.lastPathComponent
		if name.isEmpty {
			name = "App.ipa"
		}
		if !["ipa", "tipa"].contains((name as NSString).pathExtension.lowercased()) {
			name += ".ipa"
		}
		let directory = FileManager.default.temporaryDirectory
			.appendingPathComponent("PortalQuickSign_\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		let destination = directory.appendingPathComponent(name)
		try FileManager.default.moveItem(at: temporaryURL, to: destination)
		return destination
	}

	private func _import(_ url: URL) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			FR.handlePackageFile(url) { error in
				if let error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			}
		}
	}

	private func _sign(
		_ app: AppInfoPresentable,
		options: Options,
		certificate: CertificatePair?
	) async throws {
		try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
			FR.signPackageFile(app, using: options, icon: nil, certificate: certificate) { error in
				if let error {
					continuation.resume(throwing: error)
				} else {
					continuation.resume()
				}
			}
		}
	}
}

enum QuickSignError: Error, LocalizedError {
	case missingInput
	case downloadFailed
	case importFailed
	case signFailed
	case noCertificate
	case appleAccountNotSignedIn

	var errorDescription: String? {
		switch self {
		case .missingInput:
			"Choose an app file or enter a URL."
		case .downloadFailed:
			"Could not download the app from this URL."
		case .importFailed:
			"The imported app could not be found."
		case .signFailed:
			"Signing failed."
		case .noCertificate:
			"No certificate is selected. Import a certificate in Settings and try again."
		case .appleAccountNotSignedIn:
			"Sign in with your Apple Account in Settings › Certificates first."
		}
	}
}
