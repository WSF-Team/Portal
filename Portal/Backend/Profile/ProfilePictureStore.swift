import UIKit

/// Loads profile pictures, keeps a local cache and stores the selected picture.
/// Preset pictures live in the "Profile pictures" folder of the GitHub repo.
@MainActor
final class ProfilePictureStore: ObservableObject {
	static let shared = ProfilePictureStore()

	@Published private(set) var currentImage: UIImage?
	@Published private(set) var presetFileNames: [String] = ["Cat.png", "Drake.png", "Pink.png"]
	@Published private(set) var presetImages: [String: UIImage] = [:]
	@Published private(set) var isLoadingPresets = false
	@Published var errorMessage: String?

	private static let _repository = "WSF-Team/Portal"
	private static let _branch = "main"
	private static let _presetFolder = "Profile pictures"

	private let _fileManager = FileManager.default
	private let _rootDirectory: URL
	private let _cacheDirectory: URL
	private let _currentURL: URL
	private var _remoteURLs: [String: URL] = [:]
	private var _didLoadPresets = false

	private init() {
		let base = (try? _fileManager.url(
			for: .applicationSupportDirectory,
			in: .userDomainMask,
			appropriateFor: nil,
			create: true
		)) ?? _fileManager.temporaryDirectory
		_rootDirectory = base.appendingPathComponent("ProfilePictures", isDirectory: true)
		_cacheDirectory = _rootDirectory.appendingPathComponent("Cache", isDirectory: true)
		_currentURL = _rootDirectory.appendingPathComponent("current.jpg")
		try? _fileManager.createDirectory(at: _cacheDirectory, withIntermediateDirectories: true)
		if let data = try? Data(contentsOf: _currentURL) {
			currentImage = UIImage(data: data)
		}
	}

	// MARK: - Presets

	func loadPresetsIfNeeded() async {
		guard !_didLoadPresets else { return }
		await loadPresets()
	}

	func loadPresets() async {
		guard !isLoadingPresets else { return }
		isLoadingPresets = true
		defer { isLoadingPresets = false }

		if let remote = await _fetchRemotePresets(), !remote.isEmpty {
			presetFileNames = remote.map(\.name)
			_remoteURLs = Dictionary(uniqueKeysWithValues: remote.map { ($0.name, $0.url) })
		}

		for fileName in presetFileNames {
			if let image = await _loadPresetImage(fileName: fileName) {
				presetImages[fileName] = image
			}
		}
		_didLoadPresets = true
	}

	private func _fetchRemotePresets() async -> [(name: String, url: URL)]? {
		let encodedFolder = Self._presetFolder.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? Self._presetFolder
		guard let url = URL(string: "https://api.github.com/repos/\(Self._repository)/contents/\(encodedFolder)") else {
			return nil
		}
		var request = URLRequest(url: url)
		request.setValue("Portal", forHTTPHeaderField: "User-Agent")
		request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
		do {
			let (data, response) = try await URLSession.shared.data(for: request)
			guard
				let http = response as? HTTPURLResponse,
				(200..<300).contains(http.statusCode),
				let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
			else {
				return nil
			}
			let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "webp"]
			return items.compactMap { item -> (name: String, url: URL)? in
				guard
					(item["type"] as? String) == "file",
					let name = item["name"] as? String,
					extensions.contains((name as NSString).pathExtension.lowercased()),
					let downloadString = item["download_url"] as? String,
					let downloadURL = URL(string: downloadString)
				else {
					return nil
				}
				return (name, downloadURL)
			}
			.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
		} catch {
			return nil
		}
	}

	private func _remoteURL(for fileName: String) -> URL? {
		if let url = _remoteURLs[fileName] {
			return url
		}
		let encodedFolder = Self._presetFolder.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? Self._presetFolder
		let encodedName = fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileName
		return URL(string: "https://raw.githubusercontent.com/\(Self._repository)/\(Self._branch)/\(encodedFolder)/\(encodedName)")
	}

	private func _cacheURL(for fileName: String) -> URL {
		_cacheDirectory.appendingPathComponent(fileName)
	}

	private func _loadPresetImage(fileName: String) async -> UIImage? {
		let cached = _cacheURL(for: fileName)
		if let data = try? Data(contentsOf: cached), let image = UIImage(data: data) {
			return image
		}
		guard let url = _remoteURL(for: fileName) else { return nil }
		do {
			let (data, response) = try await URLSession.shared.data(from: url)
			guard
				let http = response as? HTTPURLResponse,
				(200..<300).contains(http.statusCode),
				let image = UIImage(data: data)
			else {
				return nil
			}
			try? data.write(to: cached, options: .atomic)
			return image
		} catch {
			LoggingManager.warning("Could not load profile picture \(fileName): \(error.localizedDescription)", category: "Profile")
			return nil
		}
	}

	// MARK: - Selection

	func selectPreset(fileName: String) async {
		if let image = presetImages[fileName] {
			_setCurrentImage(image)
			return
		}
		if let image = await _loadPresetImage(fileName: fileName) {
			presetImages[fileName] = image
			_setCurrentImage(image)
		}
	}

	func setCustomImage(_ image: UIImage) {
		_setCurrentImage(image)
	}

	private func _setCurrentImage(_ image: UIImage) {
		currentImage = image
		if let data = image.jpegData(compressionQuality: 0.9) {
			try? data.write(to: _currentURL, options: .atomic)
		}
		LoggingManager.info("Profile picture updated", category: "Profile")
	}
}
