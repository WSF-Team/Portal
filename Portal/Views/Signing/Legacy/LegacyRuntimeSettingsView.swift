import SwiftUI
import LegacyKit

/// Persists user-facing runtime settings across launches.
enum LegacyRuntimeSettingsStore {
	private static let memoryKey = "legacykit.runtime.memoryLimitMB"
	private static let persistKey = "legacykit.runtime.persistGuestData"
	private static let logLevelKey = "legacykit.runtime.logLevel"
	private static let autoLaunchKey = "legacykit.runtime.autoLaunch"

	static var memoryLimitMB: Int {
		get { UserDefaults.standard.integer(forKey: memoryKey) }
		set { UserDefaults.standard.set(newValue, forKey: memoryKey) }
	}

	static var persistGuestData: Bool {
		get { UserDefaults.standard.object(forKey: persistKey) as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: persistKey) }
	}

	static var logLevel: String {
		get { UserDefaults.standard.string(forKey: logLevelKey) ?? "info" }
		set { UserDefaults.standard.set(newValue, forKey: logLevelKey) }
	}

	static var autoLaunchGuest: Bool {
		get { UserDefaults.standard.object(forKey: autoLaunchKey) as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: autoLaunchKey) }
	}

	static var configuration: LegacyConfiguration {
		var config = LegacyConfiguration.default
		config.guestMemoryLimitMB = memoryLimitMB
		config.persistGuestData = persistGuestData
		config.logLevel = logLevel
		config.autoLaunchGuest = autoLaunchGuest
		return config
	}
}

/// User-facing runtime settings for the legacy execution engine.
struct LegacyRuntimeSettingsView: View {
	@State private var memoryLimitMB = LegacyRuntimeSettingsStore.memoryLimitMB
	@State private var persistGuestData = LegacyRuntimeSettingsStore.persistGuestData
	@State private var logLevel = LegacyRuntimeSettingsStore.logLevel
	@State private var autoLaunch = LegacyRuntimeSettingsStore.autoLaunchGuest

	var body: some View {
		Form {
			Section("Execution") {
				Toggle("Auto-launch guest", isOn: $autoLaunch)
				Toggle("Persist guest data", isOn: $persistGuestData)
				Stepper(
					"Guest memory limit: \(memoryLimitMB == 0 ? "default" : "\(memoryLimitMB) MB")",
					value: $memoryLimitMB, in: 0...4096, step: 256
				)
			}
			Section("Logging") {
				Picker("Log level", selection: $logLevel) {
					Text("Debug").tag("debug")
					Text("Info").tag("info")
					Text("Warning").tag("warning")
					Text("Error").tag("error")
				}
			}
			Section {
				Text("These settings apply to compatibility-host packages built by LegacyKit and are stored on this device only.")
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
		}
		.navigationTitle("Runtime Settings")
		.onChange(of: memoryLimitMB) { LegacyRuntimeSettingsStore.memoryLimitMB = $0 }
		.onChange(of: persistGuestData) { LegacyRuntimeSettingsStore.persistGuestData = $0 }
		.onChange(of: logLevel) { LegacyRuntimeSettingsStore.logLevel = $0 }
		.onChange(of: autoLaunch) { LegacyRuntimeSettingsStore.autoLaunchGuest = $0 }
	}
}
