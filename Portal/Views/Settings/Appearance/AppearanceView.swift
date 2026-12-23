import SwiftUI
import NimbleViews
import UIKit

struct AppearanceView: View {
	@AppStorage("Portal.userInterfaceStyle")
	private var _userIntefacerStyle: Int = UIUserInterfaceStyle.unspecified.rawValue
	
	@AppStorage("Portal.shouldTintIcons")
	private var _shouldTintIcons: Bool = false
	
	@AppStorage("Portal.shouldChangeIconsBasedOffStyle")
	private var _shouldChangeIconsBasedOffStyle: Bool = false
	
	@AppStorage("Portal.hideTabLabels")
	private var _hideTabLabels: Bool = false
	
	@AppStorage("Portal.userTintColor")
	private var _selectedColorHex: String = "#848ef9"
	
	@State private var _isShowingLanguagePicker: Bool = false
	
	private var _tintColorBinding: Binding<Color> {
		Binding(
			get: { Color(hex: _selectedColorHex) },
			set: { _selectedColorHex = $0.toHex() }
		)
	}
	
	var body: some View {
		NBList(.localized("Appearance")) {
			Section {
				Picker(.localized("Appearance"), selection: $_userIntefacerStyle) {
					ForEach(UIUserInterfaceStyle.allCases.sorted(by: { $0.rawValue < $1.rawValue }), id: \.rawValue) { style in
						Text(style.label).tag(style.rawValue)
					}
				}
				.pickerStyle(.segmented)
			}
			
			Section {
				ColorPicker(
					.localized("Theme Color"),
					selection: _tintColorBinding,
					supportsOpacity: false
				)
			}
			
			Section {
				Button {
					_isShowingLanguagePicker = true
				} label: {
					HStack {
						Label(.localized("Language"), systemImage: "globe")
						Spacer()
						Text(LanguageManager.shared.selectedDisplayName)
							.foregroundStyle(.secondary)
					}
				}
				.foregroundStyle(.primary)
			}
			
			Section {
				Toggle(.localized("Hide Tab Labels"), isOn: $_hideTabLabels)
				NavigationLink {
					CustomizeTabBarView()
				} label: {
					Label(.localized("Customize Tab Bar"), systemImage: "rectangle.split.3x1")
				}
			} footer: {
				Text("Choose which tabs are shown and reorder them. Settings and at least one other tab are always shown.")
			}
			
			if #available(iOS 18.0, *) {
				NBSection(.localized("Library")) {
					Toggle(.localized("Dynamic Icons"), isOn: $_shouldChangeIconsBasedOffStyle)
					if #available(iOS 18.2, *) {
						Toggle(.localized("Tinted Icons"), isOn: $_shouldTintIcons)
					}
				}
			}
		}
		.onChange(of: _userIntefacerStyle) { value in
			if let style = UIUserInterfaceStyle(rawValue: value) {
				UIApplication.topViewController()?.view.window?.overrideUserInterfaceStyle = style
			}
		}
		.onChange(of: _selectedColorHex) { value in
			UIApplication.topViewController()?.view.window?.tintColor = UIColor(Color(hex: value))
		}
		.sheet(isPresented: $_isShowingLanguagePicker) {
			LanguagePickerView()
		}
	}
}

struct CustomizeTabBarView: View {
	@StateObject private var _preferences = TabBarPreferences.shared

	var body: some View {
		List {
			Section {
				ForEach(_preferences.tabOrder, id: \.self) { tab in
					HStack(spacing: 12) {
						Image(systemName: tab.icon)
							.frame(width: 26)
							.foregroundStyle(Color.accentColor)
						Text(tab.title)
						Spacer()
						if tab == TabBarPreferences.lockedTab {
							Text("Always Shown")
								.font(.caption)
								.foregroundStyle(.secondary)
						} else {
							Toggle("", isOn: Binding(
								get: { _preferences.isVisible(tab) },
								set: { _preferences.setVisible($0, for: tab) }
							))
							.labelsHidden()
							.disabled(_preferences.isVisible(tab) && _preferences.visibleOtherTabCount() <= 1)
						}
					}
				}
				.onMove { source, destination in
					_preferences.move(from: source, to: destination)
				}
			} footer: {
				Text("Tap Edit, then drag the rows to change the tab order. Settings is always shown, and at least one other tab is kept visible.")
			}
		}
		.navigationTitle("Customize Tab Bar")
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			EditButton()
		}
	}
}
