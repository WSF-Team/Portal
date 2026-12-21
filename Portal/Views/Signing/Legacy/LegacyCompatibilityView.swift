import SwiftUI
import LegacyKit

/// Detailed legacy-compatibility analysis for the app being signed.
struct LegacyCompatibilityView: View {
	let app: AppInfoPresentable

	@StateObject private var model = LegacyAnalysisModel()
	@State private var showPreparation = false

	var body: some View {
		List {
			if model.isAnalyzing {
				Section {
					HStack {
						ProgressView()
						Text("Analyzing architectures…")
							.foregroundStyle(.secondary)
					}
				}
			} else if let error = model.error {
				Section {
					Label(error, systemImage: "exclamationmark.triangle")
						.foregroundStyle(.red)
				}
			} else if let result = model.result {
				_statusSection(result.compatibility)
				_architectureSection(result.compatibility)
				_guestSection(result)
				_dependenciesSection(result.compatibility)
				_limitationsSection(result.compatibility)
				_actionsSection(result.compatibility)
			} else {
				Section {
					Text("Compatibility analysis has not run yet.")
						.foregroundStyle(.secondary)
				}
			}
		}
		.navigationTitle("Legacy Compatibility")
		.task { await model.analyze(app: app) }
		.sheet(isPresented: $showPreparation) {
			NavigationStack {
				LegacyPreparationView(app: app, analysis: model.result)
			}
		}
	}

	@ViewBuilder
	private func _statusSection(_ report: LegacyCompatibilityReport) -> some View {
		Section("Verdict") {
			LabeledContent("Status") {
				Text(report.status.displayName)
					.fontWeight(.semibold)
					.foregroundStyle(statusColor(report.status))
			}
			LabeledContent("Performance") {
				Text(report.expectedPerformance)
					.multilineTextAlignment(.trailing)
			}
			if report.hasNativeSlice && !report.hasEmulatableSlice {
				Label(
					"This app contains a native ARM64 slice and does not need emulation.",
					systemImage: "checkmark.shield"
				)
				.font(.footnote)
				.foregroundStyle(.green)
			}
		}
	}

	@ViewBuilder
	private func _architectureSection(_ report: LegacyCompatibilityReport) -> some View {
		Section("Architectures") {
			ForEach(report.executables, id: \.path) { exec in
				VStack(alignment: .leading, spacing: 4) {
					Text(exec.path)
						.font(.footnote.monospaced())
						.foregroundStyle(.secondary)
					HStack {
						Text(exec.architectures.map(\.displayName).joined(separator: ", "))
						Spacer()
						if let selected = exec.selectedArchitecture {
							Text("→ \(selected.displayName)")
								.font(.caption)
								.foregroundStyle(.secondary)
						}
					}
					if exec.isEncrypted {
						Label("Encrypted (FairPlay DRM)", systemImage: "lock.fill")
							.font(.caption)
							.foregroundStyle(.red)
					}
					if let minOS = exec.minimumOSVersion {
						Text("Min iOS \(minOS.majorVersion).\(minOS.minorVersion).\(minOS.patchVersion)")
							.font(.caption2)
							.foregroundStyle(.secondary)
					}
				}
			}
		}
	}

	@ViewBuilder
	private func _guestSection(_ result: LegacyAnalysisResult) -> some View {
		Section("Application") {
			if let name = result.guest.displayName {
				LabeledContent("Name", value: name)
			}
			if let version = result.guest.shortVersion {
				LabeledContent("Version", value: version)
			}
			if let id = result.guest.bundleIdentifier {
				LabeledContent("Identifier", value: id)
			}
			if let arch = result.compatibility.executables.first?.selectedArchitecture {
				LabeledContent("Selected Architecture", value: arch.displayName)
			}
		}
	}

	@ViewBuilder
	private func _dependenciesSection(_ report: LegacyCompatibilityReport) -> some View {
		Section("Dependencies") {
			if report.requiredFrameworks.isEmpty {
				Text("No framework dependencies detected")
					.foregroundStyle(.secondary)
			} else {
				ForEach(report.requiredFrameworks, id: \.self) { framework in
					Text((framework as NSString).lastPathComponent)
						.font(.footnote.monospaced())
				}
			}
			if !report.unsupportedDependencies.isEmpty {
				ForEach(report.unsupportedDependencies, id: \.self) { dep in
					Label(dep, systemImage: "xmark.octagon")
						.font(.footnote)
						.foregroundStyle(.red)
				}
			}
		}
	}

	@ViewBuilder
	private func _limitationsSection(_ report: LegacyCompatibilityReport) -> some View {
		Section("Findings") {
			if report.findings.isEmpty {
				Text("No issues detected")
					.foregroundStyle(.secondary)
			} else {
				ForEach(Array(report.findings.enumerated()), id: \.offset) { _, finding in
					Label {
						VStack(alignment: .leading, spacing: 2) {
							Text(finding.message).font(.footnote)
							Text(finding.code)
								.font(.caption2)
								.foregroundStyle(.secondary)
						}
					} icon: {
						Image(systemName: icon(for: finding.severity))
							.foregroundStyle(color(for: finding.severity))
					}
				}
			}
		}
	}

	@ViewBuilder
	private func _actionsSection(_ report: LegacyCompatibilityReport) -> some View {
		Section {
			NavigationLink("Runtime Settings") {
				LegacyRuntimeSettingsView()
			}
			NavigationLink("Diagnostics") {
				LegacyDiagnosticsView()
			}
			Button {
				showPreparation = true
			} label: {
				Label("Prepare for Execution", systemImage: "gearshape.2")
			}
			.disabled(report.status == .unsupported || report.status == .unknown)
		}
	}

	private func statusColor(_ status: LegacyCompatibilityStatus) -> Color {
		switch status {
		case .native, .supported: return .green
		case .partiallySupported, .unknown: return .orange
		case .unsupported: return .red
		}
	}

	private func icon(for severity: LegacyFindingSeverity) -> String {
		switch severity {
		case .info: return "info.circle"
		case .warning: return "exclamationmark.triangle"
		case .error: return "xmark.octagon"
		}
	}

	private func color(for severity: LegacyFindingSeverity) -> Color {
		switch severity {
		case .info: return .blue
		case .warning: return .orange
		case .error: return .red
		}
	}
}
