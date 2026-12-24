import Foundation
import SwiftUI
#if canImport(TipKit)
import TipKit
#endif

/// Every tip the app can show. The raw value is the TipKit tip ID, so each tip
/// is remembered by itself after the user dismisses it.
enum GuidanceTipID: String, CaseIterable {
	case profile
	case files
	case filePreview
	case addSource
	case sourceList
	case repoNews
	case appDetail
	case download
	case autoSign
	case downloadsBar
	case updateBanner
	case bundleSearch
	case importApp
	case libraryScope
	case signing
	case signingCertificate
	case signingProperties
	case tweaks
	case entitlements
	case appInfo
	case install
	case guidance
	case certificates
	case appleAccount
	case logs
	case liveActivity
	case refresh
	case backup
	case reset
	case appearance
	case installation
}

/// Title, text and icon for each tip. The text says what the feature does and
/// how to use or enable it.
enum GuidanceCopy {
	static func title(for id: GuidanceTipID) -> String {
		switch id {
		case .profile: .localized("Your Profile")
		case .files: .localized("Your Files")
		case .filePreview: .localized("Preview a File")
		case .addSource: .localized("Add a Source")
		case .sourceList: .localized("Sort an App List")
		case .repoNews: .localized("Source News")
		case .appDetail: .localized("App Details")
		case .download: .localized("Download an App")
		case .autoSign: .localized("Auto Sign")
		case .downloadsBar: .localized("Background Downloads")
		case .updateBanner: .localized("Portal Update")
		case .bundleSearch: .localized("Search a Bundle ID")
		case .importApp: .localized("Add Apps")
		case .libraryScope: .localized("Signed and Unsigned")
		case .signing: .localized("Sign an App")
		case .signingCertificate: .localized("Choose a Certificate")
		case .signingProperties: .localized("Signing Properties")
		case .tweaks: .localized("Tweaks")
		case .entitlements: .localized("Entitlements")
		case .appInfo: .localized("App Info")
		case .install: .localized("Install an App")
		case .guidance: .localized("Guidance")
		case .certificates: .localized("Certificates")
		case .appleAccount: .localized("Apple Account Signing")
		case .logs: .localized("Logs")
		case .liveActivity: .localized("Live Activities")
		case .refresh: .localized("Refresh Sources")
		case .backup: .localized("Backup & Restore")
		case .reset: .localized("Reset")
		case .appearance: .localized("Make It Yours")
		case .installation: .localized("Install Server")
		}
	}

	static func message(for id: GuidanceTipID) -> String {
		switch id {
		case .profile:
			.localized("Tap the picture to change your name and photo. Your name shows in the greeting.")
		case .files:
			.localized("Tap + to import files, make a folder or make a text file. Swipe a row to rename, share or delete it.")
		case .filePreview:
			.localized("Tap a file to preview it. Tap a folder to open it.")
		case .addSource:
			.localized("Tap +, paste the source URL and confirm. Portal loads the source and shows its apps.")
		case .sourceList:
			.localized("Tap the menu to sort by name or date. Tap the same option again to reverse the order.")
		case .repoNews:
			.localized("Tap a news card to read the full post from this source.")
		case .appDetail:
			.localized("Tap an app to see screenshots, version notes and permissions. Use the share menu to copy the download link.")
		case .download:
			.localized("Tap Get to download an app. Tap the ring to cancel. Tap Downloaded to open the Library.")
		case .autoSign:
			.localized("Turn on Auto Sign After Download in Settings › Signing Options to sign each app as soon as it downloads.")
		case .downloadsBar:
			.localized("Downloads keep going in the background. Change cellular use in Settings › Refresh & Downloads.")
		case .updateBanner:
			.localized("A newer Portal version is ready. Tap this banner to get it.")
		case .bundleSearch:
			.localized("Type a full bundle ID or part of one, then tap Search. Only apps with that ID are shown.")
		case .importApp:
			.localized("Tap + and choose Import File for an .ipa file, or Import URL for a direct link.")
		case .libraryScope:
			.localized("Unsigned apps are ready to sign. Signed apps are ready to install.")
		case .signing:
			.localized("Pick a certificate, change the name or icon if you want, then tap Start Signing.")
		case .signingCertificate:
			.localized("Tap this row to use another certificate. Add certificates in Settings › Certificates.")
		case .signingProperties:
			.localized("Set install after signing, file sharing, ProMotion and more here, or for every app in Settings › Signing Options.")
		case .tweaks:
			.localized("Tap + to add .dylib or .deb files. Portal injects them into the app while it signs.")
		case .entitlements:
			.localized("Add an entitlements .plist file to merge extra permissions while signing.")
		case .appInfo:
			.localized("Tap Open In Files to edit the app folder, its dylibs and its frameworks.")
		case .install:
			.localized("Keep the app open while Portal installs. Tap Open when the install is done.")
		case .guidance:
			.localized("Turn on Guidance to see short tips that explain each feature and how to enable it.")
		case .certificates:
			.localized("Tap + and add a .p12 file and a .mobileprovision file. Then tap a certificate to select it.")
		case .appleAccount:
			.localized("Sign in with your Apple Account to get a free certificate for this device. Then choose Apple Account as the signing type.")
		case .logs:
			.localized("Set the filter, turn on Verbose Logging, then use the menu to export or clear the logs.")
		case .liveActivity:
			.localized("Turn on Live Activities to follow a download and its signing on the Lock Screen.")
		case .refresh:
			.localized("Interval Refresh reloads sources on a timer. Startup Refresh reloads them each time Portal opens.")
		case .backup:
			.localized("Create a backup with a password. Restore it here, or send it to another device with Device Share.")
		case .reset:
			.localized("Reset one cache or all data. Portal restarts after a reset, and a reset cannot be undone.")
		case .appearance:
			.localized("Change the theme color, the language, the tab bar and the app icons here.")
		case .installation:
			.localized("Fully Local keeps the install server on this device. Show Sheet adds the share sheet after an export.")
		}
	}

	static func systemImage(for id: GuidanceTipID) -> String {
		switch id {
		case .profile: "person.crop.circle"
		case .files: "folder"
		case .filePreview: "doc.text.magnifyingglass"
		case .addSource: "plus.circle"
		case .sourceList: "arrow.up.arrow.down"
		case .repoNews: "newspaper"
		case .appDetail: "info.circle"
		case .download: "arrow.down.circle"
		case .autoSign: "signature"
		case .downloadsBar: "arrow.down.circle.fill"
		case .updateBanner: "arrow.down.circle.fill"
		case .bundleSearch: "magnifyingglass"
		case .importApp: "plus.circle"
		case .libraryScope: "square.grid.2x2"
		case .signing: "signature"
		case .signingCertificate: "checkmark.seal"
		case .signingProperties: "slider.horizontal.3"
		case .tweaks: "syringe"
		case .entitlements: "doc.badge.gearshape"
		case .appInfo: "folder"
		case .install: "arrow.down.app"
		case .guidance: "lightbulb"
		case .certificates: "checkmark.seal"
		case .appleAccount: "person.badge.key"
		case .logs: "doc.text.magnifyingglass"
		case .liveActivity: "bell.badge"
		case .refresh: "arrow.clockwise.circle"
		case .backup: "externaldrive"
		case .reset: "trash"
		case .appearance: "paintbrush"
		case .installation: "server.rack"
		}
	}
}

/// The Guidance switch in Settings. It turns every in-app tip on or off.
enum Guidance {
	/// Storage key for the Guidance toggle.
	static let storageKey = "Portal.guidanceEnabled"

	/// Storage key for the tip generation. It changes when Guidance is turned
	/// off or on, so every tip can show once again with a fresh TipKit ID.
	private static let generationKey = "Portal.guidanceGeneration"

	static var isEnabled: Bool {
		UserDefaults.standard.bool(forKey: storageKey)
	}

	static var generation: Int {
		UserDefaults.standard.integer(forKey: generationKey)
	}

	private static var shownKey: String {
		"Portal.guidanceShown.\(generation)"
	}

	/// True after this tip was shown and closed in the current generation.
	static func hasShown(_ id: GuidanceTipID) -> Bool {
		let shown = UserDefaults.standard.stringArray(forKey: shownKey) ?? []
		return shown.contains(id.rawValue)
	}

	static func markShown(_ id: GuidanceTipID) {
		var shown = UserDefaults.standard.stringArray(forKey: shownKey) ?? []
		if !shown.contains(id.rawValue) {
			shown.append(id.rawValue)
			UserDefaults.standard.set(shown, forKey: shownKey)
		}
	}

	/// Makes every tip show once again. Call it when the Guidance switch changes.
	static func resetTips() {
		UserDefaults.standard.removeObject(forKey: shownKey)
		UserDefaults.standard.set(generation + 1, forKey: generationKey)
	}

	/// Starts TipKit. Call it once at launch.
	static func configure() {
		#if canImport(TipKit)
		if #available(iOS 17.0, *) {
			try? Tips.configure([
				.datastoreLocation(.applicationDefault),
				.displayFrequency(.immediate)
			])
		}
		#endif
	}
}

#if canImport(TipKit)
@available(iOS 17.0, *)
struct GuidanceTip: Tip {
	let tipID: GuidanceTipID

	var id: String { "Portal.Guidance.\(Guidance.generation).\(tipID.rawValue)" }

	var title: Text {
		Text(GuidanceCopy.title(for: tipID))
	}

	var message: Text? {
		Text(GuidanceCopy.message(for: tipID))
	}

	var image: Image? {
		Image(systemName: GuidanceCopy.systemImage(for: tipID))
	}
}
#endif

/// Shows one tip above the view it is attached to, but only when Guidance is on
/// and the system can show tips.
private struct GuidanceTipModifier: ViewModifier {
	let id: GuidanceTipID

	@AppStorage(Guidance.storageKey) private var isGuidanceEnabled: Bool = false
	@State private var attachTip = false

	func body(content: Content) -> some View {
		#if canImport(TipKit)
		if #available(iOS 17.0, *) {
			Group {
				if isGuidanceEnabled, attachTip {
					content
						.popoverTip(GuidanceTip(tipID: id))
						.task { await markShownWhenDisplayed() }
				} else {
					content
				}
			}
			.onAppear {
				attachTip = isGuidanceEnabled && !Guidance.hasShown(id)
			}
			.onChange(of: isGuidanceEnabled) { enabled in
				attachTip = enabled && !Guidance.hasShown(id)
			}
		} else {
			content
		}
		#else
		content
		#endif
	}

	/// Remembers that this tip was shown, so it does not show again.
	@available(iOS 17.0, *)
	@MainActor
	private func markShownWhenDisplayed() async {
		#if canImport(TipKit)
		let tip = GuidanceTip(tipID: id)
		if tip.shouldDisplay {
			Guidance.markShown(id)
		}
		for await status in tip.statusUpdates {
			if case .available = status {
				Guidance.markShown(id)
			}
		}
		#endif
	}
}

extension View {
	/// Adds a Guidance tip to this view.
	func guidanceTip(_ id: GuidanceTipID) -> some View {
		modifier(GuidanceTipModifier(id: id))
	}
}
