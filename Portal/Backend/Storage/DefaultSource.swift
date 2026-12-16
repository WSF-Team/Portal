import Foundation

enum DefaultSource {
	static let identifier = "com.stik.stikdebug"
	static let url = URL(string: "https://stikdebug.xyz/index.json")!
	static let name = "StikDebug Source"
	static let iconURL = URL(string: "https://github.com/StikDebug/StikDebug/blob/main/assets/StikDebug.png?raw=true")
	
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
