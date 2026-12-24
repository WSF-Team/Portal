import SwiftUI
import NimbleViews

struct ConfigurationView: View {
	@StateObject private var _optionsManager = OptionsManager.shared
	@AppStorage("Portal.autoSignAfterDownload") private var _autoSignAfterDownload: Bool = false
	
	var body: some View {
		NBList(.localized("Signing Options")) {
			Section {
				NavigationLink(destination: ConfigurationDictView(
					title: .localized("Display Names"),
					dataDict: $_optionsManager.options.displayNames
				)
				) {
					Label(.localized("Display Names"), systemImage: "character.cursor.ibeam")
				}
				NavigationLink(destination: ConfigurationDictView(
					title: .localized("Identifiers"),
					dataDict: $_optionsManager.options.identifiers
				)
				) {
					Label(.localized("Identifiers"), systemImage: "person.text.rectangle")
				}
			}
			Section {
				NavigationLink(destination: InstallationView()) {
					Label(.localized("Installation"), systemImage: "arrow.down.circle")
				}
				Toggle(.localized("Auto Sign After Download"), isOn: $_autoSignAfterDownload)
					.guidanceTip(.autoSign)
			} footer: {
				Text("Signs each app with the selected certificate as soon as its download finishes.")
			}
			SigningOptionsView(options: $_optionsManager.options)
		}
		.onChange(of: _optionsManager.options) { _ in
			_optionsManager.saveOptions()
		}
	}
}
