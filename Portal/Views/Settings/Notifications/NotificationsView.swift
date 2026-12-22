import SwiftUI
import UIKit
import UserNotifications
#if !targetEnvironment(macCatalyst)
import ActivityKit
#endif

struct NotificationsView: View {
	@AppStorage("Portal.notifications.liveActivities") private var _liveActivitiesEnabled = true
	@AppStorage("Portal.notifications.downloads") private var _downloadNotificationsEnabled = true
	@AppStorage("Portal.notifications.certificates") private var _certificateRemindersEnabled = true
	@StateObject private var _notificationManager = PortalNotificationManager.shared
	
	var body: some View {
		Form {
			Section {
				Toggle("Live Activities", isOn: $_liveActivitiesEnabled)
					.onChange(of: _liveActivitiesEnabled) { enabled in
						if !enabled {
							#if !targetEnvironment(macCatalyst)
							Task { await PortalLiveActivityManager.shared.stopAll() }
						#endif
						}
					}
				Text("Show download progress on the Lock Screen and in Dynamic Island when supported.")
					.font(.footnote).foregroundStyle(.secondary)
			} header: { Text("Live Activities") }
			
			Section {
				Toggle("Download Complete", isOn: $_downloadNotificationsEnabled)
				Toggle("Certificate Expiry", isOn: $_certificateRemindersEnabled)
					.onChange(of: _certificateRemindersEnabled) { _ in _notificationManager.scheduleCertificateReminders() }
			} header: { Text("Notifications") } footer: {
				Text("Portal can notify you when a download is ready and seven days before a signing certificate expires.")
			}
			
			Section {
				HStack {
					Label("System Permission", systemImage: "bell.badge")
					Spacer()
					Text(_authorizationLabel).foregroundStyle(.secondary)
				}
				if _notificationManager.authorizationStatus == .notDetermined {
					Button("Allow Notifications") {
						Task {
							_ = try? await _notificationManager.requestAuthorization()
							_notificationManager.scheduleCertificateReminders()
						}
					}
				} else if _notificationManager.authorizationStatus == .denied {
					Button("Open iOS Settings") {
						if let url = URL(string: UIApplication.openSettingsURLString) {
							UIApplication.shared.open(url)
						}
					}
				}
			} footer: {
				Text("Notification delivery is controlled by iOS. Live Activities can also be disabled in iOS Settings.")
			}
		}
		.navigationTitle("Notifications")
		.task {
			await _notificationManager.refreshAuthorizationStatus()
			_notificationManager.scheduleCertificateReminders()
			#if !targetEnvironment(macCatalyst)
			if !_liveActivitiesEnabled { await PortalLiveActivityManager.shared.stopAll() }
			#endif
		}
	}
	
	private var _authorizationLabel: String {
		switch _notificationManager.authorizationStatus {
		case .authorized, .provisional, .ephemeral: "Allowed"
		case .denied: "Denied"
		case .notDetermined: "Not requested"
		@unknown default: "Unknown"
		}
	}
}
