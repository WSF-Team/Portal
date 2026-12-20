import CoreData
import AltSourceKit
import SwiftUI
import NimbleViews

struct SourcesView: View {
	@Environment(\.horizontalSizeClass) private var horizontalSizeClass
	@StateObject var viewModel = SourcesViewModel.shared
	@State private var _isAddingPresenting = false
	@State private var _isBundleSearchPresenting = false
	@State private var _searchText = ""
	
	private var _orderedSources: [AltSource] {
		Array(_sources).sorted { lhs, rhs in
			let lhsIsDefault = DefaultSource.matches(lhs)
			let rhsIsDefault = DefaultSource.matches(rhs)
			
			if lhsIsDefault != rhsIsDefault {
				return lhsIsDefault
			}
			
			return (lhs.name ?? "").localizedCaseInsensitiveCompare(rhs.name ?? "") == .orderedAscending
		}
	}
	
	private var _filteredSources: [AltSource] {
		_orderedSources.filter { _searchText.isEmpty || ($0.name?.localizedCaseInsensitiveContains(_searchText) ?? false) }
	}
	
	@FetchRequest(
		entity: AltSource.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \AltSource.name, ascending: true)],
		animation: .snappy
	) private var _sources: FetchedResults<AltSource>
	
	var body: some View {
		NBNavigationView(.localized("Sources")) {
			NBListAdaptable {
				if !_filteredSources.isEmpty {
					Section {
						NavigationLink {
							SourceAppsView(object: _orderedSources, viewModel: viewModel, showsSourceBadges: true)
						} label: {
							let isRegular = horizontalSizeClass != .compact
							HStack(spacing: 18) {
								Image("Repositories").appIconStyle()
								NBTitleWithSubtitleView(
									title: .localized("All Repositories"),
									subtitle: .localized("%lld Apps", arguments: viewModel.sources.values.reduce(0) { $0 + $1.apps.count })
								)
							}
							.padding(isRegular ? 12 : 0)
							.background(
								isRegular
									? RoundedRectangle(cornerRadius: 18, style: .continuous)
									.fill(Color(.quaternarySystemFill))
									: nil
							)
						}
						.buttonStyle(.plain)
					}
					
					NBSection(.localized("Repositories")) {
						ForEach(_filteredSources) { source in
							NavigationLink {
								SourceAppsView(object: [source], viewModel: viewModel)
							} label: {
								SourcesCellView(source: source, appCount: viewModel.sources[source]?.apps.count)
							}
							.buttonStyle(.plain)
							.swipeActions(edge: .trailing, allowsFullSwipe: true) {
								if !DefaultSource.matches(source) {
									Button(role: .destructive) {
										Storage.shared.deleteSource(for: source)
									} label: {
										Image(systemName: "trash")
									}
								}
							}
						}
					}
				}
			}
			.searchable(text: $_searchText, placement: .platform(), prompt: "")
			.overlay {
				if _filteredSources.isEmpty {
					if #available(iOS 17, *) {
						ContentUnavailableView {
							Label(.localized("No Sources"), systemImage: "globe.desk.fill")
						}
					}
				}
			}
			.refreshable {
				await viewModel.fetchSources(_sources, refresh: true)
			}
			.toolbar {
				NBToolbarButton(
					systemImage: "magnifyingglass",
					style: .icon,
					placement: .topBarTrailing
				) {
					_isBundleSearchPresenting = true
				}
				
				NBToolbarButton(
					systemImage: "plus",
					style: .icon,
					placement: .topBarTrailing
				) {
					_isAddingPresenting = true
				}
			}
			.sheet(isPresented: $_isAddingPresenting) {
				SourcesAddView()
			}
			.sheet(isPresented: $_isBundleSearchPresenting) {
				BundleIDSearchView()
			}
		}
		.task(id: Array(_sources)) {
			await viewModel.fetchSources(_sources)
		}
	}
}
