import SwiftUI
import UIKit

/// The Home tab combines the greeting header and the Files browser in one view.
struct HomeTabView: View {
	var body: some View {
		NavigationStack {
			VStack(spacing: 0) {
				HomeHeader()
				FileBrowserView(directory: URL.documentsDirectory)
			}
			.navigationTitle("Home")
			.navigationBarTitleDisplayMode(.inline)
		}
	}
}

/// Shows only the greeting and the profile picture. Tap the picture to edit the profile.
struct HomeHeader: View {
	@StateObject private var _profileStore = ProfilePictureStore.shared
	@AppStorage("Portal.profileName") private var _profileName: String = ""
	@AppStorage("Portal.didCompleteProfileSetup") private var _didCompleteProfileSetup: Bool = false
	@State private var _showOnboarding = false
	@State private var _showSetup = false

	private var _displayName: String {
		let trimmed = _profileName.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed.isEmpty ? "User" : trimmed
	}

	var body: some View {
		HStack(alignment: .center, spacing: 12) {
			TimelineView(.periodic(from: .now, by: 60)) { context in
				Text("\(_greeting(for: context.date)), \(_displayName)")
					.font(.title2.bold())
					.lineLimit(2)
					.minimumScaleFactor(0.75)
			}
			Spacer(minLength: 0)
			Button {
				_showSetup = true
			} label: {
				_avatar
			}
			.buttonStyle(.plain)
			.accessibilityLabel("Profile")
			.guidanceTip(.profile)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 10)
		.onAppear(perform: _prepare)
		.sheet(isPresented: $_showOnboarding, onDismiss: {
			_didCompleteProfileSetup = true
		}) {
			ProfileSetupView(isOnboarding: true)
		}
		.sheet(isPresented: $_showSetup) {
			ProfileSetupView(isOnboarding: false)
		}
	}

	private var _avatar: some View {
		Group {
			if let image = _profileStore.currentImage {
				Image(uiImage: image)
					.resizable()
					.scaledToFill()
			} else {
				ZStack {
					Color(.tertiarySystemFill)
					Image(systemName: "person.fill")
						.resizable()
						.scaledToFit()
						.padding(13)
						.foregroundStyle(.secondary)
				}
			}
		}
		.frame(width: 56, height: 56)
		.clipShape(Circle())
		.overlay(Circle().stroke(Color.accentColor.opacity(0.35), lineWidth: 2))
	}

	private func _greeting(for date: Date) -> String {
		let hour = Calendar.current.component(.hour, from: date)
		switch hour {
		case 5..<12: return "Good Morning"
		case 12..<17: return "Good Afternoon"
		case 17..<22: return "Good Evening"
		default: return "Good Night"
		}
	}

	private func _prepare() {
		var trimmed = _profileName.trimmingCharacters(in: .whitespacesAndNewlines)
		// Older versions filled the name with the device name ("iPhone").
		if trimmed == UIDevice.current.name {
			_profileName = ""
			trimmed = ""
		}
		if !_didCompleteProfileSetup, trimmed.isEmpty, _profileStore.currentImage == nil {
			_showOnboarding = true
		}
	}
}

/// Onboarding and profile editor. Lets the user set a name and a profile picture.
struct ProfileSetupView: View {
	let isOnboarding: Bool
	@Environment(\.dismiss) private var dismiss
	@StateObject private var _profileStore = ProfilePictureStore.shared
	@AppStorage("Portal.profileName") private var _profileName: String = ""
	@AppStorage("Portal.didCompleteProfileSetup") private var _didCompleteProfileSetup: Bool = false
	@State private var _nameDraft: String = ""
	@State private var _showPicturePicker = false

	var body: some View {
		NavigationStack {
			Form {
				Section {
					HStack {
						Spacer()
						_avatarPreview
						Spacer()
					}
					.listRowBackground(Color.clear)
					Button {
						_showPicturePicker = true
					} label: {
						Label("Choose Profile Picture", systemImage: "photo.on.rectangle")
					}
				} footer: {
					Text(isOnboarding ? "Pick a picture and enter the name you want to see in the greeting." : "This name and picture are shown on Home.")
				}

				Section("Name") {
					TextField("User", text: $_nameDraft)
						.textInputAutocapitalization(.words)
						.autocorrectionDisabled()
				}
			}
			.navigationTitle(isOnboarding ? "Welcome" : "Profile")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(isOnboarding ? "Skip" : "Cancel") {
						if isOnboarding { _didCompleteProfileSetup = true }
						dismiss()
					}
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("Save") {
						let trimmed = _nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
						_profileName = trimmed == UIDevice.current.name ? "" : trimmed
						_didCompleteProfileSetup = true
						dismiss()
					}
				}
			}
			.sheet(isPresented: $_showPicturePicker) {
				ProfilePicturePickerView()
			}
			.onAppear {
				guard _nameDraft.isEmpty else { return }
				let trimmed = _profileName.trimmingCharacters(in: .whitespacesAndNewlines)
				_nameDraft = trimmed == UIDevice.current.name ? "" : trimmed
			}
		}
	}

	private var _avatarPreview: some View {
		Group {
			if let image = _profileStore.currentImage {
				Image(uiImage: image)
					.resizable()
					.scaledToFill()
			} else {
				ZStack {
					Color(.tertiarySystemFill)
					Image(systemName: "person.fill")
						.resizable()
						.scaledToFit()
						.padding(22)
						.foregroundStyle(.secondary)
				}
			}
		}
		.frame(width: 96, height: 96)
		.clipShape(Circle())
		.overlay(Circle().stroke(Color.accentColor.opacity(0.35), lineWidth: 2))
		.accessibilityLabel("Profile Picture")
	}
}
