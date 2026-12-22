import Foundation
#if !targetEnvironment(macCatalyst)
import ActivityKit

@available(iOS 16.1, *)
struct PortalActivityAttributes: ActivityAttributes {
	struct ContentState: Codable, Hashable {
		var title: String
		var progress: Double
		var status: String
	}
	
	var downloadID: String
}

@MainActor
final class PortalLiveActivityManager {
	static let shared = PortalLiveActivityManager()
	private var activities: [String: Any] = [:]
	
	private init() {}
	
	func start(downloadID: String, title: String, status: String = "Downloading") async {
		guard #available(iOS 16.1, *),
		      UserDefaults.standard.object(forKey: "Portal.notifications.liveActivities") as? Bool ?? true,
		      ActivityAuthorizationInfo().areActivitiesEnabled
		else { return }
		let attributes = PortalActivityAttributes(downloadID: downloadID)
		let state = PortalActivityAttributes.ContentState(title: title, progress: 0, status: status)
		do {
			activities[downloadID] = try Activity.request(attributes: attributes, contentState: state, pushType: nil)
		} catch {
			// Live Activities are optional; downloads continue normally if iOS declines the request.
		}
	}
	
	func update(downloadID: String, progress: Double, status: String = "Downloading") async {
		guard #available(iOS 16.1, *), let activity = activities[downloadID] as? Activity<PortalActivityAttributes> else { return }
		let state = PortalActivityAttributes.ContentState(title: activity.contentState.title, progress: min(max(progress, 0), 1), status: status)
		await activity.update(using: state)
	}
	
	func finish(downloadID: String, succeeded: Bool) async {
		guard #available(iOS 16.1, *), let activity = activities.removeValue(forKey: downloadID) as? Activity<PortalActivityAttributes> else { return }
		let state = PortalActivityAttributes.ContentState(title: activity.contentState.title, progress: succeeded ? 1 : activity.contentState.progress, status: succeeded ? "Ready" : "Stopped")
		await activity.end(using: state, dismissalPolicy: .after(Date().addingTimeInterval(8)))
	}
	
	func stopAll() async {
		guard #available(iOS 16.1, *) else { return }
		for activity in Activity<PortalActivityAttributes>.activities {
			await activity.end(dismissalPolicy: .immediate)
		}
		activities.removeAll()
	}
}
#endif
