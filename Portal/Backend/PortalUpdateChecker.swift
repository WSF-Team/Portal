import Foundation
import UIKit
import NimbleExtensions

@MainActor
final class PortalUpdateChecker: ObservableObject {
	struct Update: Equatable {
		let version: String
		let localVersion: String
		let url: URL
	}
	
	private struct VersionInfo: Decodable {
		let version: String
		let url: URL?
	}
	
	static let shared = PortalUpdateChecker()
	
	private static let releasesURL = URL(string: "https://github.com/WSF-Team/Portal/releases/latest")!
	private static let versionURL = URL(string: "https://raw.githubusercontent.com/WSF-Team/Portal/main/version.json")!
	
	@Published private(set) var availableUpdate: Update?
	private var _isChecking = false
	
	private init() {}
	
	func checkForUpdate() async {
		guard !_isChecking else { return }
		_isChecking = true
		defer { _isChecking = false }
		
		guard let info = try? await Self.fetch(VersionInfo.self, from: Self.versionURL) else { return }
		
		let localVersion = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
		
		guard Self.isVersion(info.version, newerThan: localVersion) else {
			availableUpdate = nil
			return
		}
		
		availableUpdate = Update(
			version: Self.normalizedVersion(info.version),
			localVersion: Self.normalizedVersion(localVersion),
			url: info.url ?? Self.releasesURL
		)
	}
	
	func dismiss() {
		availableUpdate = nil
	}
	
	private static func fetch<T: Decodable>(_ type: T.Type, from url: URL) async throws -> T {
		var request = URLRequest(url: url)
		request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
		request.timeoutInterval = 10
		
		let (data, response) = try await URLSession.shared.data(for: request)
		guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
			throw URLError(.badServerResponse)
		}
		
		return try JSONDecoder().decode(type, from: data)
	}
	
	nonisolated static func isVersion(_ remoteVersion: String, newerThan localVersion: String) -> Bool {
		let remoteComponents = versionComponents(remoteVersion)
		let localComponents = versionComponents(localVersion)
		let count = max(remoteComponents.count, localComponents.count)
		
		for index in 0..<count {
			let remote = index < remoteComponents.count ? remoteComponents[index] : 0
			let local = index < localComponents.count ? localComponents[index] : 0
			
			if remote > local { return true }
			if remote < local { return false }
		}
		
		return false
	}
	
	private nonisolated static func versionComponents(_ version: String) -> [Int] {
		normalizedVersion(version)
			.split(separator: ".")
			.map { component in
				Int(component.prefix(while: \.isNumber)) ?? 0
			}
	}
	
	private nonisolated static func normalizedVersion(_ version: String) -> String {
		var version = version.trimmingCharacters(in: .whitespacesAndNewlines)
		if version.lowercased().hasPrefix("v") {
			version.removeFirst()
		}
		if let suffixIndex = version.firstIndex(of: "-") {
			version = String(version[..<suffixIndex])
		}
		return version
	}
}
