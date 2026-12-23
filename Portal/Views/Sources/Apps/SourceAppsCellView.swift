import SwiftUI
import AltSourceKit
import NukeUI

final class SourceAppsExpansionState: ObservableObject {
	@Published var expandedID: String?
}

struct SourceAppsCellView: View {
	let sourceURL: URL?
	let source: ASRepository
	let app: ASRepository.App
	var showsSourceBadge: Bool = false
	@ObservedObject var expansion: SourceAppsExpansionState
	
	private var _expansionID: String {
		"\(sourceURL?.absoluteString ?? "")|\(app.id ?? "")|\(app.currentName)"
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			HStack(spacing: 18) {
				_appIcon

				VStack(alignment: .leading, spacing: 2) {
					HStack(spacing: 8) {
						Text(app.currentName)
							.font(.headline)
							.foregroundStyle(.primary)
							.lineLimit(1)
							.truncationMode(.tail)
							.contextMenu {
								Button {
									UIPasteboard.general.string = app.currentName
								} label: {
									Label(.localized("Copy"), systemImage: "doc.on.doc")
								}
							}
						Spacer(minLength: 0)
						if let version = app.currentVersion {
							Text(version)
								.font(.caption)
								.foregroundStyle(.secondary)
								.lineLimit(1)
								.fixedSize(horizontal: true, vertical: false)
								.contextMenu {
									Button {
										UIPasteboard.general.string = version
									} label: {
										Label(.localized("Copy"), systemImage: "doc.on.doc")
									}
								}
						}
					}

					if let bundleId = app.id {
						_copyableLine(bundleId, font: .subheadline, color: .secondary)
					}
				}
				.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

				DownloadButtonView(sourceURL: sourceURL, source: source, app: app)
					.fixedSize()
			}

			_copyableLine(
				app.currentDescription ?? .localized("An awesome application"),
				font: .subheadline,
				color: .secondary
			)

			if let desc = app.localizedDescription {
				ExpandableText(text: desc, lineLimit: 5, id: _expansionID, expandedID: $expansion.expandedID)
					.padding(12)
					.background(
						RoundedRectangle(cornerRadius: 14, style: .continuous)
							.fill(Color(.quaternarySystemFill))
					)
			}
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}

	@ViewBuilder
	private var _appIcon: some View {
		if let iconURL = app.iconURL {
			LazyImage(url: iconURL) { state in
				if let image = state.image {
					image.appIconStyle(size: 56, isCircle: false)
				} else {
					standardIcon
				}
			}
			.overlay(alignment: .bottomTrailing) {
				_sourceBadge
			}
		} else {
			standardIcon
				.overlay(alignment: .bottomTrailing) {
					_sourceBadge
				}
		}
	}

	@ViewBuilder
	private var _sourceBadge: some View {
		if showsSourceBadge, let iconURL = source.currentIconURL {
			LazyImage(url: iconURL) { state in
				if let image = state.image {
					image.appIconStyle(size: 20, isCircle: true, background: Color(uiColor: .secondarySystemBackground))
				}
			}
			.offset(x: 4, y: 4)
		}
	}

	var standardIcon: some View {
		Image("App_Unknown")
			.appIconStyle(size: 56, isCircle: false)
	}

	private func _copyableLine(_ text: String, font: Font, color: Color) -> some View {
		Text(text)
			.font(font)
			.foregroundStyle(color)
			.lineLimit(1)
			.truncationMode(.tail)
			.frame(maxWidth: .infinity, alignment: .leading)
			.contextMenu {
				Button {
					UIPasteboard.general.string = text
				} label: {
					Label(.localized("Copy"), systemImage: "doc.on.doc")
				}
			}
	}
}
