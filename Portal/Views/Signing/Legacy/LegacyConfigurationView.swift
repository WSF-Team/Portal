import SwiftUI
import LegacyKit

/// Edits the `LegacyConfiguration` embedded into a compatibility package.
struct LegacyConfigurationView: View {
	@Binding var configuration: LegacyConfiguration

	var body: some View {
		Form {
			Section("Guest") {
				LabeledContent("Bundle Identifier", value: configuration.guestBundleIdentifier ?? "—")
				LabeledContent("Display Name", value: configuration.guestDisplayName ?? "—")
				LabeledContent("Version", value: configuration.guestVersion ?? "—")
				if let arch = configuration.guestArchitecture {
					LabeledContent("Architecture", value: arch)
				}
			}
			Section("Runtime") {
				Toggle("Auto-launch guest", isOn: $configuration.autoLaunchGuest)
				Toggle("Persist guest data", isOn: $configuration.persistGuestData)
				Stepper(
					"Memory limit: \(configuration.guestMemoryLimitMB == 0 ? "default" : "\(configuration.guestMemoryLimitMB) MB")",
					value: $configuration.guestMemoryLimitMB,
					in: 0...4096,
					step: 256
				)
			}
			Section("Logging") {
				Picker("Log level", selection: $configuration.logLevel) {
					Text("Debug").tag("debug")
					Text("Info").tag("info")
					Text("Warning").tag("warning")
					Text("Error").tag("error")
				}
			}
		}
		.navigationTitle("Legacy Configuration")
	}
}
