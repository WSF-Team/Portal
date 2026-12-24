import SwiftUI
import NimbleViews

enum TabEnum: String, CaseIterable, Hashable {
	case home
	case sources
	case library
	case settings
	
	var title: String {
		switch self {
		case .home:      	return .localized("Home")
		case .sources:    	return .localized("Sources")
		case .library: 		return .localized("Library")
		case .settings: 	return .localized("Settings")
		}
	}
	
	var icon: String {
		switch self {
		case .home:    		return "house.fill"
		case .sources: 		return "globe.desk"
		case .library: 		return "square.grid.2x2"
		case .settings: 	return "gearshape.2"
		}
	}
	
	@ViewBuilder
	static func view(for tab: TabEnum) -> some View {
		switch tab {
		case .home: HomeTabView()
		case .sources: SourcesView()
		case .library: LibraryView()
		case .settings: SettingsView()
		}
	}
	
	/// Settings is always shown. At least one other tab is always shown so the
	/// tab bar never has fewer than two items. Tabs follow the saved order.
	static func visibleTabs(hidden: Set<TabEnum>, order: [TabEnum] = TabBarPreferences.defaultOrder) -> [TabEnum] {
		var ordered: [TabEnum] = []
		for tab in order where allCases.contains(tab) && !ordered.contains(tab) {
			ordered.append(tab)
		}
		for tab in allCases where !ordered.contains(tab) {
			ordered.append(tab)
		}
		var tabs = ordered.filter { $0 == .settings || !hidden.contains($0) }
		if tabs.count < 2 {
			let fallback = ordered.first { $0 != .settings && !tabs.contains($0) } ?? .sources
			tabs.insert(fallback, at: 0)
		}
		return tabs
	}
	
	static var defaultTabs: [TabEnum] {
		let preferences = TabBarPreferences.shared
		return visibleTabs(hidden: preferences.hiddenTabs, order: preferences.tabOrder)
	}
}

/// Shared tab selection so any view can switch to another tab.
final class PortalTabRouter: ObservableObject {
	static let shared = PortalTabRouter()

	@Published var selectedTab: TabEnum = .home

	private init() {}
}

final class TabBarPreferences: ObservableObject {
	static let shared = TabBarPreferences()
	
	/// Raw value of the tab that can never be hidden.
	static let lockedTab: TabEnum = .settings
	/// Default visible tabs: Home, Sources, Library, Settings.
	static let defaultHiddenTabs: Set<TabEnum> = []
	static let defaultOrder: [TabEnum] = [.home, .sources, .library, .settings]
	
	private static let _hiddenKey = "Portal.hiddenTabs"
	private static let _orderKey = "Portal.tabOrder"
	
	@Published var hiddenTabs: Set<TabEnum> {
		didSet {
			_saveHidden()
		}
	}
	
	@Published var tabOrder: [TabEnum] {
		didSet {
			_saveOrder()
		}
	}
	
	private init() {
		let stored = UserDefaults.standard.stringArray(forKey: Self._hiddenKey).map {
			Set($0.compactMap(TabEnum.init(rawValue:)))
		}
		var hidden = stored ?? Self.defaultHiddenTabs
		hidden.remove(Self.lockedTab)
		let visibleOthers = TabEnum.allCases.filter { $0 != Self.lockedTab && !hidden.contains($0) }
		if visibleOthers.isEmpty {
			hidden.remove(.sources)
		}
		self.hiddenTabs = hidden
		
		let storedOrder = UserDefaults.standard.stringArray(forKey: Self._orderKey)?.compactMap(TabEnum.init(rawValue:)) ?? []
		var order: [TabEnum] = []
		for tab in storedOrder where !order.contains(tab) {
			order.append(tab)
		}
		for tab in Self.defaultOrder where !order.contains(tab) {
			order.append(tab)
		}
		self.tabOrder = order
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
	
	func move(from source: IndexSet, to destination: Int) {
		var updated = tabOrder
		let indices = source.sorted()
		let moving = indices.map { updated[$0] }
		var target = destination
		for index in indices where index < destination {
			target -= 1
		}
		for index in indices.reversed() {
			updated.remove(at: index)
		}
		target = max(0, min(target, updated.count))
		updated.insert(contentsOf: moving, at: target)
		tabOrder = updated
	}
	
	private func _saveHidden() {
		UserDefaults.standard.set(hiddenTabs.map(\.rawValue).sorted(), forKey: Self._hiddenKey)
	}
	
	private func _saveOrder() {
		UserDefaults.standard.set(tabOrder.map(\.rawValue), forKey: Self._orderKey)
	}
}
