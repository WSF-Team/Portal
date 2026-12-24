import Combine
import Foundation

final class RefreshDownloadsSettings: ObservableObject {
	static let shared = RefreshDownloadsSettings()
	
	private let _defaults = UserDefaults.standard
	
	@Published var automaticSourceRefreshEnabled: Bool {
		didSet { _defaults.set(automaticSourceRefreshEnabled, forKey: "Portal.automaticSourceRefreshEnabled") }
	}
	@Published var startupRefreshEnabled: Bool {
		didSet { _defaults.set(startupRefreshEnabled, forKey: "Portal.startupRefreshEnabled") }
	}
	@Published var automaticUpdateChecksEnabled: Bool {
		didSet { _defaults.set(automaticUpdateChecksEnabled, forKey: "Portal.automaticUpdateChecksEnabled") }
	}
	@Published var refreshHours: Int {
		didSet { _defaults.set(refreshHours, forKey: "Portal.sourceRefreshHours") }
	}
	@Published var refreshMinutes: Int {
		didSet { _defaults.set(refreshMinutes, forKey: "Portal.sourceRefreshMinutes") }
	}
	@Published var refreshSeconds: Int {
		didSet { _defaults.set(refreshSeconds, forKey: "Portal.sourceRefreshSeconds") }
	}
	@Published var allowsCellularDownloads: Bool {
		didSet { _defaults.set(allowsCellularDownloads, forKey: "Portal.allowsCellularDownloads") }
	}
	@Published var backgroundRefreshEnabled: Bool {
		didSet { _defaults.set(backgroundRefreshEnabled, forKey: "Portal.backgroundRefreshEnabled") }
	}
	
	var sourceCacheLifetime: TimeInterval {
		max(1, TimeInterval(refreshHours * 3_600 + refreshMinutes * 60 + refreshSeconds))
	}
	
	private init() {
		automaticSourceRefreshEnabled = _defaults.object(forKey: "Portal.automaticSourceRefreshEnabled") as? Bool ?? true
		automaticUpdateChecksEnabled = _defaults.object(forKey: "Portal.automaticUpdateChecksEnabled") as? Bool ?? true
		startupRefreshEnabled = _defaults.object(forKey: "Portal.startupRefreshEnabled") as? Bool ?? true
		refreshHours = _defaults.object(forKey: "Portal.sourceRefreshHours") as? Int ?? 6
		refreshMinutes = _defaults.object(forKey: "Portal.sourceRefreshMinutes") as? Int ?? 0
		refreshSeconds = _defaults.object(forKey: "Portal.sourceRefreshSeconds") as? Int ?? 0
		allowsCellularDownloads = _defaults.object(forKey: "Portal.allowsCellularDownloads") as? Bool ?? true
		backgroundRefreshEnabled = _defaults.object(forKey: "Portal.backgroundRefreshEnabled") as? Bool ?? true
	}
}
