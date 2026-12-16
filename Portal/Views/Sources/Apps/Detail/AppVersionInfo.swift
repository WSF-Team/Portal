import SwiftUI

struct AppVersionInfo: View {
	let version: String
	let date: Date?
	let description: String
	let id: String
	@Binding var expandedID: String?
    
	init(
		version: String,
		date: Date? = nil,
		description: String,
		id: String,
		expandedID: Binding<String?>
	) {
		self.version = version
		self.date = date
		self.description = description
		self.id = id
		self._expandedID = expandedID
	}
	
	private var expanded: Bool {
		expandedID == id
	}
    
	var body: some View {
		VStack(alignment: .leading, spacing: 2) {
			HStack {
				Text("Version \(version)")
					.font(.subheadline)
					.foregroundStyle(.secondary)
                
				Spacer()
                
				if let date {
					Text(date.formatted(.relative(presentation: .named)))
						.font(.subheadline)
						.foregroundStyle(.secondary)
				}
			}
			.padding(.vertical, 4)
			.contentShape(Rectangle())
			.onTapGesture {
				withAnimation {
					expandedID = expanded ? nil : id
				}
			}
            
			ExpandableText(text: description, lineLimit: 5, id: id, expandedID: $expandedID)
		}
		.frame(maxWidth: .infinity, alignment: .leading)
	}
} 
