import SwiftUI
import LegacyKit

/// Shared state for legacy-app analysis inside the signer UI.
@MainActor
final class LegacyAnalysisModel: ObservableObject {
	@Published private(set) var isAnalyzing = false
	@Published private(set) var result: LegacyAnalysisResult?
	@Published private(set) var error: String?

	private var analyzedPath: String?

	/// Analyzes the app bundle, caching by path so re-renders are cheap.
	func analyze(app: AppInfoPresentable) async {
		guard let appURL = Storage.shared.getAppDirectory(for: app) else {
			error = "App bundle not found"
			return
		}
		if analyzedPath == appURL.path, result != nil { return }

		isAnalyzing = true
		error = nil
		defer { isAnalyzing = false }
		do {
			let analysis = try await LegacyKit.analyze(appBundleAt: appURL)
			result = analysis
			analyzedPath = appURL.path
		} catch {
			self.error = error.localizedDescription
		}
	}

	func reset() {
		result = nil
		error = nil
		analyzedPath = nil
	}
}

/// Downloads the LegacyKit runtime assets when Legacy App Support is enabled.
@MainActor
final class LegacyRuntimeAssetsModel: ObservableObject {
	@Published private(set) var isInstalling = false
	@Published private(set) var isInstalled = LegacyRuntimeInstaller.isInstalled
	@Published private(set) var progress: Double = 0
	@Published var error: String?

	private var installTask: Task<Void, Never>?

	/// Starts the runtime assets download if they are not installed yet.
	func installIfNeeded() {
		guard !isInstalled, !isInstalling else { return }
		error = nil
		progress = 0
		isInstalling = true
		installTask = Task { [weak self] in
			do {
				try await LegacyRuntimeInstaller.installIfNeeded { value in
					Task { @MainActor in self?.progress = value }
				}
				await MainActor.run {
					self?.isInstalled = LegacyRuntimeInstaller.isInstalled
					self?.progress = 1
					self?.isInstalling = false
				}
			} catch {
				await MainActor.run {
					self?.error = error.localizedDescription
					self?.isInstalling = false
				}
			}
		}
	}
}
