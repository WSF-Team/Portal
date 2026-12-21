import SwiftUI
import LegacyKit
import SWCompression

/// Runs `LegacyKit.prepare` for the current app and reports progress/results.
struct LegacyPreparationView: View {
	let app: AppInfoPresentable
	let analysis: LegacyAnalysisResult?

	@Environment(\.dismiss) private var dismiss
	@State private var configuration = LegacyConfiguration.default
	@State private var buildStandalone = false
	@State private var isPreparing = false
	@State private var progress: Double = 0
	@State private var result: LegacyPreparationResult?
	@State private var error: String?

	var body: some View {
		Form {
			Section("Preparation") {
				Toggle("Build standalone compatibility IPA", isOn: $buildStandalone)
				if buildStandalone {
					Text("Produces a separate ARM64 host app embedding the guest. Requires the LegacyCore runtime build (Scripts/build-xcframework.sh).")
						.font(.footnote)
						.foregroundStyle(.secondary)
				}
				NavigationLink("Configuration") {
					LegacyConfigurationView(configuration: $configuration)
				}
			}

			if isPreparing {
				Section("Progress") {
					ProgressView(value: progress)
					Text("\(Int(progress * 100))%")
						.font(.caption)
						.foregroundStyle(.secondary)
				}
			}

			if let error {
				Section {
					Label(error, systemImage: "exclamationmark.triangle")
						.foregroundStyle(.red)
				}
			}

			if let result {
				Section("Result") {
					if let ipa = result.preparedIPA {
						LabeledContent("IPA", value: ipa.lastPathComponent)
					}
					LabeledContent("Guest", value: result.guestAppBundle.lastPathComponent)
					Text(result.compatibility.status.displayName)
						.foregroundStyle(.secondary)
				}
			}
		}
		.navigationTitle("Prepare Legacy App")
		.toolbar {
			ToolbarItem(placement: .cancellationAction) {
				Button("Close") { dismiss() }
			}
			ToolbarItem(placement: .confirmationAction) {
				Button("Prepare") { Task { await prepare() } }
					.disabled(isPreparing)
			}
		}
	}

	private func prepare() async {
		isPreparing = true
		error = nil
		progress = 0
		defer { isPreparing = false }

		guard let appURL = Storage.shared.getAppDirectory(for: app) else {
			error = "App bundle not found"
			return
		}

		do {
			// prepare(ipaAt:) expects an IPA; for an extracted .app we run the
			// equivalent steps directly against the bundle.
			let builder = LKIPABuilder()
			if buildStandalone {
				// Standalone host packaging requires the downloaded runtime assets.
				guard let hostResource = LegacyRuntimeResources.hostBinaryResource,
				      FileManager.default.fileExists(atPath: hostResource.path) else {
					throw LegacyError.runtimeUnavailable
				}
				let hostData = try GzipArchive.unarchive(archive: Data(contentsOf: hostResource))
				let hostURL = FileManager.default.temporaryDirectory
					.appendingPathComponent("CompatibilityHost")
				try hostData.write(to: hostURL)
				let out = FileManager.default.temporaryDirectory
					.appendingPathComponent("\(app.name ?? "Legacy")-compat.ipa")
				let built = try builder.build(
					appBundleURL: appURL,
					host: .init(url: hostURL, displayName: app.name ?? "Legacy App"),
					outputURL: out,
					stagingDirectory: FileManager.default.temporaryDirectory
						.appendingPathComponent("LKHost_\(UUID().uuidString)", isDirectory: true),
					configuration: configuration,
					runtimeResourcesDirectory: LegacyRuntimeResources.resourcesDirectory
				) { p in
					Task { @MainActor in self.progress = p }
				}
				result = LegacyPreparationResult(
					preparedIPA: built.ipaURL,
					hostAppBundle: built.appBundleURL,
					guestAppBundle: appURL,
					configuration: built.configuration,
					compatibility: analysis?.compatibility ?? .init(
						status: .unknown, executables: [], hasNativeSlice: false,
						hasEmulatableSlice: false, requiredFrameworks: [],
						unsupportedDependencies: [], findings: [],
						expectedPerformance: ""
					)
				)
			} else {
				// In-signer mode: embed guest resources into the app bundle so a
				// compatibility host (or future runtime) can locate them.
				_ = try builder.embedGuestInPlace(
					appBundleURL: appURL,
					configuration: configuration
				)
				result = LegacyPreparationResult(
					preparedIPA: nil,
					hostAppBundle: nil,
					guestAppBundle: appURL,
					configuration: configuration,
					compatibility: analysis?.compatibility ?? .init(
						status: .unknown, executables: [], hasNativeSlice: false,
						hasEmulatableSlice: false, requiredFrameworks: [],
						unsupportedDependencies: [], findings: [],
						expectedPerformance: ""
					)
				)
			}
			progress = 1
		} catch {
			self.error = error.localizedDescription
		}
	}
}
