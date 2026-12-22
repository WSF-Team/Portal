import SwiftUI
import UIKit

struct RefreshDownloadsView: View {
	@StateObject private var _settings = RefreshDownloadsSettings.shared
	@State private var _backgroundRefreshStatus = UIApplication.shared.backgroundRefreshStatus
	
	var body: some View {
		Form {
			Section {
				Toggle("Automatically Refresh Sources", isOn: $_settings.automaticSourceRefreshEnabled)
				if _settings.automaticSourceRefreshEnabled {
					Stepper(value: $_settings.refreshHours, in: 0...23) {
						HStack {
							Text("Hours")
							Spacer()
							Text(String(format: "%02d", _settings.refreshHours))
								.monospacedDigit()
								.foregroundStyle(.secondary)
						}
					}
					Stepper(value: $_settings.refreshMinutes, in: 0...59) {
						HStack {
							Text("Minutes")
							Spacer()
							Text(String(format: "%02d", _settings.refreshMinutes))
								.monospacedDigit()
								.foregroundStyle(.secondary)
						}
					}
					Stepper(value: $_settings.refreshSeconds, in: 0...59) {
						HStack {
							Text("Seconds")
							Spacer()
							Text(String(format: "%02d", _settings.refreshSeconds))
								.monospacedDigit()
								.foregroundStyle(.secondary)
						}
					}
				}
			} header: {
				Text("Sources")
			} footer: {
				Text("Source data is cached on this device and reused at launch. Pull down on Sources to refresh immediately. Automatic background refresh timing is controlled by iOS and may be delayed.")
			}
			
			Section {
				Toggle("Automatically Check for Updates", isOn: $_settings.automaticUpdateChecksEnabled)
			} header: {
				Text("Updates")
			} footer: {
				Text("Checks installed apps and Portal for newer versions when the app opens or returns to the foreground.")
			}
			
			Section {
				Toggle("Allow Cellular Downloads", isOn: $_settings.allowsCellularDownloads)
			} header: {
				Text("Downloads")
			} footer: {
				Text("When off, new downloads wait for Wi-Fi. Downloads already in progress may finish using their original network settings.")
			}
			
			#if !targetEnvironment(macCatalyst)
			Section {
				Toggle("Background Refresh", isOn: $_settings.backgroundRefreshEnabled)
				LabeledContent("iOS Status", value: _backgroundStatusLabel)
				if _backgroundRefreshStatus != .available {
					Button("Open Portal Settings") {
						guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
						UIApplication.shared.open(url)
					}
				}
			} header: {
				Text("iOS Background Refresh")
			} footer: {
				Text("Portal schedules source and update checks with Background App Refresh. Enable Background App Refresh for Portal in iOS Settings; iOS decides when the task runs.")
			}
			#endif
		}
		.navigationTitle("Refresh & Downloads")
		.onAppear { _updateBackgroundStatus() }
		.onChange(of: _settings.backgroundRefreshEnabled) { _ in _scheduleBackgroundRefresh() }
		.onChange(of: _settings.automaticSourceRefreshEnabled) { _ in _scheduleBackgroundRefresh() }
		.onChange(of: _settings.automaticUpdateChecksEnabled) { _ in _scheduleBackgroundRefresh() }
		.onChange(of: _settings.refreshHours) { _ in _scheduleBackgroundRefresh() }
		.onChange(of: _settings.refreshMinutes) { _ in _scheduleBackgroundRefresh() }
		.onChange(of: _settings.refreshSeconds) { _ in _scheduleBackgroundRefresh() }
	}
	
	private var _backgroundStatusLabel: String {
		switch _backgroundRefreshStatus {
		case .available: "Available"
		case .denied: "Disabled in iOS Settings"
		case .restricted: "Restricted"
		@unknown default: "Unknown"
		}
	}
	
	private func _updateBackgroundStatus() {
		_backgroundRefreshStatus = UIApplication.shared.backgroundRefreshStatus
	}
	
	private func _scheduleBackgroundRefresh() {
		#if !targetEnvironment(macCatalyst)
		PortalBackgroundRefreshManager.shared.scheduleNextRefresh()
		#endif
	}
}
