import CoreData
import AltSourceKit
import SwiftUI

@MainActor
final class SourcesViewModel: ObservableObject {
	static let shared = SourcesViewModel()
	
	@Published var sources: [AltSource: ASRepository] = [:]
	private(set) var isFinished = true
	
	func fetchSources(_ sources: [AltSource], refresh: Bool = false, batchSize: Int = 4) async {
		guard isFinished else { return }
		isFinished = false
		defer { isFinished = true }
		
		let sourcesArray = sources
		self.sources = [:]
		var fetched = [AltSource: ASRepository]()
		let settings = RefreshDownloadsSettings.shared
		let cache = SourceRepositoryCache.shared
		
		for startIndex in stride(from: 0, to: sourcesArray.count, by: batchSize) {
			let endIndex = min(startIndex + batchSize, sourcesArray.count)
			let batch = Array(sourcesArray[startIndex..<endIndex])
			let batchResults = await withTaskGroup(of: (AltSource, ASRepository?).self, returning: [AltSource: ASRepository].self) { group in
				for source in batch {
					group.addTask {
						guard let url = source.sourceURL else { return (source, nil) }
						let cached = await cache.repository(
							for: url,
							maxAge: settings.automaticSourceRefreshEnabled ? settings.sourceCacheLifetime : .greatestFiniteMagnitude,
							forceRefresh: refresh
						)
						return (source, cached?.repository)
					}
				}
				
				var results = [AltSource: ASRepository]()
				for await (source, repository) in group {
					if let repository { results[source] = repository }
				}
				return results
			}
			fetched.merge(batchResults, uniquingKeysWith: { _, new in new })
			self.sources = fetched
		}
		
	}
	
	func refreshStoredSources() async {
		await fetchSources(Storage.shared.getSources(), refresh: true)
	}
}
