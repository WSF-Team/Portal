import Foundation
import UniversalSigningKit

/// Reads the real platform of a stored app with the UniversalSigningKit bundle
/// inspector. Results are cached by app UUID because inspection reads the
/// Mach-O headers on disk. Used for library badges and the platform filter.
enum LibraryPlatformBadge {
	private static let cache = NSCache<NSString, NSString>()

	static func platform(for app: AppInfoPresentable) -> USKPlatform? {
		guard let uuid = app.uuid else { return nil }
		let key = uuid as NSString
		if let cached = cache.object(forKey: key) {
			return knownPlatform(named: cached as String)
		}
		guard let directory = Storage.shared.getAppDirectory(for: app),
			let graph = try? USKBundleInspector.inspectPackage(at: directory),
			let root = graph.nodes[graph.rootID] else {
			return nil
		}
		cache.setObject(root.platform.name as NSString, forKey: key)
		return root.platform
	}

	/// Short label for UI badges, e.g. "tvOS".
	static func label(for platform: USKPlatform) -> String {
		switch platform {
		case .iOS, .iOSSimulator: return "iOS"
		case .tvOS, .tvOSSimulator: return "tvOS"
		case .watchOS, .watchOSSimulator: return "watchOS"
		case .visionOS, .visionOSSimulator: return "visionOS"
		case .macOS, .maccatalyst: return "macOS"
		default: return platform.name
		}
	}

	static func label(for app: AppInfoPresentable) -> String? {
		guard let platform = platform(for: app) else { return nil }
		return label(for: platform)
	}

	private static func knownPlatform(named name: String) -> USKPlatform? {
		switch name {
		case "iOS": return .iOS
		case "tvOS": return .tvOS
		case "watchOS": return .watchOS
		case "visionOS Simulator": return .visionOSSimulator
		case "visionOS": return .visionOS
		case "macOS": return .macOS
		case "Mac Catalyst": return .maccatalyst
		case "iOS Simulator": return .iOSSimulator
		case "tvOS Simulator": return .tvOSSimulator
		case "watchOS Simulator": return .watchOSSimulator
		default: return nil
		}
	}
}
