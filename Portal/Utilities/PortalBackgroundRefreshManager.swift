#if !targetEnvironment(macCatalyst)

import BackgroundTasks
import Foundation

final class PortalBackgroundRefreshManager {
	static let shared = PortalBackgroundRefreshManager()
	static let taskIdentifier = "\(Bundle.main.bundleIdentifier ?? "com.wsfteam.portal").background-refresh"
	
	private init() {}
	
	func register() {
		BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { task in
			guard let task = task as? BGAppRefreshTask else {
				task.setTaskCompleted(success: false)
				return
			}
			self._performRefresh(task)
		}
	}
	
	func scheduleNextRefresh() {
		let settings = RefreshDownloadsSettings.shared
		guard
			settings.backgroundRefreshEnabled,
			settings.automaticSourceRefreshEnabled || settings.automaticUpdateChecksEnabled
		else {
			BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
			return
		}
		
		let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
		request.earliestBeginDate = Date().addingTimeInterval(max(15 * 60, settings.sourceCacheLifetime))
		try? BGTaskScheduler.shared.submit(request)
	}
	
	private func _performRefresh(_ task: BGAppRefreshTask) {
		scheduleNextRefresh()
		let refreshTask = Task {
			let settings = RefreshDownloadsSettings.shared
			if settings.automaticSourceRefreshEnabled {
				await SourcesViewModel.shared.refreshStoredSources()
			}
			if settings.automaticUpdateChecksEnabled {
				let (sources, apps) = await MainActor.run {
					(Storage.shared.getSources(), Storage.shared.getAllApps())
				}
				await UpdateManager.shared.checkForUpdates(sources: sources, localApps: apps)
				await PortalUpdateChecker.shared.checkForUpdate()
			}
		}
		
		task.expirationHandler = { refreshTask.cancel() }
		Task {
			await refreshTask.value
			task.setTaskCompleted(success: !refreshTask.isCancelled)
			scheduleNextRefresh()
		}
	}
}

#endif
