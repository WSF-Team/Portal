import SwiftUI
import Combine
import AltSourceKit
import NimbleViews
import NukeUI
import NimbleExtensions

struct SourceAppsDetailView: View {
	@ObservedObject var downloadManager = DownloadManager.shared
	@State private var _downloadProgress: Double = 0
	@State var cancellable: AnyCancellable?
	private struct _ScreenshotSelection: Identifiable {
		let index: Int
		var id: Int { index }
	}
	
	@State private var _selectedScreenshot: _ScreenshotSelection?
	@State private var _expandedTextID: String?
	
	var currentDownload: Download? {
		downloadManager.getDownload(by: app.currentUniqueId)
	}
	
	let sourceURL: URL?
	let source: ASRepository
	let app: ASRepository.App
	
	var body: some View {
		ScrollView {
			if #available(iOS 18, *) {
				_header().flexibleHeaderContent()
			}
			
			VStack(alignment: .leading, spacing: 10) {
				HStack(spacing: 10) {
					if let iconURL = app.iconURL {
						LazyImage(url: iconURL) { state in
							if let image = state.image {
								image.appIconStyle(size: 111, isCircle: false)
							} else {
								standardIcon
							}
						}
					} else {
						standardIcon
					}

					VStack(alignment: .leading, spacing: 2) {
						Text(app.currentName)
							.font(.title2)
							.fontWeight(.semibold)
							.foregroundColor(.primary)
						
						Text(app.currentDescription ?? .localized("An awesome application"))
							.font(.subheadline)
							.foregroundColor(.secondary)
						
						Spacer()
						
						DownloadButtonView(sourceURL: sourceURL, source: source, app: app)
							.fixedSize()
					}
					.lineLimit(2)
					.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
				}
				
				Divider()
				_infoPills(app: app)
				Divider()
                
				if let screenshotURLs = app.screenshotURLs {
					NBSection(.localized("Screenshots")) {
						_screenshots(screenshotURLs: screenshotURLs)
					}
                    
					Divider()
				}
				
				if
					let currentVer = app.currentVersion,
					let whatsNewDesc = app.currentAppVersion?.localizedDescription
				{
					NBSection(.localized("What's New")) {
						AppVersionInfo(
							version: currentVer,
							date: app.currentDate?.date,
							description: whatsNewDesc,
							id: "whatsNew",
							expandedID: $_expandedTextID
						)
					}
					
					Divider()
				}
				
				if let appDesc = app.localizedDescription {
					ExpandableText(text: appDesc, lineLimit: 5, id: "appDesc", expandedID: $_expandedTextID)
						.frame(maxWidth: .infinity, alignment: .leading)
					
					Divider()
				}
				
				NBSection(.localized("Information")) {
					VStack(spacing: 12) {
						if let sourceName = source.name {
							_infoRow(title: .localized("Source"), value: sourceName)
						}
                        
						if let developer = app.developer {
							_infoRow(title: .localized("Developer"), value: developer)
						}
						
						if let size = app.size {
							_infoRow(title: .localized("Size"), value: size.formattedByteCount)
						}
						
						if let category = app.category {
							_infoRow(title: .localized("Category"), value: category.capitalized)
						}
						
						if let version = app.currentVersion {
							_infoRow(title: .localized("Version"), value: version)
						}
						
						if let date = app.currentDate?.date {
							_infoRow(title: .localized("Updated"), value: DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .none))
						}
						
						if let bundleId = app.id {
							_infoRow(title: .localized("Identifier"), value: bundleId)
						}
					}
				}
				
				if let bundleId = app.id {
					AppStoreCard(bundleID: bundleId)
				}
				
				if let appPermissions = app.appPermissions {
					NBSection(.localized("Permissions")) {
						Group {
							if let entitlements = appPermissions.entitlements {
								NBTitleWithSubtitleView(
									title: .localized("Entitlements"),
									subtitle: entitlements.map(\.name).joined(separator: "\n")
								)
								.copyableText(entitlements.map(\.name).joined(separator: "\n"))
							} else {
								Text(.localized("No Entitlements listed."))
									.font(.subheadline)
									.foregroundStyle(.secondary)
							}
							if let privacyItems = appPermissions.privacy {
								ForEach(privacyItems, id: \.self) { item in
									NBTitleWithSubtitleView(
										title: item.name,
										subtitle: item.usageDescription
									)
									.copyableText(item.usageDescription)
								}
							} else {
								Text(.localized("No Privacy Permissions listed."))
									.font(.subheadline)
									.foregroundStyle(.secondary)
							}
						}
						.padding()
						.background(
							RoundedRectangle(cornerRadius: 18, style: .continuous)
								.fill(Color(.quaternarySystemFill))
						)
					}
				}
			}
			.padding([.horizontal, .bottom])
			.padding(.top, {
				if #available(iOS 18, *) {
					8
				} else {
					0
				}
			}())
		}
		.flexibleHeaderScrollView()
		.shouldSetInset()
		.toolbar {
			NBToolbarMenu(
				systemImage: "square.and.arrow.up",
				style: .icon,
				placement: .topBarTrailing
			) {
				Button(.localized("Share"), systemImage: "square.and.arrow.up") {
					UIActivityViewController.show(activityItems: [_appInfoText])
				}
				if let downloadURL = app.currentDownloadUrl {
					Button(.localized("Copy Download Link"), systemImage: "link") {
						UIPasteboard.general.string = downloadURL.absoluteString
					}
				}
				Button(.localized("Copy App Info"), systemImage: "doc.on.doc") {
					UIPasteboard.general.string = _appInfoText
				}
			}
		}
		.fullScreenCover(item: $_selectedScreenshot) { selection in
			if let screenshotURLs = app.screenshotURLs {
				ScreenshotPreviewView(
					screenshotURLs: screenshotURLs,
					initialIndex: selection.index
				)
			}
		}
	}
	
	private var _appInfoText: String {
		"""
		\(app.currentName) - \(app.currentVersion ?? "0")
		\(app.id ?? "")
		\(app.localizedDescription ?? app.currentDescription ?? "")
		---
		\(source.website?.absoluteString ?? source.name ?? "")
		"""
	}
	
	var standardIcon: some View {
		Image("App_Unknown").appIconStyle(size: 111, isCircle: false)
	}
	
	var standardHeader: some View {
		Image("App_Unknown")
			.resizable()
			.aspectRatio(contentMode: .fill)
			.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
			.clipped()
	}
}

extension SourceAppsDetailView {
	@available(iOS 18.0, *)
	@ViewBuilder
	private func _header() -> some View {
		ZStack {
			if let iconURL = app.iconURL {
				LazyImage(url: iconURL) { state in
					if let image = state.image {
						image.resizable()
							.aspectRatio(contentMode: .fill)
							.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
							.clipped()
					} else {
						standardHeader
					}
				}
			} else {
				standardHeader
			}
			
			NBVariableBlurView()
				.rotationEffect(.degrees(-180))
				.overlay(
					LinearGradient(
						gradient: Gradient(colors: [
							Color.black.opacity(0.8),
							Color.black.opacity(0)
						]),
						startPoint: .top,
						endPoint: .bottom
					)
				)
		}
		.clipShape(
			UnevenRoundedRectangle(
				bottomLeadingRadius: 24,
				bottomTrailingRadius: 24,
				style: .continuous
			)
		)
	}
	
	@ViewBuilder
	private func _infoPills(app: ASRepository.App) -> some View {
		let pillItems = _buildPills(from: app)
		HStack(spacing: 6) {
			ForEach(pillItems.indices, id: \.hashValue) { index in
				let pill = pillItems[index]
				NBPillView(
					title: pill.title,
					icon: pill.icon,
					color: pill.color,
					index: index,
					count: pillItems.count
				)
			}
		}
	}
	
	private func _buildPills(from app: ASRepository.App) -> [NBPillItem] {
		var pills: [NBPillItem] = []
		
		if let version = app.currentVersion {
			pills.append(NBPillItem(title: version, icon: "tag", color: Color.accentColor))
		}
		
		if let size = app.size {
			pills.append(NBPillItem(title: size.formattedByteCount, icon: "archivebox", color: .secondary))
		}
		
		return pills
	}
	
	@ViewBuilder
	private func _infoRow(title: String, value: String) -> some View {
		LabeledContent(title, value: value)
			.copyableText(value)
		Divider()
	}
	
	@ViewBuilder
	private func _screenshots(screenshotURLs: [URL]) -> some View {
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 12) {
				ForEach(screenshotURLs.indices, id: \.self) { index in
					let url = screenshotURLs[index]
					LazyImage(url: url) { state in
						if let image = state.image {
							image
								.resizable()
								.aspectRatio(contentMode: .fit)
								.frame(
									maxWidth: UIScreen.main.bounds.width - 32,
									maxHeight: 400
								)
								.clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
								.overlay {
									RoundedRectangle(cornerRadius: 16, style: .continuous)
										.strokeBorder(.gray.opacity(0.3), lineWidth: 1)
								}
								.onTapGesture {
									_selectedScreenshot = _ScreenshotSelection(index: index)
								}
								.contextMenu {
									if let uiImage = state.imageContainer?.image {
										Button {
											UIPasteboard.general.image = uiImage
										} label: {
											Label(.localized("Copy Image"), systemImage: "photo")
										}
									}
									Button {
										UIPasteboard.general.string = url.absoluteString
									} label: {
										Label(.localized("Copy Link"), systemImage: "link")
									}
								}
						}
					}
				}
			}
			.padding(.horizontal)
			.compatScrollTargetLayout()
		}
		.compatScrollTargetBehavior()
		.padding(.horizontal, -16)
	}
}



struct AppStoreCard: View {
	let bundleID: String
	@State private var _state: LookupState = .loading
	
	private enum LookupState {
		case loading
		case available(AppStoreListing)
		case unavailable
		case failed
	}
	
	var body: some View {
		Group {
			switch _state {
			case .loading:
				_label("Checking App Store…", systemImage: "magnifyingglass", tint: .secondary)
			case .available(let app):
				HStack(spacing: 12) {
					if let artworkURL = app.artworkURL {
						LazyImage(url: artworkURL) { state in
							if let image = state.image {
								image.appIconStyle(size: 52, isCircle: false)
							} else {
								Image("App_Unknown").appIconStyle(size: 52, isCircle: false)
							}
						}
					} else {
						Image("App_Unknown").appIconStyle(size: 52, isCircle: false)
					}
					VStack(alignment: .leading, spacing: 4) {
						Text("Available on the App Store")
							.font(.headline)
						Text(app.trackName ?? "")
							.font(.subheadline)
							.foregroundStyle(.secondary)
						if let storeURL = app.storeURL {
							Link(destination: storeURL) {
								Label("Open App Store", systemImage: "arrow.up.right.square")
									.font(.subheadline)
							}
						}
					}
					.frame(maxWidth: .infinity, alignment: .leading)
				}
			case .unavailable:
				_label("Not available on the App Store", systemImage: "xmark.circle", tint: .secondary)
			case .failed:
				_label("Could not check App Store availability", systemImage: "exclamationmark.triangle", tint: .secondary)
			}
		}
		.padding(14)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(
			RoundedRectangle(cornerRadius: 18, style: .continuous)
				.fill(Color(.quaternarySystemFill))
		)
		.task(id: bundleID) {
			await _lookup()
		}
	}
	
	private func _label(_ title: String, systemImage: String, tint: Color) -> some View {
		Label(title, systemImage: systemImage)
			.font(.subheadline.weight(.medium))
			.foregroundStyle(tint)
	}
	
	@MainActor
	private func _lookup() async {
		_state = .loading
		var components = URLComponents(string: "https://itunes.apple.com/lookup")
		components?.queryItems = [
			URLQueryItem(name: "bundleId", value: bundleID),
			URLQueryItem(name: "country", value: "us")
		]
		guard let url = components?.url else {
			_state = .failed
			return
		}
		
		do {
			var request = URLRequest(url: url)
			request.timeoutInterval = 15
			let (data, response) = try await URLSession.shared.data(for: request)
			guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
				_state = .failed
				return
			}
			let decoded = try JSONDecoder().decode(AppStoreLookupResponse.self, from: data)
			_state = decoded.results.first.map(LookupState.available) ?? .unavailable
		} catch {
			_state = .failed
		}
	}
}

private struct AppStoreLookupResponse: Decodable {
	let resultCount: Int
	let results: [AppStoreListing]
}

private struct AppStoreListing: Decodable {
	let trackName: String?
	let trackViewUrl: String?
	let artworkUrl100: String?
	let artworkUrl512: String?
	
	var storeURL: URL? { URL(string: trackViewUrl ?? "") }
	var artworkURL: URL? { URL(string: artworkUrl512 ?? artworkUrl100 ?? "") }
}
