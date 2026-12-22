import AltSourceKit
import CryptoKit
import Foundation

actor SourceRepositoryCache {
	static let shared = SourceRepositoryCache()
	
	struct CachedRepository: Sendable {
		let repository: ASRepository
		let fetchedAt: Date
	}
	
	private struct CacheEntry: Codable {
		let fetchedAt: Date
		let payload: Data
	}
	
	private let _fileManager = FileManager.default
	
	func repository(for url: URL, maxAge: TimeInterval, forceRefresh: Bool = false) async -> CachedRepository? {
		let cached = _cachedRepository(for: url)
		if
			!forceRefresh,
			let cached,
			Date().timeIntervalSince(cached.fetchedAt) < maxAge
		{
			return cached
		}
		
		var request = URLRequest(url: url)
		request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
		request.timeoutInterval = 30
		
		do {
			let (data, response) = try await URLSession.shared.data(for: request)
			if let response = response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
				return cached
			}
			let repository = try JSONDecoder().decode(ASRepository.self, from: data)
			let entry = CacheEntry(fetchedAt: Date(), payload: data)
			let destination = _cacheURL(for: url)
			try _fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
			try JSONEncoder().encode(entry).write(to: destination, options: .atomic)
			return CachedRepository(repository: repository, fetchedAt: entry.fetchedAt)
		} catch {
			return cached
		}
	}
	
	private func _cachedRepository(for url: URL) -> CachedRepository? {
		guard
			let data = try? Data(contentsOf: _cacheURL(for: url)),
			let entry = try? JSONDecoder().decode(CacheEntry.self, from: data),
			let repository = try? JSONDecoder().decode(ASRepository.self, from: entry.payload)
		else {
			return nil
		}
		return CachedRepository(repository: repository, fetchedAt: entry.fetchedAt)
	}
	
	private func _cacheURL(for url: URL) -> URL {
		let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
		let fileName = digest.map { String(format: "%02x", $0) }.joined() + ".json"
		let cacheDirectory = _fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
			.appendingPathComponent("Portal/SourceRepositories", isDirectory: true)
		return cacheDirectory.appendingPathComponent(fileName)
	}
}
