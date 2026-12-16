import SwiftUI

struct TabbarView: View {
	@AppStorage("Portal.hideTabLabels") private var _hideTabLabels: Bool = false
	@State private var selectedTab: TabEnum = .sources

	var body: some View {
		TabView(selection: $selectedTab) {
			ForEach(TabEnum.defaultTabs, id: \.hashValue) { tab in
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
	}
}
