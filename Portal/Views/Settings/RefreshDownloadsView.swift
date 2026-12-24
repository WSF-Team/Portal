import SwiftUI
import UIKit

struct RefreshDownloadsView: View {
	@StateObject private var _settings = RefreshDownloadsSettings.shared
	@State private var _backgroundRefreshStatus = UIApplication.shared.backgroundRefreshStatus
	
	var body: some View {
		Form {
			Section {
				Toggle("Interval Refresh", isOn: $_settings.automaticSourceRefreshEnabled)
					.guidanceTip(.refresh)
				Toggle("Startup Refresh", isOn: $_settings.startupRefreshEnabled)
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
			}
			
			Section {
				Toggle("Automatically Check for Updates", isOn: $_settings.automaticUpdateChecksEnabled)
			} header: {
				Text("Updates")
			}
			
			Section {
				Toggle("Allow Cellular Downloads", isOn: $_settings.allowsCellularDownloads)
			} header: {
				Text("Downloads")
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
