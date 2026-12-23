import Foundation.NSURL
import UIKit.UIImage
import ZsignC
import NimbleJSON
import AltSourceKit

enum FR {
	static func handlePackageFile(
		_ ipa: URL,
		download: Download? = nil,
		sourceProvenance: SourceAppProvenance? = nil,
		completion: @escaping (Error?) -> Void
	) {
		Task.detached {
			let handler = AppFileHandler(
				file: ipa,
				download: download,
				sourceProvenance: sourceProvenance
			)
			
			do {
				try await handler.copy()
				try await handler.extract()
				try await handler.move()
				try await handler.addAutoDylibs()
				try await handler.addToDatabase()
				try? await handler.clean()
				await MainActor.run {
					completion(nil)
				}
			} catch {
				try? await handler.clean()
				await MainActor.run {
					completion(error)
				}
			}
		}
	}
	
	static func signPackageFile(
		_ app: AppInfoPresentable,
		using options: Options,
		icon: UIImage?,
		certificate: CertificatePair?,
		completion: @escaping (Error?) -> Void
	) {
		// Snapshot Core Data objects on the main thread. The signing pipeline
		// runs on a background task and must not touch managed objects.
		Task { @MainActor in
			let appName = app.name ?? "unknown"
			LoggingManager.info("Preparing to sign \(appName) (\(app.identifier ?? "unknown"))", category: "Signing")
			
					guard let appSnapshot = SigningAppSnapshot(app: app) else {
			let error = SigningFileHandlerError.appNotFound
			LoggingManager.error(error, category: "Signing", context: "Signing failed")
			completion(error)
			return
		}
			let certificateSnapshot = certificate.flatMap { SigningCertificateSnapshot(cert: $0) }
			
			#if !targetEnvironment(macCatalyst)
			if #available(iOS 16.1, *) {
				_ = await PortalLiveActivityManager.shared.beginSigning(appID: appSnapshot.uuid, title: appName)
			}
			#endif
			
			let result: Result<SigningHandler.Result, Error> = await Task.detached(priority: .userInitiated) {
				let handler = SigningHandler(app: appSnapshot, options: options, certificate: certificateSnapshot)
				handler.appIcon = icon
				handler.progressHandler = { progress, status in
					#if !targetEnvironment(macCatalyst)
					if #available(iOS 16.1, *) {
						await PortalLiveActivityManager.shared.updateSigning(appID: appSnapshot.uuid, progress: progress, status: status)
					}
					#endif
				}
				
				do {
					try await handler.copy()
					#if !targetEnvironment(macCatalyst)
					if #available(iOS 16.1, *) {
						await PortalLiveActivityManager.shared.updateSigning(appID: appSnapshot.uuid, progress: 0.15, status: "Preparing")
					}
					#endif
					try await handler.modify()
					let output = handler.output()
					try? await handler.clean()
					return .success(output)
				} catch {
					try? await handler.clean()
					return .failure(error)
				}
			}.value
			
			switch result {
			case .success(let output):
				// Add to Core Data on the main thread only.
				Storage.shared.addSigned(
					uuid: output.uuid,
					source: app.source,
					certificate: options.signingOption == .onlyModify ? nil : certificate,
					appName: output.appName,
					appIdentifier: output.appIdentifier,
					appVersion: output.appVersion,
					appIcon: output.appIcon
				) { _ in
					LoggingManager.info("[\(output.uuid)] Added to database", category: "Signing")
				}
				Storage.shared.copySourceMetadata(
					from: app.uuid,
					to: output.uuid,
					kind: .signed
				)
				LoggingManager.info("Signing finished for \(output.appName ?? appName)", category: "Signing")
				#if !targetEnvironment(macCatalyst)
				if #available(iOS 16.1, *) {
					await PortalLiveActivityManager.shared.finishSigning(
						appID: appSnapshot.uuid,
						signedAppID: output.uuid,
						title: output.appName ?? appName,
						succeeded: true,
						willInstall: options.post_installAppAfterSigned
					)
				}
				#endif
				PortalNotificationManager.shared.notifySigningCompleted(appName: output.appName ?? appName, appIdentifier: output.appIdentifier)
				completion(nil)
			case .failure(let error):
				LoggingManager.error(error, category: "Signing", context: "Signing failed")
				#if !targetEnvironment(macCatalyst)
				if #available(iOS 16.1, *) {
					await PortalLiveActivityManager.shared.finishSigning(
						appID: appSnapshot.uuid,
						signedAppID: nil,
						title: appName,
						succeeded: false,
						willInstall: false
					)
				}
				#endif
				PortalNotificationManager.shared.notifySigningFailed(appName: appName, error: error.localizedDescription)
				completion(error)
			}
		}
	}
	
	static func handleCertificateFiles(
		p12URL: URL,
		provisionURL: URL,
		p12Password: String,
		certificateName: String = "",
		isDefault: Bool = false,
		importedCert: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		Task.detached {
			let handler = CertificateFileHandler(
				key: p12URL,
				provision: provisionURL,
				password: p12Password,
				nickname: certificateName.isEmpty ? nil : certificateName,
				isDefault: isDefault,
				importedCert: importedCert
			)
			
			do {
				try await handler.copy()
				try await handler.addToDatabase()
				await MainActor.run {
					completion(nil)
				}
			} catch {
				await MainActor.run {
					completion(error)
				}
			}
		}
	}
	
	static func checkPasswordForCertificate(
		for key: URL,
		with password: String,
		using provision: URL
	) -> Bool {
		defer {
			password_check_fix_free(provision.path)
		}
		
		password_check_fix(provision.path)
		
		if (!p12_password_check(key.path, password)) {
			return false
		}
		
		return true
	}
	
	static func downloadSSLCertificates(
		from urlString: String,
		completion: @escaping (Bool) -> Void
	) {
		NBFetchService().fetch(from: urlString, cachePolicy: .reloadIgnoringLocalCacheData) { (result: Result<ServerPackModel, Error>) in
			switch result {
			case .success(let pack):
				do {
					try FileManager.forceWrite(content: pack.key, to: "server.pem")
					try FileManager.forceWrite(content: pack.cert, to: "server.crt")
					try FileManager.forceWrite(content: pack.info.domains.commonName, to: "commonName.txt")
					completion(true)
				} catch {
					completion(false)
				}
			case .failure(_):
				completion(false)
			}
		}
	}
	
	static func handleSource(
		_ urlString: String,
		competion: @escaping () -> Void
	) {
		guard let url = URL(string: urlString) else { return }
		
		NBFetchService().fetch<ASRepository>(from: url) { (result: Result<ASRepository, Error>) in
			switch result {
			case .success(let data):
				let id = data.id ?? url.absoluteString
				
				if !Storage.shared.sourceExists(id) {
					Storage.shared.addSource(url, repository: data, id: id) { _ in
						competion()
					}
				} else {
					DispatchQueue.main.async {
						UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Repository already added."))
					}
				}
			case .failure(let error):
				DispatchQueue.main.async {
					UIAlertController.showAlertWithOk(title: .localized("Error"), message: error.localizedDescription)
				}
			}
		}
	}
	
	static func exportCertificateAndOpenUrl(using template: String) {
		func performExport(for certificate: CertificatePair) {
			guard
				let certificateKeyFile = Storage.shared.getFile(.certificate, from: certificate),
				let certificateKeyFileData = try? Data(contentsOf: certificateKeyFile)
			else {
				return
			}
			
			let base64encodedCert = certificateKeyFileData.base64EncodedString()
			
			var allowedQueryParamAndKey = NSCharacterSet.urlQueryAllowed
			allowedQueryParamAndKey.remove(charactersIn: ";/?:@&=+$, ")
			
			guard let encodedCert = base64encodedCert.addingPercentEncoding(withAllowedCharacters: allowedQueryParamAndKey) else {
				return
			}
			
			let urlStr = template
				.replacingOccurrences(of: "$(BASE64_CERT)", with: encodedCert)
				.replacingOccurrences(of: "$(PASSWORD)", with: certificate.password ?? "")
			
			guard let callbackUrl = URL(string: urlStr) else {
				return
			}
			
			UIApplication.shared.open(callbackUrl)
		}
		
		let certificates = Storage.shared.getAllCertificates()
		guard !certificates.isEmpty else { return }
		
		DispatchQueue.main.async {
			var selectionActions: [UIAlertAction] = []
			
			for cert in certificates {
				var title: String
				let decoded = Storage.shared.getProvisionFileDecoded(for: cert)
				
				title = cert.nickname ?? decoded?.Name ?? .localized("Unknown")
				
				if let getTaskAllow = decoded?.Entitlements?["get-task-allow"]?.value as? Bool, getTaskAllow == true {
					title = "🐞 \(title)"
				}
				
				let selectAction = UIAlertAction(title: title, style: .default) { _ in
					performExport(for: cert)
				}
				selectionActions.append(selectAction)
			}
			
			UIAlertController.showAlertWithCancel(
				title: .localized("Export Certificate"),
				message: .localized("Do you want to export your certificate to an external app? That app will be able to sign apps using your certificate."),
				style: .alert,
				actions: selectionActions
			)
		}
	}
}
