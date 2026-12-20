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
