import Foundation

/// Resolves tutorial videos and posters.
///
/// Media files (`.mp4` and poster images) live in the repository `assets/`
/// folder (shown as `Assets` on macOS) and are fetched from there. A host app can still ship a file in
/// `DeviceTutorials/` inside its bundle; a bundled file wins over the remote
/// copy. The manifest (`Tutorials.json`) stays bundled in the app/package.
public struct GTKTutorialResourceResolver: Sendable {
    public static let resourceDirectory = "DeviceTutorials"

    /// Raw GitHub URL of the repository `assets/` folder on the `main` branch.
    /// (The existing folder is lowercase `assets/` in git; macOS shows it as
    /// `Assets` on a case-insensitive disk.)
    public static let defaultRemoteBaseURL = URL(string: "https://raw.githubusercontent.com/WSF-Team/Portal/main/assets/")!

    /// Launch environment variable that overrides the remote base URL, for
    /// example `GTK_TUTORIAL_ASSETS_BASE_URL=http://127.0.0.1:8080/Assets/`.
    public static let remoteBaseURLEnvironmentKey = "GTK_TUTORIAL_ASSETS_BASE_URL"

    private let mainBundle: Bundle
    private let moduleBundle: Bundle
    public let remoteBaseURL: URL?

    public init(
        mainBundle: Bundle? = nil,
        moduleBundle: Bundle? = nil,
        remoteBaseURL: URL? = GTKTutorialResourceResolver.configuredRemoteBaseURL()
    ) {
        self.mainBundle = mainBundle ?? .main
        self.moduleBundle = moduleBundle ?? Bundle.module
        self.remoteBaseURL = remoteBaseURL.flatMap { Self.normalizedBaseURL($0) }
    }

    /// Returns the environment override when it is a valid HTTP(S) URL,
    /// otherwise the repository `Assets/` base URL.
    public static func configuredRemoteBaseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if let raw = environment[remoteBaseURLEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw) {
            return normalizedBaseURL(url)
        }
        return defaultRemoteBaseURL
    }

    private static func normalizedBaseURL(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        let text = url.absoluteString
        return text.hasSuffix("/") ? url : URL(string: text + "/")
    }

    /// Local URL inside the host app/module bundle, if that file is bundled.
    public func bundledVideoURL(for tutorial: GTKTutorial) -> URL? {
        bundledURL(tutorial.videoResourceName)
    }

    public func bundledPosterURL(for tutorial: GTKTutorial) -> URL? {
        guard let name = tutorial.posterResourceName else { return nil }
        return bundledURL(name)
    }

    /// URL under the repository `Assets/` folder (or the configured override).
    public func remoteVideoURL(for tutorial: GTKTutorial) -> URL? {
        remoteURL(tutorial.videoResourceName)
    }

    public func remotePosterURL(for tutorial: GTKTutorial) -> URL? {
        guard let name = tutorial.posterResourceName else { return nil }
        return remoteURL(name)
    }

    /// Bundled URL when present, otherwise the repository `Assets/` URL.
    public func videoURL(for tutorial: GTKTutorial) -> URL? {
        resolve(tutorial.videoResourceName)
    }

    public func posterURL(for tutorial: GTKTutorial) -> URL? {
        guard let name = tutorial.posterResourceName else { return nil }
        return resolve(name)
    }

    private func resolve(_ relativePath: String) -> URL? {
        bundledURL(relativePath) ?? remoteURL(relativePath)
    }

    private func bundledURL(_ relativePath: String) -> URL? {
        guard !relativePath.isEmpty else { return nil }
        let file = (relativePath as NSString).lastPathComponent
        let subdirectory = (relativePath as NSString).deletingLastPathComponent
        let nested = subdirectory.isEmpty ? Self.resourceDirectory : "\(Self.resourceDirectory)/\(subdirectory)"
        if let url = mainBundle.url(forResource: (file as NSString).deletingPathExtension, withExtension: (file as NSString).pathExtension, subdirectory: nested) {
            return url
        }
        if let url = mainBundle.url(forResource: file, withExtension: nil, subdirectory: Self.resourceDirectory) {
            return url
        }
        // Xcode flattens resources that are not folder references, so accept a
        // top-level bundle resource with the same file name as well.
        let ext = (file as NSString).pathExtension
        let base = (file as NSString).deletingPathExtension
        if let url = mainBundle.url(forResource: base, withExtension: ext.isEmpty ? nil : ext) {
            return url
        }
        if let url = moduleBundle.url(forResource: (file as NSString).deletingPathExtension, withExtension: (file as NSString).pathExtension, subdirectory: subdirectory.isEmpty ? nil : subdirectory) {
            return url
        }
        return nil
    }

    private func remoteURL(_ relativePath: String) -> URL? {
        guard let base = remoteBaseURL, !relativePath.isEmpty, !relativePath.hasPrefix("/") else { return nil }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return components.reduce(base) { $0.appendingPathComponent($1) }
    }
}

/// Remembers which tutorials the user completed. Standard UserDefaults only;
/// no sensitive data is stored here.
public final class GTKTutorialProgressStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "com.Portal.GuidedTutorialKit.completed"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func isCompleted(_ tutorialID: String) -> Bool {
        completedIDs().contains(tutorialID)
    }

    public func markCompleted(_ tutorialID: String) {
        var ids = completedIDs()
        guard !ids.contains(tutorialID) else { return }
        ids.append(tutorialID)
        defaults.set(ids, forKey: key)
    }

    public func reset() {
        defaults.removeObject(forKey: key)
    }

    public func completedIDs() -> [String] {
        (defaults.stringArray(forKey: key) ?? [])
    }
}

/// Accessibility labels and transcripts for tutorial playback.
public struct GTKTutorialAccessibilityManager: Sendable {
    public init() {}

    public func playbackLabel(for tutorial: GTKTutorial) -> String {
        "Tutorial: \(tutorial.title). \(tutorial.description)"
    }

    public func transcript(for tutorial: GTKTutorial) -> String {
        tutorial.transcript
    }

    public func fallbackInstructions(for tutorial: GTKTutorial) -> [String] {
        tutorial.writtenInstructions
    }
}

/// Loads the versioned manifest and exposes tutorials. The manifest is read
/// from the host app's `DeviceTutorials` directory, with a bundled default
/// manifest as fallback. Media is fetched from the repository `Assets/` folder.
public final class GTKManager: @unchecked Sendable {
    public static let shared = GTKManager()

    public let manifest: GTKTutorialManifest
    public let resolver: GTKTutorialResourceResolver
    public let progressStore: GTKTutorialProgressStore
    public let accessibility: GTKTutorialAccessibilityManager

    public init(
        mainBundle: Bundle? = nil,
        moduleBundle: Bundle? = nil,
        progressStore: GTKTutorialProgressStore = GTKTutorialProgressStore(),
        remoteBaseURL: URL? = GTKTutorialResourceResolver.configuredRemoteBaseURL()
    ) {
        let main = mainBundle ?? .main
        let module = moduleBundle ?? Bundle.module
        self.resolver = GTKTutorialResourceResolver(mainBundle: main, moduleBundle: module, remoteBaseURL: remoteBaseURL)
        self.progressStore = progressStore
        self.accessibility = GTKTutorialAccessibilityManager()
        self.manifest = Self.loadManifest(mainBundle: main, moduleBundle: module)
    }

    public static func loadManifest(mainBundle: Bundle, moduleBundle: Bundle) -> GTKTutorialManifest {
        let candidates: [URL?] = [
            mainBundle.url(forResource: "Tutorials", withExtension: "json", subdirectory: GTKTutorialResourceResolver.resourceDirectory),
            moduleBundle.url(forResource: "Tutorials", withExtension: "json")
        ]
        let decoder = JSONDecoder()
        for url in candidates.compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), let manifest = try? decoder.decode(GTKTutorialManifest.self, from: data) {
                return manifest
            }
        }
        return GTKTutorialManifest(schemaVersion: 1, tutorials: [])
    }

    public func tutorials() -> [GTKTutorial] {
        manifest.tutorials
    }

    public func tutorial(id: String) -> GTKTutorial? {
        manifest.tutorials.first { $0.id == id }
    }

    public func tutorials(for platform: GTKTutorialPlatform) -> [GTKTutorial] {
        manifest.tutorials.filter { $0.platform == platform || $0.platform == .universal }
    }

    public func tutorial(forSetupFlow flow: String) -> GTKTutorial? {
        manifest.tutorials.first { $0.setupFlow == flow }
    }

    public func isCompleted(_ tutorialID: String) -> Bool {
        progressStore.isCompleted(tutorialID)
    }

    public func markCompleted(_ tutorialID: String) {
        progressStore.markCompleted(tutorialID)
    }

    /// Local URL when the host app bundles the video; otherwise nil.
    public func bundledVideoURL(for tutorial: GTKTutorial) -> URL? {
        resolver.bundledVideoURL(for: tutorial)
    }

    /// URL under the repository `Assets/` folder for the video.
    public func remoteVideoURL(for tutorial: GTKTutorial) -> URL? {
        resolver.remoteVideoURL(for: tutorial)
    }

    public func remotePosterURL(for tutorial: GTKTutorial) -> URL? {
        resolver.remotePosterURL(for: tutorial)
    }

    /// Returns a bundled URL when the host app ships the video, otherwise the
    /// URL under the repository `Assets/` folder. Returns nil when the app
    /// bundles nothing and no remote base URL is configured.
    public func videoURL(for tutorial: GTKTutorial) -> URL? {
        resolver.videoURL(for: tutorial)
    }

    public func posterURL(for tutorial: GTKTutorial) -> URL? {
        resolver.posterURL(for: tutorial)
    }
}
