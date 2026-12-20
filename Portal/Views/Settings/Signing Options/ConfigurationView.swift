import SwiftUI
import NimbleViews

struct ConfigurationView: View {
	@StateObject private var _optionsManager = OptionsManager.shared
	@StateObject private var _appleIDManager = AppleIDSigningManager.shared
	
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
				NavigationLink(destination: AppleIDSigningView()) {
					VStack(alignment: .leading, spacing: 2) {
						Label(.localized("Apple ID Signing"), systemImage: "person.badge.key")
						Text(_appleIDManager.isSignedIn
							 ? (_appleIDManager.appleID ?? .localized("Signed In"))
							 : .localized("Not Signed In"))
							.font(.footnote)
							.foregroundStyle(.secondary)
					}
				}
			}
			Section {
				NavigationLink(destination: InstallationView()) {
					Label(.localized("Installation"), systemImage: "arrow.down.circle")
				}
			}
			SigningOptionsView(options: $_optionsManager.options)
		}
		.onChange(of: _optionsManager.options) { _ in
			_optionsManager.saveOptions()
		}
	}
}
