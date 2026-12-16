import SwiftUI

struct ExpandableText: View {
	let text: String
	let lineLimit: Int
	let id: String
	@Binding var expandedID: String?
	
	private var expanded: Bool {
		expandedID == id
	}
	
	var body: some View {
		Text(text)
			.lineLimit(expanded ? nil : lineLimit)
			.contentShape(Rectangle())
			.onTapGesture {
				withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
					expandedID = expanded ? nil : id
				}
			}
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
