import Foundation
#if !targetEnvironment(macCatalyst)
import ActivityKit

@available(iOS 16.1, *)
struct PortalActivityAttributes: ActivityAttributes {
	struct ContentState: Codable, Hashable {
		var title: String
		var progress: Double
		var status: String
		var symbol: String?
	}
	
	var downloadID: String
}

@available(iOS 16.1, *)
@MainActor
final class PortalLiveActivityManager {
	static let shared = PortalLiveActivityManager()
	
	private var activities: [String: Activity<PortalActivityAttributes>] = [:]
	private static let _appMapKey = "Portal.liveActivityAppMap"
	private static let _downloadMapKey = "Portal.liveActivityDownloadMap"
	
	private init() {}
	
	// MARK: - Activity lookup and persistence
	
	private func _refreshActivities() {
		guard #available(iOS 16.1, *) else { return }
		for activity in Activity<PortalActivityAttributes>.activities {
			let id = activity.attributes.downloadID
			if activity.activityState == .ended || activity.activityState == .dismissed {
				activities.removeValue(forKey: id)
			} else {
				activities[id] = activity
			}
		}
	}
	
	private func _appMap() -> [String: String] {
		UserDefaults.standard.dictionary(forKey: Self._appMapKey) as? [String: String] ?? [:]
	}
	
	private func _saveAppMap(_ map: [String: String]) {
		UserDefaults.standard.set(map, forKey: Self._appMapKey)
	}
	
	private func _downloadMap() -> [String: String] {
		UserDefaults.standard.dictionary(forKey: Self._downloadMapKey) as? [String: String] ?? [:]
	}
	
	private func _saveDownloadMap(_ map: [String: String]) {
		UserDefaults.standard.set(map, forKey: Self._downloadMapKey)
	}
	
	private func _mapDownloadLink(appID: String, downloadID: String) {
		var appMap = _appMap()
		appMap[appID] = downloadID
		_saveAppMap(appMap)
		var downloadMap = _downloadMap()
		downloadMap[downloadID] = appID
		_saveDownloadMap(downloadMap)
	}
	
	private func _clearLinks(forDownloadID downloadID: String) {
		var appMap = _appMap()
		let appIDs = appMap.filter { $0.value == downloadID }.map(\.key)
		for appID in appIDs { appMap.removeValue(forKey: appID) }
		_saveAppMap(appMap)
		var downloadMap = _downloadMap()
		downloadMap.removeValue(forKey: downloadID)
		for (key, value) in downloadMap where value == downloadID {
			downloadMap.removeValue(forKey: key)
		}
		_saveDownloadMap(downloadMap)
	}
	
	private func _activity(forAppID appID: String) -> (id: String, activity: Activity<PortalActivityAttributes>)? {
		_refreshActivities()
		guard let downloadID = _appMap()[appID],
		      let activity = activities[downloadID] ?? Activity<PortalActivityAttributes>.activities.first(where: { $0.attributes.downloadID == downloadID })
		else { return nil }
		activities[downloadID] = activity
		return (downloadID, activity)
	}
	
	private func _requestActivity(downloadID: String, title: String, status: String, progress: Double, symbol: String) async -> Activity<PortalActivityAttributes>? {
		guard #available(iOS 16.1, *),
		      UserDefaults.standard.object(forKey: "Portal.notifications.liveActivities") as? Bool ?? true,
		      ActivityAuthorizationInfo().areActivitiesEnabled
		else { return nil }
		if let existing = activities[downloadID] ?? Activity<PortalActivityAttributes>.activities.first(where: { $0.attributes.downloadID == downloadID }) {
			activities[downloadID] = existing
			return existing
		}
		let attributes = PortalActivityAttributes(downloadID: downloadID)
		let state = PortalActivityAttributes.ContentState(title: title, progress: progress, status: status, symbol: symbol)
		do {
			let activity = try Activity.request(attributes: attributes, contentState: state, pushType: nil)
			activities[downloadID] = activity
			return activity
		} catch {
			return nil
		}
	}
	
	/// Turns the setting on and, when iOS blocks Live Activities for this app,
	/// opens the Portal page in the Settings app so the user can allow them.
	func requestAuthorization() async {
		guard #available(iOS 16.1, *) else { return }
		UserDefaults.standard.set(true, forKey: "Portal.notifications.liveActivities")
		guard !ActivityAuthorizationInfo().areActivitiesEnabled else { return }
		if let url = URL(string: UIApplication.openSettingsURLString) {
			await UIApplication.shared.open(url)
		}
	}
	
	// MARK: - Download stage
	
	func start(downloadID: String, title: String, status: String = "Downloading") async {
		guard #available(iOS 16.1, *) else { return }
		_refreshActivities()
		_ = await _requestActivity(downloadID: downloadID, title: title, status: status, progress: 0, symbol: "arrow.down.circle.fill")
	}
	
	func update(downloadID: String, progress: Double, status: String = "Downloading", symbol: String? = nil) async {
		guard #available(iOS 16.1, *) else { return }
		_refreshActivities()
		guard let activity = activities[downloadID] ?? Activity<PortalActivityAttributes>.activities.first(where: { $0.attributes.downloadID == downloadID && $0.activityState == .active }) else { return }
		activities[downloadID] = activity
		let state = PortalActivityAttributes.ContentState(
			title: activity.contentState.title,
			progress: min(max(progress, 0), 1),
			status: status,
			symbol: symbol ?? activity.contentState.symbol
		)
		await activity.update(using: state)
	}
	
	/// Keeps the download activity alive and links it to the imported app so
	/// the same activity can continue while the app is signed and installed.
	func importedAppIsReady(appID: String, downloadID: String) async {
		guard #available(iOS 16.1, *) else { return }
		_refreshActivities()
		let activity = activities[downloadID] ?? Activity<PortalActivityAttributes>.activities.first(where: { $0.attributes.downloadID == downloadID && $0.activityState == .active })
		guard let activity else { return }
		activities[downloadID] = activity
		_mapDownloadLink(appID: appID, downloadID: downloadID)
		let state = PortalActivityAttributes.ContentState(
			title: activity.contentState.title,
			progress: 1,
			status: "Ready to Sign",
			symbol: "checkmark.circle.fill"
		)
		await activity.update(using: state)
	}
	
	func finish(downloadID: String, succeeded: Bool) async {
		guard #available(iOS 16.1, *) else { return }
		_refreshActivities()
		guard let activity = activities.removeValue(forKey: downloadID) ?? Activity<PortalActivityAttributes>.activities.first(where: { $0.attributes.downloadID == downloadID }) else {
			_clearLinks(forDownloadID: downloadID)
			return
		}
		let state = PortalActivityAttributes.ContentState(
			title: activity.contentState.title,
			progress: succeeded ? 1 : activity.contentState.progress,
			status: succeeded ? "Ready" : "Stopped",
			symbol: succeeded ? "checkmark.circle.fill" : "xmark.circle.fill"
		)
		_clearLinks(forDownloadID: downloadID)
		await activity.end(using: state, dismissalPolicy: .after(Date().addingTimeInterval(8)))
	}
	
	// MARK: - Signing stage
	
	/// Returns the activity ID used for signing. Reuses the download activity
	/// when the app comes from a download; otherwise starts a new activity.
	func beginSigning(appID: String, title: String) async -> String {
		guard #available(iOS 16.1, *) else { return UUID().uuidString }
		if let existing = _activity(forAppID: appID) {
			let state = PortalActivityAttributes.ContentState(
				title: existing.activity.contentState.title,
				progress: 0.08,
				status: "Signing",
				symbol: "signature"
			)
			await existing.activity.update(using: state)
			return existing.id
		}
		let downloadID = "signing-\(appID.isEmpty ? UUID().uuidString : appID)"
		let activity = await _requestActivity(downloadID: downloadID, title: title, status: "Signing", progress: 0.08, symbol: "signature")
		if let activity {
			_mapDownloadLink(appID: appID, downloadID: downloadID)
			_ = activity
		}
		return downloadID
	}
	
	func updateSigning(appID: String, progress: Double, status: String) async {
		guard #available(iOS 16.1, *), let existing = _activity(forAppID: appID) else { return }
		let state = PortalActivityAttributes.ContentState(
			title: existing.activity.contentState.title,
			progress: min(max(progress, 0), 1),
			status: status,
			symbol: "signature"
		)
		await existing.activity.update(using: state)
	}
	
	func finishSigning(appID: String, signedAppID: String?, title: String, succeeded: Bool, willInstall: Bool) async {
		guard #available(iOS 16.1, *) else { return }
		guard let existing = _activity(forAppID: appID) else { return }
		if succeeded {
			let state = PortalActivityAttributes.ContentState(
				title: existing.activity.contentState.title,
				progress: 1,
				status: willInstall ? "Signed — Installing" : "Signed",
				symbol: "checkmark.seal.fill"
			)
			await existing.activity.update(using: state)
			if willInstall, let signedAppID, !signedAppID.isEmpty {
				var appMap = _appMap()
				appMap.removeValue(forKey: appID)
				appMap[signedAppID] = existing.id
				_saveAppMap(appMap)
			} else {
				activities.removeValue(forKey: existing.id)
				_clearLinks(forDownloadID: existing.id)
				await existing.activity.end(using: state, dismissalPolicy: .after(Date().addingTimeInterval(8)))
			}
		} else {
			let state = PortalActivityAttributes.ContentState(
				title: existing.activity.contentState.title,
				progress: existing.activity.contentState.progress,
				status: "Signing failed",
				symbol: "xmark.seal.fill"
			)
			activities.removeValue(forKey: existing.id)
			_clearLinks(forDownloadID: existing.id)
			await existing.activity.end(using: state, dismissalPolicy: .after(Date().addingTimeInterval(8)))
		}
	}
	
	// MARK: - Install stage
	
	/// Returns the activity ID used for packaging and installing. Reuses the
	/// signing activity when the app was just signed; otherwise starts a new one.
	func beginInstall(appID: String, title: String) async -> String {
		guard #available(iOS 16.1, *) else { return UUID().uuidString }
		if let existing = _activity(forAppID: appID) {
			let state = PortalActivityAttributes.ContentState(
				title: existing.activity.contentState.title,
				progress: 0.05,
				status: "Preparing Install",
				symbol: "shippingbox.fill"
			)
			await existing.activity.update(using: state)
			return existing.id
		}
		let downloadID = "install-\(appID.isEmpty ? UUID().uuidString : appID)"
		_ = await _requestActivity(downloadID: downloadID, title: title, status: "Preparing Install", progress: 0.05, symbol: "shippingbox.fill")
		if _appMap()[appID] == nil, !appID.isEmpty {
			_mapDownloadLink(appID: appID, downloadID: downloadID)
		}
		return downloadID
	}
	
	func stopAll() async {
		guard #available(iOS 16.1, *) else { return }
		for activity in Activity<PortalActivityAttributes>.activities {
			await activity.end(dismissalPolicy: .immediate)
		}
		activities.removeAll()
		UserDefaults.standard.removeObject(forKey: Self._appMapKey)
		UserDefaults.standard.removeObject(forKey: Self._downloadMapKey)
	}
}
#endif
