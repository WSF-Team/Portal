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
	
	@AppStorage("Portal.iconTintColor")
	private var _iconColorHex: String = "#848ef9"
	
	@State private var _isShowingLanguagePicker: Bool = false
	
	private var _tintColorBinding: Binding<Color> {
		Binding(
			get: { Color(hex: _selectedColorHex) },
			set: { _selectedColorHex = $0.toHex() }
		)
	}
	
	private var _iconColorBinding: Binding<Color> {
		Binding(
			get: { Color(hex: _iconColorHex) },
			set: { _iconColorHex = $0.toHex() }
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
				.guidanceTip(.appearance)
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
					if _shouldChangeIconsBasedOffStyle || _shouldTintIcons {
						ColorPicker(
							.localized("Icon Color"),
							selection: _iconColorBinding,
							supportsOpacity: false
						)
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
		VStack(spacing: 0) {
			TabBarReorderTable(preferences: _preferences)
			Text("Drag a row to change the tab order. Settings is always shown, and at least one other tab is kept visible.")
				.font(.footnote)
				.foregroundStyle(.secondary)
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(.horizontal, 20)
				.padding(.bottom, 10)
		}
		.background(Color(uiColor: .systemGroupedBackground))
		.navigationTitle("Customize Tab Bar")
		.navigationBarTitleDisplayMode(.inline)
	}
}

/// UIKit table for the tab bar. It is always in editing mode, so the rows show
/// their drag handles and can be reordered without tapping Edit first.
struct TabBarReorderTable: UIViewRepresentable {
	@ObservedObject var preferences: TabBarPreferences

	func makeUIView(context: Context) -> UITableView {
		let tableView = UITableView(frame: .zero, style: .insetGrouped)
		tableView.dataSource = context.coordinator
		tableView.delegate = context.coordinator
		tableView.isEditing = true
		tableView.allowsSelectionDuringEditing = false
		tableView.register(TabBarReorderCell.self, forCellReuseIdentifier: "TabBarRow")
		return tableView
	}

	func updateUIView(_ tableView: UITableView, context: Context) {
		context.coordinator.preferences = preferences
		tableView.reloadData()
	}

	func makeCoordinator() -> Coordinator {
		Coordinator(preferences: preferences)
	}

	final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
		var preferences: TabBarPreferences

		init(preferences: TabBarPreferences) {
			self.preferences = preferences
		}

		func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
			preferences.tabOrder.count
		}

		func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
			let cell = tableView.dequeueReusableCell(withIdentifier: "TabBarRow", for: indexPath) as! TabBarReorderCell
			let tab = preferences.tabOrder[indexPath.row]
			cell.configure(tab: tab, isVisible: preferences.isVisible(tab), isLocked: tab == TabBarPreferences.lockedTab)
			cell.onToggle = { [weak self, weak tableView] isOn in
				self?.preferences.setVisible(isOn, for: tab)
				tableView?.reloadData()
			}
			return cell
		}

		func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
			.none
		}

		func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
			false
		}

		func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
			true
		}

		func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
			var order = preferences.tabOrder
			guard order.indices.contains(sourceIndexPath.row) else { return }
			let tab = order.remove(at: sourceIndexPath.row)
			order.insert(tab, at: min(destinationIndexPath.row, order.count))
			preferences.tabOrder = order
		}
	}
}

final class TabBarReorderCell: UITableViewCell {
	private let _iconView = UIImageView()
	private let _titleLabel = UILabel()
	private let _toggle = UISwitch()
	private let _lockedLabel = UILabel()
	private let _spacer = UIView()
	var onToggle: ((Bool) -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: .default, reuseIdentifier: reuseIdentifier)

		_iconView.tintColor = .tintColor
		_iconView.contentMode = .scaleAspectFit
		_iconView.translatesAutoresizingMaskIntoConstraints = false
		_iconView.widthAnchor.constraint(equalToConstant: 26).isActive = true
		_iconView.heightAnchor.constraint(equalToConstant: 22).isActive = true

		_lockedLabel.text = .localized("Always Shown")
		_lockedLabel.font = .preferredFont(forTextStyle: .caption1)
		_lockedLabel.textColor = .secondaryLabel

		_toggle.addTarget(self, action: #selector(_toggleChanged), for: .valueChanged)

		let stack = UIStackView(arrangedSubviews: [_iconView, _titleLabel, _spacer, _lockedLabel, _toggle])
		stack.axis = .horizontal
		stack.alignment = .center
		stack.spacing = 12
		stack.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(stack)

		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
			stack.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
			stack.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor)
		])
	}

	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(tab: TabEnum, isVisible: Bool, isLocked: Bool) {
		_iconView.image = UIImage(systemName: tab.icon)
		_titleLabel.text = tab.title
		_toggle.isOn = isVisible
		_toggle.isHidden = isLocked
		_lockedLabel.isHidden = !isLocked
	}

	@objc private func _toggleChanged() {
		onToggle?(_toggle.isOn)
	}
}
