import SwiftUI
import NimbleViews

struct InstallationView: View {
	@AppStorage("Portal.useShareSheetForArchiving") private var _useShareSheet: Bool = false
	
	var body: some View {
		NBList(.localized("Installation")) {
			ServerView()
				.guidanceTip(.installation)
			Section {
				Toggle(.localized("Show Sheet when Exporting"), systemImage: "square.and.arrow.up", isOn: $_useShareSheet)
			} footer: {
				Text(.localized("Toggling show sheet will present the share sheet after exporting to your files."))
			}
		}
	}
}
