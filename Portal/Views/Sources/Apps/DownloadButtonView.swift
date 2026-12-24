import SwiftUI
import Combine
import AltSourceKit
import NimbleViews

struct DownloadButtonView: View {
	let sourceURL: URL?
	let source: ASRepository?
	let app: ASRepository.App
	@ObservedObject private var downloadManager = DownloadManager.shared

	@State private var downloadProgress: Double = 0
	@State private var cancellable: AnyCancellable?
	@State private var showDownloaded = false
	@State private var downloadedHideTask: Task<Void, Never>?

	/// How long the Downloaded state stays on screen before Get returns.
	private let downloadedDisplaySeconds: TimeInterval = 3

	var body: some View {
		ZStack {
			if let currentDownload = downloadManager.getDownload(by: app.currentUniqueId) {
				ZStack {
					Circle()
						.trim(from: 0, to: downloadProgress)
						.stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
						.rotationEffect(.degrees(-90))
						.frame(width: 31, height: 31)
						.animation(.smooth, value: downloadProgress)

					Image(systemName: downloadProgress >= 0.75 ? "archivebox" : "square.fill")
						.foregroundStyle(.tint)
						.font(.footnote).bold()
				}
				.onTapGesture {
					if downloadProgress <= 0.75 {
						downloadManager.cancelDownload(currentDownload)
					}
				}
				.compatTransition()
			} else if showDownloaded {
				Button {
					PortalTabRouter.shared.selectedTab = .library
				} label: {
					Label(.localized("Downloaded"), systemImage: "checkmark")
						.font(.headline.bold())
						.foregroundStyle(.green)
						.padding(.horizontal, 18)
						.padding(.vertical, 6)
						.background(Color(uiColor: .quaternarySystemFill))
						.clipShape(Capsule())
				}
				.buttonStyle(.borderless)
				.fixedSize()
				.compatTransition()
			} else {
				Button {
					if let url = app.currentDownloadUrl {
						_ = downloadManager.startDownload(
							from: url,
							id: app.currentUniqueId,
							sourceProvenance: _sourceProvenance()
						)
					}
				} label: {
					Text(.localized("Get"))
						.lineLimit(0)
						.font(.headline.bold())
						.foregroundStyle(Color.accentColor)
						.padding(.horizontal, 24)
						.padding(.vertical, 6)
						.background(Color(uiColor: .quaternarySystemFill))
						.clipShape(Capsule())
				}
				.buttonStyle(.borderless)
				.guidanceTip(.download)
				.compatTransition()
			}
		}
		.onAppear {
			setupObserver()
			syncDownloadedState()
		}
		.onDisappear {
			cancellable?.cancel()
			downloadedHideTask?.cancel()
		}
		.onChange(of: downloadManager.downloads.description) { _ in
			setupObserver()
			syncDownloadedState()
		}
		.animation(.easeInOut(duration: 0.3), value: downloadManager.getDownload(by: app.currentUniqueId) != nil)
		.animation(.easeInOut(duration: 0.3), value: showDownloaded)
	}

	/// Shows Downloaded for a short time after a download finishes, then brings back Get.
	private func syncDownloadedState() {
		downloadedHideTask?.cancel()
		let completedAt = downloadManager.downloadCompletedDate(sourceVersionID: _completedID)
		let remaining = completedAt.map { downloadedDisplaySeconds - Date().timeIntervalSince($0) } ?? -1
		if remaining > 0 {
			showDownloaded = true
			downloadedHideTask = Task {
				try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
				guard !Task.isCancelled else { return }
				await MainActor.run { showDownloaded = false }
			}
		} else {
			showDownloaded = false
		}
	}

	private var _completedID: String {
		_sourceProvenance()?.sourceVersionID ?? app.currentUniqueId
	}

	private func setupObserver() {
		cancellable?.cancel()
		guard let download = downloadManager.getDownload(by: app.currentUniqueId) else {
			downloadProgress = 0
			return
		}
		downloadProgress = download.overallProgress

		let publisher = Publishers.CombineLatest(
			download.$progress,
			download.$unpackageProgress
		)

		cancellable = publisher.sink { _, _ in
			downloadProgress = download.overallProgress
		}
	}
	
	private func _sourceProvenance() -> SourceAppProvenance? {
		guard let source else { return nil }
		return SourceAppProvenance(sourceURL: sourceURL, repository: source, app: app)
	}
}
