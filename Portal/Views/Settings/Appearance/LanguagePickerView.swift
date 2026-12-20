import SwiftUI
import NimbleViews

struct LanguagePickerView: View {
	@Environment(\.dismiss) private var dismiss
	@AppStorage(LanguageManager.storageKey)
	private var _selectedCode: String = LanguageManager.systemCode
	
	private let _manager = LanguageManager.shared
	
	var body: some View {
		NBNavigationView(.localized("Language")) {
			NBList(.localized("Language")) {
				Section {
					Button {
						_selectedCode = LanguageManager.systemCode
					} label: {
						_languageRow(
							name: .localized("Default"),
							isSelected: _selectedCode == LanguageManager.systemCode
						)
					}
					.buttonStyle(.plain)
				}
				
				Section {
					ForEach(_manager.languages) { language in
						Button {
							_selectedCode = language.code
						} label: {
							_languageRow(
								name: language.name,
								isSelected: _selectedCode == language.code
							)
						}
						.buttonStyle(.plain)
					}
				}
			}
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button(.localized("Close")) {
						dismiss()
					}
				}
			}
		}
	}
	
	@ViewBuilder
	private func _languageRow(name: String, isSelected: Bool) -> some View {
		HStack(spacing: 12) {
			Text(name)
				.foregroundStyle(.primary)
			Spacer()
			if isSelected {
				Image(systemName: "checkmark")
					.font(.system(size: 15, weight: .semibold))
					.foregroundStyle(.tint)
			}
		}
		.contentShape(Rectangle())
	}
}
