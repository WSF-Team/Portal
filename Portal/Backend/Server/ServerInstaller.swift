import Foundation
import Vapor
import NIOSSL
import NIOTLS
import SwiftUI

class ServerInstaller: Identifiable, ObservableObject {
	let id = UUID()
	private(set) var port: Int = 0
	private var _needsShutdown = false

	var packageUrl: URL?
	/// Optional manifest supplied by WatchSigningKit (`USKInstallationResult.manifest`).
	/// When set, it is served instead of the default manifest.
	var manifestOverride: Data?
	var app: AppInfoPresentable
	@ObservedObject var viewModel: InstallerStatusViewModel
	private var _server: Application?

	init(app: AppInfoPresentable, viewModel: InstallerStatusViewModel) throws {
		self.app = app
		self.viewModel = viewModel

		var lastError: Error?
		for _ in 0..<10 {
			let candidate = Int.random(in: 4000...8000)
			do {
				let server = try setupApp(port: candidate)
				do {
					try _configureRoutes(on: server)
					try server.server.start()
				} catch {
					server.server.shutdown()
					server.shutdown()
					throw error
				}
				self._server = server
				self.port = candidate
				_needsShutdown = true
				return
			} catch {
				lastError = error
			}
		}
		throw lastError ?? Abort(.internalServerError, reason: "Unable to bind install server")
	}

	deinit {
		_shutdownServer()
	}
		
	private func _configureRoutes(on server: Application) throws {
		server.get("*") { [weak self] req in
			guard let self else { return Response(status: .badGateway) }
			switch req.url.path {
			case plistEndpoint.path:
				self._updateStatus(.sendingManifest)
				return Response(status: .ok, version: req.version, headers: [
					"Content-Type": "text/xml",
				], body: .init(data: self.manifestOverride ?? installManifestData))
			case displayImageSmallEndpoint.path:
				return Response(status: .ok, version: req.version, headers: [
					"Content-Type": "image/png",
				], body: .init(data: displayImageSmallData))
			case displayImageLargeEndpoint.path:
				return Response(status: .ok, version: req.version, headers: [
					"Content-Type": "image/png",
				], body: .init(data: displayImageLargeData))
			case payloadEndpoint.path:
				guard let packageUrl = packageUrl else {
					return Response(status: .notFound)
				}
				
				self._updateStatus(.sendingPayload)
				
				return req.fileio.streamFile(
					at: packageUrl.path
				) { result in
					switch result {
					case .success:
						self._updateStatus(.installing)
					case .failure(let error):
						self._updateStatus(.broken(error))
					}

				}
			default:
				return Response(status: .notFound)
			}
		}
	}
	
	private func _shutdownServer() {
		guard _needsShutdown else { return }
		
		_needsShutdown = false
		_server?.server.shutdown()
		_server?.shutdown()
	}
	
	private func _updateStatus(_ newStatus: InstallerStatusViewModel.InstallerStatus) {
		DispatchQueue.main.async {
			self.viewModel.status = newStatus
		}
	}
		
	func getServerMethod() -> Int {
		UserDefaults.standard.integer(forKey: "Portal.serverMethod")
	}
	
	func getIPFix() -> Bool {
		UserDefaults.standard.bool(forKey: "Portal.ipFix")
	}
}
