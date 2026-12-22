import SwiftUI
import NimbleViews
import LegacyKit

struct SigningOptionsView: View {
	@Binding var options: Options
	var temporaryOptions: Options?
	@StateObject private var _runtimeAssets = LegacyRuntimeAssetsModel()
	@State private var _assetError: String?
	
	var body: some View {
		if (temporaryOptions == nil) {
			NBSection(.localized("Protection")) {
				_toggle(
					.localized("PPQ Protection"),
					systemImage: "shield",
					isOn: $options.ppqProtection,
					temporaryValue: temporaryOptions?.ppqProtection
				)
			}
		}
		
		NBSection(.localized("General")) {
			Self.picker(
				.localized("Appearance"),
				systemImage: "paintpalette",
				selection: $options.appAppearance,
				values: Options.AppAppearance.allCases
			)
			
			Self.picker(
				.localized("Minimum Requirement"),
				systemImage: "ruler",
				selection: $options.minimumAppRequirement,
				values: Options.MinimumAppRequirement.allCases
			)
		}
		
		Section {
			Self.picker(
				.localized("Signing Type"),
				systemImage: "signature",
				selection: $options.signingOption,
				values: Options.SigningOption.allCases
			)
		}
		
		if (temporaryOptions == nil) {
			NBSection(.localized("Automatic Dylibs")) {
				NavigationLink {
					AutomaticDylibsView(options: $options)
				} label: {
					Label(.localized("Automatic Dylibs"), systemImage: "shippingbox")
				}
			}
			
			NBSection(.localized("Tweaks")) {
				Self.picker(
					.localized("Injection Path"),
					systemImage: "doc.badge.gearshape",
					selection: $options.injectPath,
					values: Options.InjectPath.allCases
				)
				
				Self.picker(
					.localized("Injection Folder"),
					systemImage: "folder.badge.gearshape",
					selection: $options.injectFolder,
					values: Options.InjectFolder.allCases
				)
				
				_toggle(
					.localized("Inject into Extensions"),
					systemImage: "syringe",
					isOn: $options.injectIntoExtensions,
					temporaryValue: temporaryOptions?.injectIntoExtensions
				)
			}
		}
		
		if (temporaryOptions == nil) {
			NBSection(.localized("Legacy App Support")) {
				_toggle(
					.localized("Enable Legacy App Support"),
					systemImage: "cpu",
					isOn: Binding(
						get: { options.legacyAppSupport },
						set: { newValue in
							options.legacyAppSupport = newValue
							if newValue {
								_runtimeAssets.installIfNeeded()
							}
						}
					),
					temporaryValue: temporaryOptions?.legacyAppSupport
				)
				if _runtimeAssets.isInstalling {
					HStack(spacing: 10) {
						ProgressView()
						Text(.localized("Installing Assets..."))
							.foregroundStyle(.secondary)
					}
				}
			}
			.onAppear {
				if options.legacyAppSupport {
					_runtimeAssets.installIfNeeded()
				}
			}
			.onChange(of: _runtimeAssets.error) { error in
				if let error {
					_assetError = error
				}
			}
			.alert(.localized("Legacy App Support"), isPresented: Binding(
				get: { _assetError != nil },
				set: { if !$0 { _assetError = nil } }
			)) {
				Button(.localized("Retry")) {
					_runtimeAssets.installIfNeeded()
				}
				Button(.localized("OK"), role: .cancel) {}
			} message: {
				Text(_assetError ?? "")
			}
		}

		NBSection(.localized("App Features")) {
			_toggle(
				.localized("File Sharing"),
				systemImage: "folder.badge.person.crop",
				isOn: $options.fileSharing,
				temporaryValue: temporaryOptions?.fileSharing
			)
			
			_toggle(
				.localized("iTunes File Sharing"),
				systemImage: "music.note.list",
				isOn: $options.itunesFileSharing,
				temporaryValue: temporaryOptions?.itunesFileSharing
			)
			
			_toggle(
				.localized("Pro Motion"),
				systemImage: "speedometer",
				isOn: $options.proMotion,
				temporaryValue: temporaryOptions?.proMotion
			)
			
			_toggle(
				.localized("Game Mode"),
				systemImage: "gamecontroller",
				isOn: $options.gameMode,
				temporaryValue: temporaryOptions?.gameMode
			)
			
			_toggle(
				.localized("iPad Fullscreen"),
				systemImage: "ipad.landscape",
				isOn: $options.ipadFullscreen,
				temporaryValue: temporaryOptions?.ipadFullscreen
			)
		}
		
		NBSection(.localized("Removal")) {
			_toggle(
				.localized("Remove URL Scheme"),
				systemImage: "ellipsis.curlybraces",
				isOn: $options.removeURLScheme,
				temporaryValue: temporaryOptions?.removeURLScheme
			)
			
			_toggle(
				.localized("Remove Provisioning"),
				systemImage: "doc.badge.gearshape",
				isOn: $options.removeProvisioning,
				temporaryValue: temporaryOptions?.removeProvisioning
			)
		}
		
		Section {
			_toggle(
				.localized("Force Localize"),
				systemImage: "character.bubble",
				isOn: $options.changeLanguageFilesForCustomDisplayName,
				temporaryValue: temporaryOptions?.changeLanguageFilesForCustomDisplayName
			)
		}
		
		NBSection(.localized("Post Signing")) {
			_toggle(
				.localized("Install After Signing"),
				systemImage: "arrow.down.circle",
				isOn: $options.post_installAppAfterSigned,
				temporaryValue: temporaryOptions?.post_installAppAfterSigned
			)
			_toggle(
				.localized("Delete After Signing"),
				systemImage: "trash",
				isOn: $options.post_deleteAppAfterSigned,
				temporaryValue: temporaryOptions?.post_deleteAppAfterSigned
			)
		}
		
		Section {
			_toggle(
				.localized("Merge Entitlements"),
				systemImage: "doc.plaintext",
				isOn: $options.mergeEntitlements,
				temporaryValue: temporaryOptions?.mergeEntitlements
			).disabled(options.appEntitlementsFile != nil)
		}
		
		NBSection(.localized("Experiments")) {			
			_toggle(
				.localized("Replace Substrate with ElleKit"),
				systemImage: "pencil",
				isOn: $options.experiment_replaceSubstrateWithEllekit,
				temporaryValue: temporaryOptions?.experiment_replaceSubstrateWithEllekit
			)
			
			_toggle(
				.localized("Disable Liquid Glass"),
				systemImage: "18.circle",
				isOn: $options.experiment_disableLiquidGlass,
				temporaryValue: temporaryOptions?.experiment_disableLiquidGlass
			).disabled(options.experiment_supportLiquidGlass)
			
			_toggle(
				.localized("Enable Liquid Glass"),
				systemImage: "26.circle",
				isOn: $options.experiment_supportLiquidGlass,
				temporaryValue: temporaryOptions?.experiment_supportLiquidGlass
			).disabled(options.experiment_disableLiquidGlass)
		}
	}
	
	@ViewBuilder
	static func picker<SelectionValue: Hashable, T: Hashable & LocalizedDescribable>(
		_ title: String,
		systemImage: String,
		selection: Binding<SelectionValue>,
		values: [T]
	) -> some View {
		Picker(selection: selection) {
			ForEach(values, id: \.self) { value in
				Text(value.localizedDescription)
			}
		} label: {
			Label(title, systemImage: systemImage)
		}
	}
	
	@ViewBuilder
	private func _toggle(
		_ title: String,
		systemImage: String,
		isOn: Binding<Bool>,
		temporaryValue: Bool? = nil
	) -> some View {
		Toggle(isOn: isOn) {
			Label {
				if let tempValue = temporaryValue, tempValue != isOn.wrappedValue {
					Text(title).bold()
				} else {
					Text(title)
				}
			} icon: {
				Image(systemName: systemImage)
			}
		}
	}
}

/// Downloads the LegacyKit runtime assets when Legacy App Support is enabled.
@MainActor
final class LegacyRuntimeAssetsModel: ObservableObject {
	@Published private(set) var isInstalling = false
	@Published private(set) var isInstalled = LegacyRuntimeInstaller.isInstalled
	@Published private(set) var progress: Double = 0
	@Published var error: String?

	private var installTask: Task<Void, Never>?

	/// Starts the runtime assets download if they are not installed yet.
	func installIfNeeded() {
		guard !isInstalled, !isInstalling else { return }
		error = nil
		progress = 0
		isInstalling = true
		installTask = Task { [weak self] in
			do {
				try await LegacyRuntimeInstaller.installIfNeeded { value in
					Task { @MainActor in self?.progress = value }
				}
				await MainActor.run {
					self?.isInstalled = LegacyRuntimeInstaller.isInstalled
					self?.progress = 1
					self?.isInstalling = false
				}
			} catch {
				await MainActor.run {
					self?.error = error.localizedDescription
					self?.isInstalling = false
				}
			}
		}
	}
}
