import SwiftUI
import UIKit
import UserNotifications
#if !targetEnvironment(macCatalyst)
import ActivityKit
#endif

struct NotificationsView: View {
	@AppStorage("Portal.notifications.liveActivities") private var _liveActivitiesEnabled = true
	@AppStorage("Portal.notifications.downloadStart") private var _downloadStartedEnabled = true
	@AppStorage("Portal.notifications.downloads") private var _downloadNotificationsEnabled = true
	@AppStorage("Portal.notifications.downloadFailed") private var _downloadFailedEnabled = true
	@AppStorage("Portal.notifications.signingComplete") private var _signingCompleteEnabled = true
	@AppStorage("Portal.notifications.signingFailed") private var _signingFailedEnabled = true
	@AppStorage("Portal.notifications.certificates") private var _certificateRemindersEnabled = true
	@StateObject private var _notificationManager = PortalNotificationManager.shared
	
	private var _hasNotificationAccess: Bool {
		switch _notificationManager.authorizationStatus {
		case .authorized, .provisional, .ephemeral: true
		default: false
		}
	}
	
	var body: some View {
		Form {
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
			} header: { Text("Live Activities") } footer: {
				Text("One Live Activity follows an app from download to signing and install. It shows progress and the current step.")
			}
			
			Section {
				Toggle("Download Started", isOn: $_downloadStartedEnabled)
				Toggle("Download Complete", isOn: $_downloadNotificationsEnabled)
				Toggle("Download Failed", isOn: $_downloadFailedEnabled)
			} header: { Text("Downloads") } footer: {
				Text("Download alerts include actions to copy the link or retry the download.")
			}
			
			Section {
				Toggle("Signing Complete", isOn: $_signingCompleteEnabled)
				Toggle("Signing Failed", isOn: $_signingFailedEnabled)
			} header: { Text("Signing") } footer: {
				Text("Signing alerts include actions to copy the bundle ID or the error message.")
			}
			
			Section {
				Toggle("Certificate Expiry", isOn: $_certificateRemindersEnabled)
					.onChange(of: _certificateRemindersEnabled) { _ in _notificationManager.scheduleCertificateReminders() }
			} header: { Text("Certificates") } footer: {
				Text("Certificate alerts include an action to remind you again tomorrow.")
			}
			
			Section {
				HStack {
					Label("System Permission", systemImage: "bell.badge")
					Spacer()
					Text(_authorizationLabel).foregroundStyle(.secondary)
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
	
	private var _authorizationLabel: String {
		switch _notificationManager.authorizationStatus {
		case .authorized, .provisional, .ephemeral: "Allowed"
		case .denied: "Denied"
		case .notDetermined: "Not Requested"
		@unknown default: "Unknown"
		}
	}
}
