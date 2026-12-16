import Foundation

enum DefaultSource {
	static let identifier = "com.wsfteam.portal-repo"
	static let url = URL(string: "https://raw.githubusercontent.com/WSF-Team/Portal/main/repo.json")!
	static let name = "Portal Repository"
	static let iconURL = URL(string: "https://raw.githubusercontent.com/WSF-Team/Portal/main/Portal/Resources/Assets.xcassets/AppIcon.appiconset/portal.png")
	
	static func matches(_ source: AltSource) -> Bool {
		if source.identifier == identifier {
			return true
		}
		
		return normalizedURL(source.sourceURL) == normalizedURL(url)
	}
	
	private static func normalizedURL(_ url: URL?) -> String? {
		guard let url else { return nil }
		var string = url.absoluteString.lowercased()
		if string.hasSuffix("/") {
			string.removeLast()
		}
		return string
	}
}
