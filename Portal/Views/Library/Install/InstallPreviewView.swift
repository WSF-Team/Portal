import SwiftUI
import NimbleViews
import OSLog

struct InstallPreviewView: View {
	@Environment(\.dismiss) var dismiss

	@AppStorage("Portal.useShareSheetForArchiving") private var _useShareSheet: Bool = false
	@AppStorage("Portal.serverMethod") private var _serverMethod: Int = 1
	@State private var progressTask: Task<Void, Never>?
	@State private var activityID: String?
	@State private var activityFinished = false

	var app: AppInfoPresentable
	@StateObject var viewModel: InstallerStatusViewModel
	@StateObject var installer: ServerInstaller

	@State var isSharing: Bool

	init(app: AppInfoPresentable, isSharing: Bool = false) {
		self.app = app
		self.isSharing = isSharing
		let viewModel = InstallerStatusViewModel()
		self._viewModel = StateObject(wrappedValue: viewModel)
		self._installer = StateObject(wrappedValue: try! ServerInstaller(app: app, viewModel: viewModel))
	}

	var body: some View {
		let cornerRadius = {
			if #available(iOS 26.0, *) {
				28.0
			} else {
				10.5
			}
		}()

		ZStack {
			InstallProgressView(app: app, viewModel: viewModel)
			_status()
			_button()
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
		.background(Color(UIColor.secondarySystemBackground))
		.cornerRadius(cornerRadius)
		.padding()
		.onReceive(viewModel.$status) { newStatus in
			if case .ready = newStatus {
				let link = _serverMethod == 1
					? installer.iTunesLinkExternal
					: installer.iTunesLink
				if let url = URL(string: link) {
					UIApplication.shared.open(url)
				}
			}

			if case .installing = newStatus {
				if progressTask == nil {
					progressTask = startInstallProgressPolling(
						bundleID: app.identifier!,
						viewModel: viewModel
					)
				}
			}

			switch newStatus {
			case .completed(let result):
				progressTask?.cancel()
				progressTask = nil
				if case .success = result {
					finishInstallActivity(succeeded: true)
				} else {
					finishInstallActivity(succeeded: false)
				}
				#if !targetEnvironment(macCatalyst)
				BackgroundAudioManager.shared.stop()
				#endif
			case .broken:
				progressTask?.cancel()
				progressTask = nil
				finishInstallActivity(succeeded: false)
				#if !targetEnvironment(macCatalyst)
				BackgroundAudioManager.shared.stop()
				#endif
			default:
				updateInstallActivity()
			}
		}
		.onReceive(viewModel.$packageProgress) { _ in updateInstallActivity() }
		.onReceive(viewModel.$installProgress) { _ in updateInstallActivity() }
		.onAppear(perform: _install)

		#if !targetEnvironment(macCatalyst)
		.onAppear {
			BackgroundAudioManager.shared.start()
		}
		#endif

		.onDisappear {
			progressTask?.cancel()
			progressTask = nil
			finishInstallActivity(succeeded: false)

			#if !targetEnvironment(macCatalyst)
			BackgroundAudioManager.shared.stop()
			#endif
		}
	}

	@ViewBuilder
	private func _status() -> some View {
		Label(viewModel.statusLabel, systemImage: viewModel.statusImage)
			.padding()
			.labelStyle(.titleAndIcon)
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
			.animation(.smooth, value: viewModel.statusImage)
	}

	@ViewBuilder
	private func _button() -> some View {
		ZStack {
			if viewModel.isCompleted {
				Button {
					UIApplication.openApp(with: app.identifier ?? "")
				} label: {
					NBButton("Open", systemImage: "", style: .text)
				}
				.padding()
				.compatTransition()
			}
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
		.guidanceTip(.install)
		.animation(.easeInOut(duration: 0.3), value: viewModel.isCompleted)
	}

	private func updateInstallActivity() {
		#if !targetEnvironment(macCatalyst)
		guard let activityID else { return }
		let progress = viewModel.overallProgress
		let status = viewModel.statusLabel
		Task { @MainActor in
			if #available(iOS 16.1, *) {
				await PortalLiveActivityManager.shared.update(
					downloadID: activityID,
					progress: progress,
					status: status,
					symbol: "shippingbox.fill"
				)
			}
		}
		#endif
	}

	private func finishInstallActivity(succeeded: Bool) {
		#if !targetEnvironment(macCatalyst)
		guard let activityID, !activityFinished else { return }
		activityFinished = true
		Task { @MainActor in
			if #available(iOS 16.1, *) {
				await PortalLiveActivityManager.shared.finish(downloadID: activityID, succeeded: succeeded)
			}
		}
		#endif
	}

	private func _install() {
		guard isSharing || app.identifier != Bundle.main.bundleIdentifier! else {
			UIAlertController.showAlertWithOk(
				title: .localized("Install"),
				message: .localized("You cannot update ‘%@‘ with itself, please use an alternative tool to update it.", arguments: Bundle.main.name)
			)
			return
		}

		let title = app.name ?? app.identifier ?? "Portal"
		let appUUID = app.uuid ?? ""
		Task { @MainActor in
			#if !targetEnvironment(macCatalyst)
			var activityID = UUID().uuidString
			if #available(iOS 16.1, *) {
				activityID = await PortalLiveActivityManager.shared.beginInstall(appID: appUUID, title: title)
			}
			self.activityID = activityID
			#else
			let activityID = UUID().uuidString
			self.activityID = activityID
			#endif
		Task.detached {
			do {
				let handler = await ArchiveHandler(app: app, viewModel: viewModel, activityID: activityID)
				try await handler.move()

				let packageUrl = try await handler.archive()

				if await !isSharing {
					await MainActor.run {
						installer.packageUrl = packageUrl
						viewModel.status = .ready
					}

					if case .installing = await viewModel.status {
						let task = await startInstallProgressPolling(
							bundleID: app.identifier!,
							viewModel: viewModel
						)

						await MainActor.run {
							progressTask = task
						}
					}
				} else {
					let package = try await handler.moveToArchive(packageUrl, shouldOpen: !_useShareSheet)
					await MainActor.run { finishInstallActivity(succeeded: true) }

					if await !_useShareSheet {
						await MainActor.run {
							dismiss()
						}
					} else {
						if let package {
							await MainActor.run {
								dismiss()
								UIActivityViewController.show(activityItems: [package])
							}
						}
					}
				}
			} catch {
				await MainActor.run { finishInstallActivity(succeeded: false) }
				await progressTask?.cancel()

				await MainActor.run {
					UIAlertController.showAlertWithOk(
						title: .localized("Install"),
						message: String(describing: error),
						action: {
							dismiss()
						}
					)
				}
			}
			}
		}
	}

	private func startInstallProgressPolling(
		bundleID: String,
		viewModel: InstallerStatusViewModel
	) -> Task<Void, Never> {

		Task.detached(priority: .background) {
			var hasStarted = false

			while !Task.isCancelled {
				let rawProgress = await UIApplication.installProgress(for: bundleID) ?? 0.0

				if rawProgress > 0 {
					hasStarted = true
				}

				let progress = await hasStarted
					? _normalizeInstallProgress(rawProgress)
					: 0.0

				LoggingManager.verbose("Install progress for \(bundleID): \(progress)", category: "Install")

				await MainActor.run {
					viewModel.installProgress = progress
				}

				if hasStarted && rawProgress == 0 {
					await MainActor.run {
						viewModel.installProgress = 1.0
						viewModel.status = .completed(.success(()))
					}
					break
				}

				try? await Task.sleep(nanoseconds: 50_000_000)
			}
		}
	}

	private func _normalizeInstallProgress(_ rawProgress: Double) -> Double {
		min(1.0, max(0.0, (rawProgress - 0.6) / 0.3))
	}
}
