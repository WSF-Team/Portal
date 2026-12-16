import Foundation
import UIKit
import NimbleExtensions

enum PortalUpdateChecker {
	private struct VersionInfo: Decodable {
		let version: String
		let url: URL?
	}
	
	private struct ReleaseInfo: Decodable {
		let tagName: String
		let htmlURL: URL?
		
		enum CodingKeys: String, CodingKey {
			case tagName = "tag_name"
			case htmlURL = "html_url"
		}
	}
	
	private static let releasesURL = URL(string: "https://github.com/WSF-Team/Portal/releases/latest")!
	private static let latestReleaseURL = URL(string: "https://api.github.com/repos/WSF-Team/Portal/releases/latest")!
	private static let versionURL = URL(string: "https://raw.githubusercontent.com/WSF-Team/Portal/main/version.json")!
	@MainActor private static var didCheck = false
	
	@MainActor
	static func checkForUpdate() async {
		guard !didCheck else { return }
		didCheck = true
		
		do {
			let info: VersionInfo
			if let release = try? await fetch(ReleaseInfo.self, from: latestReleaseURL) {
				info = VersionInfo(version: release.tagName, url: release.htmlURL ?? releasesURL)
			} else {
				info = try await fetch(VersionInfo.self, from: versionURL)
			}
			
			let localVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
			
			guard isVersion(info.version, newerThan: localVersion) else { return }
			
			var actions: [UIAlertAction] = []
			if let url = info.url {
				actions.append(UIAlertAction(title: .localized("Update"), style: .default) { _ in
					UIApplication.open(url)
				})
			}
			
			UIAlertController.showAlertWithCancel(
				title: .localized("Update Available"),
				message: .localized(
					"Portal %@ is available. You are using version %@.",
					arguments: normalizedVersion(info.version), normalizedVersion(localVersion)
				),
				actions: actions
			)
		} catch {
			return
		}
	}
	
	private static func fetch<T: Decodable>(_ type: T.Type, from url: URL) async throws -> T {
		var request = URLRequest(url: url)
		request.cachePolicy = .reloadIgnoringLocalCacheData
		request.timeoutInterval = 10
		
		let (data, response) = try await URLSession.shared.data(for: request)
		guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
			throw URLError(.badServerResponse)
		}
		
		return try JSONDecoder().decode(type, from: data)
	}
	
	static func isVersion(_ remoteVersion: String, newerThan localVersion: String) -> Bool {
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
	
	private static func versionComponents(_ version: String) -> [Int] {
		normalizedVersion(version)
			.split(separator: ".")
			.map { component in
				Int(component.prefix(while: \.isNumber)) ?? 0
			}
	}
	
	private static func normalizedVersion(_ version: String) -> String {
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
