import SwiftUI

struct TabbarView: View {
	@AppStorage("Portal.hideTabLabels") private var _hideTabLabels: Bool = false
	@StateObject private var _tabPreferences = TabBarPreferences.shared
	@State private var selectedTab: TabEnum = .home

	private var _tabs: [TabEnum] {
		TabEnum.visibleTabs(hidden: _tabPreferences.hiddenTabs, order: _tabPreferences.tabOrder)
	}

	var body: some View {
		TabView(selection: $selectedTab) {
			ForEach(_tabs, id: \.hashValue) { tab in
				TabEnum.view(for: tab)
					.tabItem {
						if _hideTabLabels {
							Image(systemName: tab.icon)
						} else {
							Label(tab.title, systemImage: tab.icon)
						}
					}
					.tag(tab)
			}
		}
		.onAppear {
			if !_tabs.contains(selectedTab) {
				selectedTab = _tabs.first ?? .settings
			}
		}
		.onChange(of: _tabPreferences.hiddenTabs) { _ in
			if !_tabs.contains(selectedTab) {
				selectedTab = _tabs.first ?? .settings
			}
		}
	}
}
