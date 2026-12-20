import SwiftUI
import NimbleViews

struct AutomaticDylibsView: View {
	@Binding var options: Options
	@State private var _isAddingPresenting = false
	
	var body: some View {
		NBList(.localized("Automatic Dylibs")) {
			NBSection(.localized("Dylibs")) {
				if !options.autoDylibs.isEmpty {
					ForEach(options.autoDylibs, id: \.absoluteString) { dylib in
						_file(dylib)
					}
				} else {
					Text(verbatim: .localized("No dylibs added."))
						.font(.footnote)
						.foregroundColor(.disabled())
				}
			}
		}
		.toolbar {
			NBToolbarButton(
				systemImage: "plus",
				style: .icon,
				placement: .topBarTrailing
			) {
				_isAddingPresenting = true
			}
		}
		.sheet(isPresented: $_isAddingPresenting) {
			FileImporterRepresentableView(
				allowedContentTypes: [.dylib],
				allowsMultipleSelection: true,
				onDocumentsPicked: { urls in
					guard !urls.isEmpty else { return }
					
					for url in urls {
						FileManager.default.moveAndStore(url, with: "PortalAutoDylib") { url in
							options.autoDylibs.append(url)
						}
					}
				}
			)
			.ignoresSafeArea()
		}
		.animation(.smooth, value: options.autoDylibs)
	}
}

extension AutomaticDylibsView {
	@ViewBuilder
	private func _file(_ dylib: URL) -> some View {
		Label(dylib.lastPathComponent, systemImage: "shippingbox")
			.lineLimit(2)
			.frame(maxWidth: .infinity, alignment: .leading)
			.swipeActions(edge: .trailing, allowsFullSwipe: true) {
				_fileActions(dylib)
			}
			.contextMenu {
				_fileActions(dylib)
			}
	}
	
	@ViewBuilder
	private func _fileActions(_ dylib: URL) -> some View {
		Button(role: .destructive) {
			FileManager.default.deleteStored(dylib) { url in
				if let index = options.autoDylibs.firstIndex(where: { $0 == url }) {
					options.autoDylibs.remove(at: index)
				}
			}
		} label: {
			Image(systemName: "trash")
		}
	}
}
