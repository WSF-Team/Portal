import Foundation
import CryptoKit
import WSKNativeCore

// MARK: - Byte helpers

public enum WSKByteOrder {
    public static func readBE32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return data.withUnsafeBytes { raw -> UInt32 in
            var value: UInt32 = 0
            _ = wsk_read_u32_be(raw.bindMemory(to: UInt8.self).baseAddress, data.count, offset, &value)
            return value
        }
    }

    public static func readLE32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return data.withUnsafeBytes { raw -> UInt32 in
            var value: UInt32 = 0
            _ = wsk_read_u32_le(raw.bindMemory(to: UInt8.self).baseAddress, data.count, offset, &value)
            return value
        }
    }

    public static func readLE64(_ data: Data, _ offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        return data.withUnsafeBytes { raw -> UInt64 in
            var value: UInt64 = 0
            _ = wsk_read_u64_le(raw.bindMemory(to: UInt8.self).baseAddress, data.count, offset, &value)
            return value
        }
    }

    public static func readUInt32(_ data: Data, _ offset: Int, bigEndian: Bool) -> UInt32? {
        bigEndian ? readBE32(data, offset) : readLE32(data, offset)
    }
}

public extension Data {
    mutating func appendBE32(_ value: UInt32) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE32(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE64(_ value: UInt64) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendBE64(_ value: UInt64) {
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func writeBE32(_ value: UInt32, at offset: Int) {
        guard offset >= 0, offset + 4 <= count else { return }
        var v = value.bigEndian
        Swift.withUnsafeBytes(of: &v) { bytes in
            replaceSubrange(offset..<(offset + 4), with: bytes)
        }
    }

    mutating func writeLE32(_ value: UInt32, at offset: Int) {
        guard offset >= 0, offset + 4 <= count else { return }
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { bytes in
            replaceSubrange(offset..<(offset + 4), with: bytes)
        }
    }

    mutating func writeLE64(_ value: UInt64, at offset: Int) {
        guard offset >= 0, offset + 8 <= count else { return }
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { bytes in
            replaceSubrange(offset..<(offset + 8), with: bytes)
        }
    }
}

// MARK: - Hashing

public enum WSKHash {
    public static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    public static func sha256(_ bytes: UnsafeRawBufferPointer) -> Data {
        Data(SHA256.hash(data: bytes))
    }

    public static func sha256Hex(_ data: Data) -> String {
        sha256(data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha1(_ data: Data) -> Data {
        Data(Insecure.SHA1.hash(data: data))
    }

    /// Streams a file through SHA-256 without loading it whole.
    public static func sha256(fileAt url: URL, chunkSize: Int = 256 * 1024) throws -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw WSKError(.invalidApplicationStructure, "Cannot read file for hashing.", diagnosticDetail: url.lastPathComponent)
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }

    public static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            wsk_crc32(raw.bindMemory(to: UInt8.self).baseAddress, data.count)
        }
    }

    public static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return a.withUnsafeBytes { ra in
            b.withUnsafeBytes { rb in
                wsk_constant_time_equal(
                    ra.bindMemory(to: UInt8.self).baseAddress,
                    rb.bindMemory(to: UInt8.self).baseAddress,
                    a.count
                ) == 1
            }
        }
    }
}

// MARK: - Safe paths (Phase 9 / 11 security)

public enum WSKSafePath {
    /// Rejects absolute paths, parent traversal and NUL bytes inside archive
    /// member names. Returns a normalized relative path.
    public static func validateRelative(_ path: String) throws -> String {
        guard !path.isEmpty else {
            throw WSKError(.invalidArchive, "Archive contains an empty path.")
        }
        guard !path.contains("\0") else {
            throw WSKError(.invalidArchive, "Archive member path contains a NUL byte.")
        }
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        guard !normalized.hasPrefix("/") else {
            throw WSKError(.invalidArchive, "Archive member uses an absolute path.", diagnosticDetail: path)
        }
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains("..") else {
            throw WSKError(.invalidArchive, "Archive member escapes the extraction directory.", diagnosticDetail: path)
        }
        return components.joined(separator: "/")
    }

    /// Verifies a candidate URL stays inside the given root after symlink and
    /// standard-path resolution.
    public static func resolve(_ relative: String, inside root: URL) throws -> URL {
        let clean = try validateRelative(relative)
        let candidate = root.appendingPathComponent(clean).standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard candidate.path.hasPrefix(prefix) || candidate.path == rootPath else {
            throw WSKError(.invalidArchive, "Resolved path leaves the workspace.", diagnosticDetail: relative)
        }
        return candidate
    }

    /// Checks that no symbolic link under the root points outside the root.
    public static func rejectEscapingSymlinks(in root: URL) throws {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else { return }
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        while let item = enumerator.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values?.isSymbolicLink == true else { continue }
            let destination = try fm.destinationOfSymbolicLink(atPath: item.path)
            let resolved: URL
            if destination.hasPrefix("/") {
                resolved = URL(fileURLWithPath: destination).standardizedFileURL
            } else {
                resolved = item.deletingLastPathComponent()
                    .appendingPathComponent(destination)
                    .standardizedFileURL
            }
            let resolvedPath = resolved.path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            if !resolvedPath.hasPrefix(prefix) && resolvedPath != rootPath {
                throw WSKError(.invalidArchive, "Archive contains a symbolic link that points outside the package.", diagnosticDetail: item.lastPathComponent)
            }
        }
    }
}

// MARK: - Disk space

public enum WSKDiskSpace {
    public static func availableBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let value = values?.volumeAvailableCapacityForImportantUsage { return Int64(value) }
        return nil
    }

    public static func requireFreeSpace(at url: URL, bytes: Int64, operation: String) throws {
        guard let available = availableBytes(at: url) else { return }
        if available < bytes {
            throw WSKError(
                .insufficientStorage,
                "There is not enough free storage for this operation.",
                diagnosticDetail: "Need \(bytes) bytes, \(available) available.",
                failedOperation: operation,
                recoverySuggestion: "Free up storage space and try again.",
                isRetryable: true
            )
        }
    }
}

// MARK: - Secure cleanup and workspace

public final class WSKSecureCleanupManager: @unchecked Sendable {
    public static let shared = WSKSecureCleanupManager()
    private let lock = NSLock()
    private var _directories: [URL] = []

    public init() {}

    public func register(_ url: URL) {
        lock.lock()
        _directories.append(url)
        lock.unlock()
    }

    public func unregister(_ url: URL) {
        lock.lock()
        _directories.removeAll { $0 == url }
        lock.unlock()
    }

    /// Overwrites regular files with zeroes before removing them, then removes
    /// the directory. Symlinks are removed without following.
    public func clean(_ url: URL) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if isDir.boolValue {
            if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: []) {
                while let item = enumerator.nextObject() as? URL {
                    let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    if values?.isSymbolicLink == true { continue }
                    guard values?.isRegularFile == true else { continue }
                    let size = WSKFile.fileSize(item)
                    if size > 0, size <= 64 * 1024 * 1024, let handle = try? FileHandle(forWritingTo: item) {
                        let zeroes = Data(count: 64 * 1024)
                        var remaining = Int(size)
                        while remaining > 0 {
                            let chunk = min(remaining, zeroes.count)
                            try? handle.write(contentsOf: zeroes.prefix(chunk))
                            remaining -= chunk
                        }
                        try? handle.close()
                    }
                }
            }
            try? fm.removeItem(at: url)
        } else {
            try? fm.removeItem(at: url)
        }
        unregister(url)
    }

    public func cleanAll() {
        lock.lock()
        let dirs = _directories
        _directories.removeAll()
        lock.unlock()
        for dir in dirs { clean(dir) }
    }
}

public struct WSKTemporaryWorkspace: Sendable {
    public let root: URL

    public init(prefix: String = "WSKWorkspace") throws {
        let base = FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        self.root = url
        WSKSecureCleanupManager.shared.register(url)
    }

    public func clean() {
        WSKSecureCleanupManager.shared.clean(root)
    }
}
