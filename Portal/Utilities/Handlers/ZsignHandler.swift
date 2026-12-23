import Foundation
import Zsign
import UIKit

final class ZsignHandler {
	var hadError: Error?
	
	private var _appUrl: URL
	private var _options: Options
	private var _certificate: SigningCertificateSnapshot?
	
	init(
		appUrl: URL,
		options: Options = OptionsManager.shared.options,
		certificate: SigningCertificateSnapshot? = nil
	) {
		self._appUrl = appUrl
		self._options = options
		self._certificate = certificate
	}
	
	func disinject() async throws {
		guard !_options.disInjectionFiles.isEmpty else {
			return
		}
		
		let bundle = Bundle(url: _appUrl)
		let execPath = _appUrl.appendingPathComponent(bundle?.exec ?? "").relativePath
		
		LoggingManager.verbose("Removing injected libraries from \(execPath)", category: "Signing")
		if !Zsign.removeDylibs(appExecutable: execPath, using: _options.disInjectionFiles) {
			throw SigningFileHandlerError.disinjectFailed
		}
	}
	
	func sign() async throws {
		guard let cert = _certificate else {
			throw SigningFileHandlerError.missingCertifcate
		}
		guard !cert.p12Path.isEmpty, !cert.provisionPath.isEmpty else {
			LoggingManager.error("Certificate files are missing for signing", category: "Signing")
			throw SigningFileHandlerError.signFailed
		}

		let _ = Zsign.sign(
			appPath: _appUrl.relativePath,
			provisionPath: cert.provisionPath,
			p12Path: cert.p12Path,
			p12Password: cert.password,
			entitlementsPath: _options.appEntitlementsFile?.path ?? "",
			removeProvision: !_options.removeProvisioning,
			completion: { success in
				if !success {
					self.hadError = SigningFileHandlerError.signFailed
					LoggingManager.error("Zsign reported a signing failure", category: "Signing")
				} else {
					LoggingManager.info("Zsign finished signing", category: "Signing")
				}
			}
		)
	}
	
	func adhocSign() async throws {
		let _ = Zsign.sign(
			appPath: _appUrl.relativePath,
			entitlementsPath: _options.appEntitlementsFile?.path ?? "",
			adhoc: true,
			removeProvision: !_options.removeProvisioning,
			completion: { success in
				if !success {
					self.hadError = SigningFileHandlerError.signFailed
					LoggingManager.error("Zsign reported an ad-hoc signing failure", category: "Signing")
				}
			}
		)
	}
}
