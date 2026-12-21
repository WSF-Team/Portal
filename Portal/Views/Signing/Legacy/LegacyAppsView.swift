import SwiftUI
import LegacyKit

/// Lists apps that have been flagged for legacy compatibility, with quick
/// access to their analysis. Intended for the Library surface.
struct LegacyAppsView: View {
	let apps: [AppInfoPresentable]

	var body: some View {
		List(apps, id: \.uuid) { app in
			NavigationLink {
				LegacyCompatibilityView(app: app)
			} label: {
				Label(app.name ?? "Unknown", systemImage: "cpu")
			}
		}
		.navigationTitle("Legacy Apps")
	}
}
