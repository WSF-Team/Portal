import SwiftUI

struct TabbarView: View {
	@AppStorage("Portal.hideTabLabels") private var _hideTabLabels: Bool = false
	@StateObject private var _tabPreferences = TabBarPreferences.shared
	@StateObject private var _router = PortalTabRouter.shared

	private var _tabs: [TabEnum] {
		TabEnum.visibleTabs(hidden: _tabPreferences.hiddenTabs, order: _tabPreferences.tabOrder)
	}

	var body: some View {
		TabView(selection: $_router.selectedTab) {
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
			if !_tabs.contains(_router.selectedTab) {
				_router.selectedTab = _tabs.first ?? .settings
			}
		}
		.onChange(of: _tabPreferences.hiddenTabs) { _ in
			if !_tabs.contains(_router.selectedTab) {
				_router.selectedTab = _tabs.first ?? .settings
			}
		}
	}
}
