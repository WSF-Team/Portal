import SwiftUI
import NimbleViews

enum TabEnum: String, CaseIterable, Hashable {
	case home
	case sources
	case library
	case files
	case certificates
	case settings
	
	var title: String {
		switch self {
		case .home:       	return .localized("Home")
		case .sources:     	return .localized("Sources")
		case .library: 		return .localized("Library")
		case .files: 		return .localized("Files")
		case .settings: 	return .localized("Settings")
		case .certificates:	return .localized("Certificates")
		}
	}
	
	var icon: String {
		switch self {
		case .home:    		return "house.fill"
		case .sources: 		return "globe.desk"
		case .library: 		return "square.grid.2x2"
		case .files: 		return "folder"
		case .settings: 	return "gearshape.2"
		case .certificates: return "person.text.rectangle"
		}
	}
	
	@ViewBuilder
	static func view(for tab: TabEnum) -> some View {
		switch tab {
		case .home: HomeView()
		case .sources: SourcesView()
		case .library: LibraryView()
		case .files: FilesView()
		case .settings: SettingsView()
		case .certificates: NBNavigationView(.localized("Certificates")) { CertificatesView() }
		}
	}
	
	/// Settings is always shown. At least one other tab is always shown so the
	/// tab bar never has fewer than two items.
	static func visibleTabs(hidden: Set<TabEnum>) -> [TabEnum] {
		var tabs = allCases.filter { $0 == .settings || !hidden.contains($0) }
		if tabs.count < 2 {
			let fallback = allCases.first { $0 != .settings && !tabs.contains($0) } ?? .sources
			tabs.insert(fallback, at: 0)
		}
		return tabs
	}
	
	static var defaultTabs: [TabEnum] {
		visibleTabs(hidden: TabBarPreferences.shared.hiddenTabs)
	}
}

final class TabBarPreferences: ObservableObject {
	static let shared = TabBarPreferences()
	
	/// Raw value of the tab that can never be hidden.
	static let lockedTab: TabEnum = .settings
	/// Default visible tabs: Sources, Library, Settings.
	static let defaultHiddenTabs: Set<TabEnum> = [.home, .files, .certificates]
	
	private static let _key = "Portal.hiddenTabs"
	
	@Published var hiddenTabs: Set<TabEnum> {
		didSet {
			_save()
		}
	}
	
	private init() {
		let stored = UserDefaults.standard.stringArray(forKey: Self._key).map {
			Set($0.compactMap(TabEnum.init(rawValue:)))
		}
		var hidden = stored ?? Self.defaultHiddenTabs
		hidden.remove(Self.lockedTab)
		let visibleOthers = TabEnum.allCases.filter { $0 != Self.lockedTab && !hidden.contains($0) }
		if visibleOthers.isEmpty {
			hidden.remove(.sources)
		}
		self.hiddenTabs = hidden
	}
	
	func isVisible(_ tab: TabEnum) -> Bool {
		tab == Self.lockedTab || !hiddenTabs.contains(tab)
	}
	
	func visibleOtherTabCount() -> Int {
		TabEnum.allCases.filter { $0 != Self.lockedTab && !hiddenTabs.contains($0) }.count
	}
	
	func setVisible(_ isVisible: Bool, for tab: TabEnum) {
		guard tab != Self.lockedTab else { return }
		var updated = hiddenTabs
		if isVisible {
			updated.remove(tab)
		} else {
			// Keep at least one non-Settings tab visible.
			guard visibleOtherTabCount() > 1 else { return }
			updated.insert(tab)
		}
		hiddenTabs = updated
	}
	
	private func _save() {
		UserDefaults.standard.set(hiddenTabs.map(\.rawValue).sorted(), forKey: Self._key)
	}
}
