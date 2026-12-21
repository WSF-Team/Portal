import SwiftUI
import LegacyKit

/// Shows a point-in-time diagnostics snapshot for the legacy runtime.
struct LegacyDiagnosticsView: View {
	@State private var diagnostics: LegacyRuntimeDiagnostics?
	@State private var runtime = LegacyRuntime()

	var body: some View {
		List {
			Section("Runtime") {
				LabeledContent("Core Available", value: diagnostics?.runtimeCoreAvailable == true ? "Yes" : "No")
				if let state = diagnostics?.state {
					LabeledContent("State", value: state.rawValue)
				}
			}
			if let bundle = diagnostics?.bundlePath {
				Section("Guest") {
					LabeledContent("Bundle", value: (bundle as NSString).lastPathComponent)
					if let arch = diagnostics?.configuration.guestArchitecture {
						LabeledContent("Architecture", value: arch)
					}
					if let name = diagnostics?.configuration.guestDisplayName {
						LabeledContent("Name", value: name)
					}
					if let root = diagnostics?.guestDataRoot {
						LabeledContent("Data Root", value: (root as NSString).lastPathComponent)
					}
				}
			}
			Section {
				Text("The LegacyCore runtime is built on demand by LegacyKit/Scripts/build-xcframework.sh. Until it is built, analysis and packaging work but guest execution reports 'runtime unavailable'.")
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
		}
		.navigationTitle("Diagnostics")
		.task { diagnostics = runtime.diagnostics() }
	}
}
