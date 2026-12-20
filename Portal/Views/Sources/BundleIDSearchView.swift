import SwiftUI
import NimbleViews
import NukeUI

struct BundleIDSearchView: View {
	@State private var _query = ""
	@State private var _isSearching = false
	@State private var _result: AppleStoreApp?
	@State private var _errorMessage: String?
	@State private var _expandedTextID: String?
	@FocusState private var _isBundleIDFocused: Bool
	
	var body: some View {
		Form {
			NBSection(.localized("Search")) {
				TextField(.localized("App Name or Bundle ID"), text: $_query)
					.keyboardType(.URL)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.submitLabel(.search)
					.focused($_isBundleIDFocused)
					.onSubmit {
						_search()
					}
				
				Button {
					_search()
				} label: {
					if _isSearching {
						HStack {
							Spacer()
							ProgressView()
							Spacer()
						}
					} else {
						Label(.localized("Search"), systemImage: "magnifyingglass")
					}
				}
				.disabled(
					_isSearching ||
					_query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
				)
			}
			
			if let errorMessage = _errorMessage {
				Section {
					Text(errorMessage)
						.font(.subheadline)
						.foregroundStyle(.red)
				}
			}
			
			if let result = _result {
				_resultContent(result)
			}
		}
		.navigationTitle(.localized("Search Bundle ID"))
		.navigationBarTitleDisplayMode(.inline)
		.animation(.default, value: _result?.trackId)
		.animation(.default, value: _errorMessage)
	}
}

extension BundleIDSearchView {
	@ViewBuilder
	private func _resultContent(_ app: AppleStoreApp) -> some View {
		Section {
			HStack(spacing: 16) {
				_appIcon(app)
				
				VStack(alignment: .leading, spacing: 4) {
					Text(app.trackName ?? .localized("Unknown"))
						.font(.title3.bold())
						.foregroundStyle(.primary)
					
					if let artistName = app.artistName {
						Text(artistName)
							.font(.subheadline)
							.foregroundStyle(.secondary)
					}
				}
			}
			.padding(.vertical, 4)
			
			if let urlString = app.trackViewUrl, let url = URL(string: urlString) {
				Link(destination: url) {
					Label(.localized("Open in App Store"), systemImage: "arrow.up.right.square")
				}
			}
		}
		
		NBSection(.localized("Information")) {
			_infoRow(.localized("Bundle ID"), app.bundleId)
			_infoRow(.localized("Version"), app.version)
			_infoRow(.localized("Developer"), app.artistName)
			_infoRow(.localized("Seller"), app.sellerName)
			_infoRow(.localized("Category"), app.categoryText)
			_infoRow(.localized("Price"), app.formattedPrice)
			_infoRow(.localized("Size"), app.formattedSize)
			_infoRow(.localized("Minimum iOS"), app.minimumOsVersion)
			_infoRow(.localized("Updated"), app.formattedUpdatedDate)
			_infoRow(.localized("Rating"), app.formattedRating)
		}
		
		if let description = app.description, !description.isEmpty {
			NBSection(.localized("Description")) {
				ExpandableText(
					text: description,
					lineLimit: 6,
					id: "bundleSearchDescription",
					expandedID: $_expandedTextID
				)
			}
		}
		
		if let releaseNotes = app.releaseNotes, !releaseNotes.isEmpty {
			NBSection(.localized("What's New")) {
				Text(releaseNotes)
					.font(.subheadline)
					.frame(maxWidth: .infinity, alignment: .leading)
			}
		}
		
		if let screenshotURLs = app.allScreenshotURLs, !screenshotURLs.isEmpty {
			NBSection(.localized("Screenshots")) {
				_screenshots(urls: screenshotURLs)
			}
		}
	}
	
	@ViewBuilder
	private func _appIcon(_ app: AppleStoreApp) -> some View {
		if let iconURL = app.iconURL {
			LazyImage(url: iconURL) { state in
				if let image = state.image {
					image.appIconStyle(size: 64, isCircle: false)
				} else {
					Image("App_Unknown").appIconStyle(size: 64, isCircle: false)
				}
			}
		} else {
			Image("App_Unknown").appIconStyle(size: 64, isCircle: false)
		}
	}
	
	@ViewBuilder
	private func _infoRow(_ title: String, _ value: String?) -> some View {
		if let value, !value.isEmpty {
			LabeledContent(title, value: value)
		}
	}
	
	@ViewBuilder
	private func _screenshots(urls: [URL]) -> some View {
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 12) {
				ForEach(urls.indices, id: \.self) { index in
					LazyImage(url: urls[index]) { state in
						if let image = state.image {
							image
								.resizable()
								.aspectRatio(contentMode: .fit)
								.frame(maxWidth: 180, maxHeight: 320)
								.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
						}
					}
				}
			}
			.padding(.vertical, 4)
		}
	}
}

extension BundleIDSearchView {
	private func _search() {
		let query = _query.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !query.isEmpty, !_isSearching else { return }
		
		_isBundleIDFocused = false
		_isSearching = true
		_errorMessage = nil
		_result = nil
		
		Task {
			do {
				let app = try await Self._lookup(query: query)
				await MainActor.run {
					_result = app
					_isSearching = false
				}
			} catch {
				await MainActor.run {
					_errorMessage = error.localizedDescription
					_isSearching = false
				}
			}
		}
	}
	
	private static func _lookup(query: String) async throws -> AppleStoreApp {
		if _looksLikeBundleID(query), let app = try? await _lookupByBundleID(query) {
			return app
		}
		
		return try await _searchByName(query)
	}
	
	private static func _looksLikeBundleID(_ query: String) -> Bool {
		query.contains(".") && !query.contains(where: \.isWhitespace)
	}
	
	private static func _lookupByBundleID(_ bundleID: String) async throws -> AppleStoreApp {
		var components = URLComponents(string: "https://itunes.apple.com/lookup")
		components?.queryItems = [
			URLQueryItem(name: "bundleId", value: bundleID),
			URLQueryItem(name: "country", value: "us")
		]
		
		guard let url = components?.url else {
			throw BundleIDLookupError.notFound
		}
		
		return try await _fetchFirstApp(from: url)
	}
	
	private static func _searchByName(_ name: String) async throws -> AppleStoreApp {
		var components = URLComponents(string: "https://itunes.apple.com/search")
		components?.queryItems = [
			URLQueryItem(name: "term", value: name),
			URLQueryItem(name: "entity", value: "software"),
			URLQueryItem(name: "limit", value: "10"),
			URLQueryItem(name: "country", value: "us")
		]
		
		guard let url = components?.url else {
			throw BundleIDLookupError.notFound
		}
		
		return try await _fetchFirstApp(from: url)
	}
	
	private static func _fetchFirstApp(from url: URL) async throws -> AppleStoreApp {
		var request = URLRequest(url: url)
		request.cachePolicy = .reloadIgnoringLocalCacheData
		request.timeoutInterval = 15
		
		let (data, response) = try await URLSession.shared.data(for: request)
		
		guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
			throw BundleIDLookupError.network
		}
		
		let decoded = try JSONDecoder().decode(AppleLookupResponse.self, from: data)
		
		guard let app = decoded.results.first else {
			throw BundleIDLookupError.notFound
		}
		
		return app
	}
}

private struct AppleLookupResponse: Decodable {
	let resultCount: Int
	let results: [AppleStoreApp]
}

private struct AppleStoreApp: Decodable, Identifiable {
	let trackId: Int?
	let trackName: String?
	let bundleId: String?
	let artistName: String?
	let sellerName: String?
	let artworkUrl100: String?
	let artworkUrl512: String?
	let description: String?
	let version: String?
	let trackViewUrl: String?
	let formattedPrice: String?
	let averageUserRating: Double?
	let userRatingCount: Int?
	let primaryGenreName: String?
	let genres: [String]?
	let minimumOsVersion: String?
	let currentVersionReleaseDate: String?
	let releaseNotes: String?
	let fileSizeBytes: String?
	let screenshotUrls: [String]?
	let ipadScreenshotUrls: [String]?
	
	var id: Int { trackId ?? 0 }
	
	var iconURL: URL? {
		URL(string: artworkUrl512 ?? artworkUrl100 ?? "")
	}
	
	var categoryText: String? {
		if let genres, !genres.isEmpty {
			return genres.joined(separator: ", ")
		}
		return primaryGenreName
	}
	
	var formattedSize: String? {
		guard let fileSizeBytes, let bytes = Int64(fileSizeBytes) else { return nil }
		return bytes.formattedByteCount
	}
	
	var formattedUpdatedDate: String? {
		guard let currentVersionReleaseDate else { return nil }
		let formatter = ISO8601DateFormatter()
		formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		let date = formatter.date(from: currentVersionReleaseDate) ?? ISO8601DateFormatter().date(from: currentVersionReleaseDate)
		guard let date else { return currentVersionReleaseDate }
		return DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .none)
	}
	
	var formattedRating: String? {
		guard let averageUserRating, let userRatingCount, userRatingCount > 0 else { return nil }
		return String(format: "%.1f (%lld)", averageUserRating, userRatingCount)
	}
	
	var allScreenshotURLs: [URL]? {
		let strings = (screenshotUrls ?? []) + (ipadScreenshotUrls ?? [])
		let urls = strings.compactMap { URL(string: $0) }
		return urls.isEmpty ? nil : urls
	}
}

enum BundleIDLookupError: LocalizedError {
	case notFound
	case network
	
	var errorDescription: String? {
		switch self {
		case .notFound:
			return .localized("No app was found.")
		case .network:
			return .localized("Unable to get app details from Apple.")
		}
	}
}
