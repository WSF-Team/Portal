import SwiftUI
import NimbleViews
import AltSourceKit
import NimbleJSON
import OSLog
import UIKit.UIImpactFeedbackGenerator

struct SourcesAddView: View {
	typealias RepositoryDataHandler = Result<ASRepository, Error>
	@Environment(\.dismiss) var dismiss

	private let _dataService = NBFetchService()
	
	@State private var _filteredRecommendedSourcesData: [(url: URL, data: ASRepository)] = []
	private func _refreshFilteredRecommendedSourcesData() {
		let filtered = recommendedSourcesData
			.filter { (url, data) in
				let id = data.id ?? url.absoluteString
				return !Storage.shared.sourceExists(id)
			}
			.sorted { lhs, rhs in
				let lhsName = lhs.data.name ?? ""
				let rhsName = rhs.data.name ?? ""
				return lhsName.localizedCaseInsensitiveCompare(rhsName) == .orderedAscending
			}
		_filteredRecommendedSourcesData = filtered
	}
	
	@State var recommendedSourcesData: [(url: URL, data: ASRepository)] = []
	let recommendedSources: [URL] = [
		DefaultSource.url.absoluteString,
		"https://raw.githubusercontent.com/Aidoku/Aidoku/altstore/apps.json",
		"https://github.com/chachillie/Flycast-iOS/raw/main/flycast-ios.json",
		"https://xitrix.github.io/iTorrent/AltStore.json",
		"https://altstore.oatmealdome.me/",
		"https://raw.githubusercontent.com/LiveContainer/LiveContainer/refs/heads/main/apps.json",
		"https://pokemmo.com/altstore",
		"https://provenance-emu.com/apps.json",
		"https://community-apps.sidestore.io/sidecommunity.json",
		"https://alt.getutm.app",
		"https://raw.githubusercontent.com/paigely/Navic/refs/heads/master/app-repo.json",
		"https://stikdebug.xyz/index.json",
		"https://apps.manicemu.site/altstore",
		"https://alt.crystall1ne.dev",
		"https://mikevillarroel.github.io/mikebuilds-source/originals.json"
	].map { URL(string: $0)! }
	
	@State private var _isImporting = false
	@State private var _sourceURL = ""
	@State private var _previousSourceURL = ""
	
	var body: some View {
		NBNavigationView(.localized("Add Source"), displayMode: .inline) {
			Form {
				NBSection(.localized("Source URL")) {
					TextField(.localized("Enter Source URL"), text: $_sourceURL)
						.keyboardType(.URL)
						.textInputAutocapitalization(.never)
						.autocorrectionDisabled()
						.submitLabel(.done)
						.onSubmit {
							_addSources(from: _sourceURL)
						}
						.onChange(of: _sourceURL) { newValue in
							let isPaste = newValue.count - _previousSourceURL.count > 1
							_previousSourceURL = newValue
							if isPaste {
								_addSources(from: newValue)
							}
						}
				}
				
				Section {
					Button(.localized("Import"), systemImage: "square.and.arrow.down") {
						_addSources(from: UIPasteboard.general.string, showsErrors: true)
					}
					
					Button(.localized("Export"), systemImage: "doc.on.doc") {
						let sources = Storage.shared.getSources()
						guard !sources.isEmpty else {
							UIAlertController.showAlertWithOk(
								title: .localized("Error"),
								message: .localized("No sources to export")
							)
							return
						}
						UIPasteboard.general.string = sources.map {
							$0.sourceURL!.absoluteString
						}.joined(separator: "\n")
						UIAlertController.showAlertWithOk(
							title: .localized("Success"),
							message: .localized("Sources copied to clipboard")
						) {
							dismiss()
						}
					}
				}
				
				if !_filteredRecommendedSourcesData.isEmpty {
					NBSection(.localized("Featured")) {
						ForEach(_filteredRecommendedSourcesData, id: \.url) { (url, source) in
							HStack(spacing: 2) {
								FRIconCellView(
									title: source.name ?? .localized("Unknown"),
									subtitle: url.absoluteString,
									iconUrl: source.currentIconURL
								)
								Button {
									Storage.shared.addSource(url, repository: source) { _ in
										_refreshFilteredRecommendedSourcesData()
									}
								} label: {
									NBButton(.localized("Add"), systemImage: "arrow.down", style: .text)
								}
							}
						}
					}
				}
			}
			.toolbar {
				NBToolbarButton(role: .cancel)
				
				if _isImporting {
					ToolbarItem(placement: .confirmationAction) {
						ProgressView()
					}
				}
			}
			.animation(.default, value: _filteredRecommendedSourcesData.map { $0.data.id ?? "" })
			.task {
				await _fetchRecommendedRepositories()
			}
		}
	}
	
	private func _fetchRecommendedRepositories() async {
		let fetched = await _concurrentFetchRepositories(from: recommendedSources)
		await MainActor.run {
			recommendedSourcesData = fetched
			_refreshFilteredRecommendedSourcesData()
		}
	}
	
	private func _addSources(from code: String?, showsErrors: Bool = false) {
		guard !_isImporting else { return }
		
		let decoded = ASDeobfuscator(with: code ?? "").decode()
		let repoUrls = decoded.compactMap { URL(string: $0) }.filter {
			["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil
		}
		
		guard !repoUrls.isEmpty, repoUrls.count == decoded.count else {
			if showsErrors {
				UIAlertController.showAlertWithOk(
					title: .localized("Error"),
					message: .localized("No valid source URLs found.")
				)
			}
			return
		}
		
		_isImporting = true
		
		Task {
			let fetched = await _concurrentFetchRepositories(from: repoUrls)
			
			let dict = Dictionary(fetched, uniquingKeysWith: { first, _ in first })

			await MainActor.run {
				guard !dict.isEmpty else {
					_isImporting = false
					UIAlertController.showAlertWithOk(
						title: .localized("Error"),
						message: .localized("Unable to load this source.")
					)
					return
				}
				
				Storage.shared.addSources(repos: dict) { error in
					if error == nil {
						dismiss()
					} else {
						_isImporting = false
					}
				}
			}
		}
	}
	
	private func _concurrentFetchRepositories(
		from urls: [URL]
	) async -> [(url: URL, data: ASRepository)] {
		var results: [(url: URL, data: ASRepository)] = []
		
		let dataService = _dataService
		
		await withTaskGroup(of: Void.self) { group in
			for url in urls {
				group.addTask {
					await withCheckedContinuation { continuation in
						dataService.fetch<ASRepository>(from: url) { (result: RepositoryDataHandler) in
							switch result {
							case .success(let repo):
								Task { @MainActor in
									results.append((url: url, data: repo))
								}
							case .failure(let error):
								LoggingManager.error("Failed to fetch \(url): \(error.localizedDescription)", category: "Sources")
							}
							continuation.resume()
						}
					}
				}
			}
			await group.waitForAll()
		}
		
		return results
	}

}
