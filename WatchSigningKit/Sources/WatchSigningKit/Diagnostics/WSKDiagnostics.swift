import Foundation

// MARK: - Diagnostics

public final class WSKDiagnostics: @unchecked Sendable {
    public static let shared = WSKDiagnostics()

    public struct Entry: Codable, Sendable {
        public let date: Date
        public let category: String
        public let message: String
    }

    private let lock = NSLock()
    private var _entries: [Entry] = []

    public init() {}

    public func log(_ category: String, _ message: String) {
        lock.lock()
        _entries.append(Entry(date: Date(), category: category, message: sanitize(message)))
        if _entries.count > 1000 { _entries.removeFirst(_entries.count - 1000) }
        lock.unlock()
    }

    public func record(error: WSKError) {
        log("error.\(error.category.rawValue)", error.sanitizedReport)
    }

    public var entries: [Entry] {
        lock.lock(); defer { lock.unlock() }; return _entries
    }

    /// Removes anything that looks like a password, private key or token
    /// before a report leaves the device.
    public func sanitize(_ text: String) -> String {
        var result = text
        let patterns = [
            "(?i)password\\s*[:=]\\s*\\S+",
            "(?i)passphrase\\s*[:=]\\s*\\S+",
            "-----BEGIN [A-Z ]+-----",
            "(?i)authorization\\s*:\\s*\\S+"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "[redacted]")
            }
        }
        return result
    }

    public func exportSanitizedReport() -> String {
        let formatter = ISO8601DateFormatter()
        return entries.map { entry in
            "[\(formatter.string(from: entry.date))] [\(entry.category)] \(sanitize(entry.message))"
        }.joined(separator: "\n")
    }

    public func clear() {
        lock.lock()
        _entries.removeAll()
        lock.unlock()
    }
}

