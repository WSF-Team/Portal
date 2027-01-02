import SwiftUI
import AVKit

public enum GTKConstants {
    public static let resourceDirectory = GTKTutorialResourceResolver.resourceDirectory
}

/// Observable playback controller used by the SwiftUI player views.
@MainActor
public final class GTKTutorialPlayer: ObservableObject {
    @Published public private(set) var state: GTKTutorialPlaybackState = .idle
    @Published public private(set) var progress: Double = 0
    @Published public private(set) var duration: TimeInterval = 0
    public let tutorial: GTKTutorial
    public let videoURL: URL?
    private var player: AVPlayer?
    // AVPlayer and NotificationCenter observers are not Sendable. They are
    // only created and removed on the main actor (and in deinit), so access
    // is marked unsafe explicitly.
    nonisolated(unsafe) private var timeObserver: Any?
    nonisolated(unsafe) private var endObserver: NSObjectProtocol?
    nonisolated(unsafe) private var statusObservation: NSKeyValueObservation?

    public init(tutorial: GTKTutorial, manager: GTKManager = .shared) {
        self.tutorial = tutorial
        self.videoURL = manager.videoURL(for: tutorial)
        if videoURL == nil {
            self.state = .unavailable("The video for “\(tutorial.title)” is not available. Connect to the internet or follow the written steps below.")
        }
    }

    public var avPlayer: AVPlayer? {
        if player == nil, let videoURL {
            player = AVPlayer(url: videoURL)
        }
        return player
    }

    public func load() {
        guard videoURL != nil else { return }
        state = .ready
        duration = avPlayer?.currentItem?.duration.seconds ?? 0
        if let item = avPlayer?.currentItem {
            timeObserver = avPlayer?.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
                guard let self else { return }
                let total = item.duration.seconds
                if total.isFinite, total > 0 {
                    self.progress = min(max(time.seconds / total, 0), 1)
                    self.duration = total
                }
            }
            endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                self?.state = .finished
                self?.progress = 1
            }
            statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                let details = item.error?.localizedDescription
                Task { @MainActor [weak self] in
                    self?.markFailed(details: details)
                }
            }
        }
    }

    private func markFailed(details: String?) {
        let reason = details ?? "The video could not be loaded."
        state = .failed("The video for “\(tutorial.title)” could not be loaded. Check your internet connection, or follow the written steps below. (\(reason))")
        avPlayer?.pause()
    }

    public func play() {
        if state == .finished { seek(to: 0); progress = 0 }
        guard let avPlayer else { return }
        avPlayer.play()
        state = .playing
    }

    public func pause() {
        avPlayer?.pause()
        state = .paused
    }

    public func replay() {
        seek(to: 0)
        progress = 0
        play()
    }

    public func seek(to fraction: Double) {
        guard let avPlayer, duration > 0 else { return }
        let clamped = min(max(fraction, 0), 1)
        avPlayer.seek(to: CMTime(seconds: clamped * duration, preferredTimescale: 600))
    }

    public func togglePlayPause() {
        if state == .playing { pause() } else { play() }
    }

    deinit {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObservation?.invalidate()
    }
}

/// Inline player with a poster and accessible controls. If the video asset is
/// missing, it shows the tutorial's written instructions.
public struct GTKInlineVideoPlayer: View {
    @StateObject private var controller: GTKTutorialPlayer
    private let manager: GTKManager

    public init(tutorial: GTKTutorial, manager: GTKManager = .shared) {
        self.manager = manager
        _controller = StateObject(wrappedValue: GTKTutorialPlayer(tutorial: tutorial, manager: manager))
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch controller.state {
            case .unavailable(let message), .failed(let message):
                GTKFallbackInstructionsView(tutorial: controller.tutorial, message: message, manager: manager)
            default:
                ZStack {
                    if let player = controller.avPlayer {
                        VideoPlayer(player: player)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .allowsHitTesting(!showPoster)
                            .accessibilityLabel(Text(manager.accessibility.playbackLabel(for: controller.tutorial)))
                    }
                    if showPoster, let poster = manager.posterURL(for: controller.tutorial) {
                        AsyncImage(url: poster) { phase in
                            switch phase {
                            case .success(let image):
                                image.resizable().scaledToFill()
                            case .failure:
                                ZStack {
                                    Color.secondary.opacity(0.12)
                                    Image(systemName: "photo")
                                        .font(.title2)
                                        .foregroundStyle(.secondary)
                                }
                            default:
                                ZStack {
                                    Color.secondary.opacity(0.12)
                                    ProgressView()
                                }
                            }
                        }
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                playbackControls
            }
            Text(controller.tutorial.demonstrationStatus.displayName)
                .font(.caption)
                .foregroundStyle(controller.tutorial.demonstrationStatus == .recordedFromSimulator ? Color.secondary : Color.orange)
                .accessibilityLabel(Text("Tutorial type: \(controller.tutorial.demonstrationStatus.displayName)"))
        }
        .onAppear { controller.load() }
    }

    /// The poster stays over the player until the user starts playback.
    private var showPoster: Bool {
        switch controller.state {
        case .idle, .ready, .finished: return true
        default: return false
        }
    }

    @ViewBuilder
    private var playbackControls: some View {
        HStack(spacing: 14) {
            Button {
                controller.togglePlayPause()
            } label: {
                Label(controller.state == .playing ? "Pause" : "Play", systemImage: controller.state == .playing ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint("Plays or pauses the tutorial video.")

            Button {
                controller.replay()
            } label: {
                Label("Replay", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(.bordered)
            .accessibilityHint("Starts the tutorial video again.")

            Spacer()
            if controller.duration > 0 {
                Text(Self.format(controller.duration))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Duration \(Self.format(controller.duration))"))
            }
        }
        if controller.duration > 0 {
            Slider(value: Binding(
                get: { controller.progress },
                set: { controller.seek(to: $0) }
            ), in: 0...1)
            .accessibilityLabel(Text("Tutorial position"))
            .accessibilityValue(Text("\(Int(controller.progress * 100)) percent"))
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "—" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

public struct GTKFallbackInstructionsView: View {
    public let tutorial: GTKTutorial
    public let message: String
    private let manager: GTKManager

    public init(tutorial: GTKTutorial, message: String, manager: GTKManager = .shared) {
        self.tutorial = tutorial
        self.message = message
        self.manager = manager
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Written Steps", systemImage: "text.book.closed")
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ForEach(Array(manager.accessibility.fallbackInstructions(for: tutorial).enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").fontWeight(.semibold)
                    Text(step)
                }
                .font(.subheadline)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

public struct GTKFullscreenVideoPlayer: View {
    public let tutorial: GTKTutorial
    private let manager: GTKManager
    @Environment(\.dismiss) private var dismiss

    public init(tutorial: GTKTutorial, manager: GTKManager = .shared) {
        self.tutorial = tutorial
        self.manager = manager
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(tutorial.description).font(.body)
                    GTKInlineVideoPlayer(tutorial: tutorial, manager: manager)
                    Text("Transcript").font(.headline)
                    Text(manager.accessibility.transcript(for: tutorial))
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle(tutorial.title)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// Full tutorial page with preview, description, transcript, replay and a
/// continue button. Used by guided connection flows and the tutorial library.
public struct GTKTutorialView: View {
    public let tutorial: GTKTutorial
    public let onContinue: (() -> Void)?
    private let manager: GTKManager
    @State private var showFullscreen = false

    public init(tutorial: GTKTutorial, manager: GTKManager = .shared, onContinue: (() -> Void)? = nil) {
        self.tutorial = tutorial
        self.manager = manager
        self.onContinue = onContinue
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(tutorial.description).font(.body)
                Label(tutorial.connectionMethod, systemImage: "link")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                GTKInlineVideoPlayer(tutorial: tutorial, manager: manager)
                Button {
                    showFullscreen = true
                } label: {
                    Label("Open Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Opens the tutorial in a full-screen player with the transcript.")

                Text("Quick Guide").font(.headline)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(manager.accessibility.fallbackInstructions(for: tutorial).enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(index + 1).").fontWeight(.semibold)
                            Text(step)
                        }
                        .font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                Text("Transcript").font(.headline)
                Text(manager.accessibility.transcript(for: tutorial))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let onContinue {
                    Button(action: {
                        manager.markCompleted(tutorial.id)
                        onContinue()
                    }) {
                        Label("Continue Setup", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding()
        }
        .navigationTitle(tutorial.title)
        .sheet(isPresented: $showFullscreen) {
            GTKFullscreenVideoPlayer(tutorial: tutorial, manager: manager)
        }
        .onAppear { manager.markCompleted(tutorial.id) }
    }
}

public struct GTKTutorialLibraryView: View {
    private let manager: GTKManager

    public init(manager: GTKManager = .shared) {
        self.manager = manager
    }

    public var body: some View {
        List {
            ForEach(manager.tutorials()) { tutorial in
                NavigationLink {
                    GTKTutorialView(tutorial: tutorial, manager: manager)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tutorial.title).font(.headline)
                        Text(tutorial.description).font(.footnote).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Text(tutorial.platform.displayName)
                            if manager.isCompleted(tutorial.id) {
                                Label("Completed", systemImage: "checkmark.seal.fill")
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Tutorials")
    }
}

/// Prominent button that opens the tutorial for a setup flow.
public struct GTKWatchTutorialButton: View {
    public let tutorial: GTKTutorial
    private let manager: GTKManager
    @State private var show = false

    public init(tutorial: GTKTutorial, manager: GTKManager = .shared) {
        self.tutorial = tutorial
        self.manager = manager
    }

    public var body: some View {
        Button {
            show = true
        } label: {
            Label("Watch Tutorial", systemImage: "play.rectangle.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityHint("Opens the tutorial for this setup flow.")
        .sheet(isPresented: $show) {
            GTKFullscreenVideoPlayer(tutorial: tutorial, manager: manager)
        }
    }
}
