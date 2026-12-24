import SwiftUI
import UIKit
import UserNotifications
#if !targetEnvironment(macCatalyst)
import ActivityKit
#endif

struct NotificationsView: View {
	@AppStorage("Portal.notifications.liveActivities") private var _liveActivitiesEnabled = true
	@StateObject private var _notificationManager = PortalNotificationManager.shared
	
	private var _hasNotificationAccess: Bool {
		switch _notificationManager.authorizationStatus {
		case .authorized, .provisional, .ephemeral: true
		default: false
		}
	}
	
	var body: some View {
		Form {
			Section {
				Toggle("Live Activities", isOn: $_liveActivitiesEnabled)
					.onChange(of: _liveActivitiesEnabled) { enabled in
						if !enabled {
							#if !targetEnvironment(macCatalyst)
							Task {
								if #available(iOS 16.1, *) {
									await PortalLiveActivityManager.shared.stopAll()
								}
							}
							#endif
						}
					}
				Button("Allow Live Activities") {
					_liveActivitiesEnabled = true
					#if !targetEnvironment(macCatalyst)
					if #available(iOS 16.1, *) {
						Task { await PortalLiveActivityManager.shared.requestAuthorization() }
					}
					#endif
				}
				.guidanceTip(.liveActivity)
			} header: { Text("Live Activities") } footer: {
				Text("One Live Activity follows an app from download to signing and install. It shows progress and the current step.")
			}
			
			if !_hasNotificationAccess {
				Section {
					Button("Allow Notifications") {
						Task {
							if _notificationManager.authorizationStatus == .denied {
								if let url = URL(string: UIApplication.openSettingsURLString) {
									await UIApplication.shared.open(url)
								}
							} else {
								_ = try? await _notificationManager.requestAuthorization()
								_notificationManager.scheduleCertificateReminders()
								await _notificationManager.refreshAuthorizationStatus()
							}
						}
					}
				}
			}
		}
		.navigationTitle("Notifications")
		.task {
			await _notificationManager.refreshAuthorizationStatus()
			_notificationManager.scheduleCertificateReminders()
			#if !targetEnvironment(macCatalyst)
			if !_liveActivitiesEnabled {
				if #available(iOS 16.1, *) {
					await PortalLiveActivityManager.shared.stopAll()
				}
			}
			#endif
		}
	}
}
