import Foundation
import Compression
import WSKNativeCore

// MARK: - Archive validator

public enum WSKArchiveValidator {
    public struct Report: Sendable, Equatable {
        public let entryCount: Int
        public let totalUncompressed: UInt64
        public let hasSymlinks: Bool
        public let hasWatchApp: Bool
        public let paths: [String]
    }

    public static func validate(url: URL) throws -> Report {
        let reader = try WSKArchiveReader(url: url)
        let entries = reader.allEntries
        guard !entries.isEmpty else {
            throw WSKError(.invalidArchive, "The archive contains no files.")
        }
        var total: UInt64 = 0
        var symlinks = false
        var paths: [String] = []
        var seen = Set<String>()
        for entry in entries {
            let safe = try WSKSafePath.validateRelative(entry.path)
            if entry.isDirectory { continue }
            guard !seen.contains(safe) else {
                throw WSKError(.invalidArchive, "The archive contains duplicate paths.", diagnosticDetail: safe)
            }
            seen.insert(safe)
            if entry.isSymlink {
                symlinks = true
                throw WSKError(.invalidArchive, "The archive contains symbolic links, which are not accepted.", diagnosticDetail: safe)
            }
            guard entry.uncompressedSize <= 1024 * 1024 * 1024 else {
                throw WSKError(.invalidArchive, "The archive contains an oversized member.", diagnosticDetail: safe)
            }
            let (next, overflow) = total.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, next <= 8 * 1024 * 1024 * 1024 else {
                throw WSKError(.invalidArchive, "The archive expands to an unsafe size.")
            }
            total = next
            paths.append(safe)
        }
        let hasWatch = paths.contains { path in
            let lower = path.lowercased()
            guard lower.hasSuffix(".app/info.plist") else { return false }
            return lower.contains("/watch/") || lower.contains("/watch.app/")
                || lower.contains("/watchkitapp.app/") || lower.hasPrefix("payload/watch.app/")
        }
        return Report(
            entryCount: entries.count,
            totalUncompressed: total,
            hasSymlinks: symlinks,
            hasWatchApp: hasWatch,
            paths: paths.sorted()
        )
    }
}

// MARK: - Extractor

public final class WSKArchiveExtractor {
    public init() {}

    public func extract(archive: URL, into destination: URL) throws -> [String] {
        let reader = try WSKArchiveReader(url: archive)
        let entries = reader.allEntries
        let root = destination.standardizedFileURL
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        var total: UInt64 = 0
        var written: [String] = []
        for entry in entries {
            let relative = try WSKSafePath.validateRelative(entry.path)
            let target = try WSKSafePath.resolve(relative, inside: root)
            if entry.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            guard !entry.isSymlink else {
                throw WSKError(.invalidArchive, "The archive contains symbolic links.", diagnosticDetail: entry.path)
            }
            guard entry.uncompressedSize <= 512 * 1024 * 1024 else {
                throw WSKError(.invalidArchive, "The archive contains an oversized member.", diagnosticDetail: entry.path)
            }
            let (next, overflow) = total.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, next <= 8 * 1024 * 1024 * 1024 else {
                throw WSKError(.invalidArchive, "The archive expands to an unsafe size.")
            }
            total = next
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Use the reader's CRC/size-checked member extraction.
            let data = try _extractMember(reader: reader, entry: entry)
            try data.write(to: target, options: .atomic)
            // Preserve executable bit for files that had one in the archive.
            let unixMode = (entry.externalAttributes >> 16) & 0o777
            if unixMode != 0 {
                try? fm.setAttributes([.posixPermissions: NSNumber(value: unixMode)], ofItemAtPath: target.path)
            }
            written.append(relative)
        }
        // Older archives may omit the POSIX mode. Ensure bundle executables are
        // executable when they look like Mach-O binaries.
        _ = try? _ensureExecutableBits(root: root)
        try WSKSafePath.rejectEscapingSymlinks(in: root)
        return written
    }

    private func _extractMember(reader: WSKArchiveReader, entry: WSKZipEntry) throws -> Data {
        let offset = Int(entry.localHeaderOffset)
        let data = try Data(contentsOf: reader.url, options: [.mappedIfSafe])
        guard offset >= 0, offset + 30 <= data.count else {
            throw WSKError(.invalidArchive, "Archive member has an invalid offset.", diagnosticDetail: entry.path)
        }
        guard let sig = WSKByteOrder.readLE32(data, offset), sig == 0x0403_4b50 else {
            throw WSKError(.invalidArchive, "Archive member has an invalid local header.", diagnosticDetail: entry.path)
        }
        let nameLen = Int(UInt16(WSKByteOrder.readLE32(data, offset + 26)! & 0x7FFF))
        let extraLen = Int(UInt16(WSKByteOrder.readLE32(data, offset + 28)! & 0x7FFF))
        let dataStart = offset + 30 + nameLen + extraLen
        let compressedSize = Int(entry.compressedSize)
        guard dataStart >= 0, compressedSize >= 0, dataStart + compressedSize <= data.count else {
            throw WSKError(.invalidArchive, "Archive member data exceeds archive size.", diagnosticDetail: entry.path)
        }
        let compressed = data.subdata(in: dataStart..<(dataStart + compressedSize))
        let raw: Data
        switch entry.compressionMethod {
        case 0: raw = compressed
        case 8: raw = try WSKZlib.inflate(compressed, expectedSize: Int(entry.uncompressedSize))
        default:
            throw WSKError(.invalidArchive, "Archive member uses an unsupported compression method.", diagnosticDetail: entry.path)
        }
        guard UInt64(raw.count) == entry.uncompressedSize else {
            throw WSKError(.invalidArchive, "Archive member size does not match the central directory.", diagnosticDetail: entry.path)
        }
        guard WSKHash.crc32(raw) == entry.crc32 else {
            throw WSKError(.invalidArchive, "Archive member failed its CRC check.", diagnosticDetail: entry.path)
        }
        return raw
    }

    private func _ensureExecutableBits(root: URL) throws -> Int {
        let fm = FileManager.default
        var changed = 0
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: []) else { return 0 }
        let magics: Set<[UInt8]> = [
            [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE],
            [0xCA, 0xFE, 0xBA, 0xBE], [0xCA, 0xFE, 0xBA, 0xBF]
        ]
        while let item = enumerator.nextObject() as? URL {
            guard (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            guard let handle = try? FileHandle(forReadingFrom: item) else { continue }
            let header = (try? handle.read(upToCount: 4)) ?? Data()
            try? handle.close()
            let bytes = Array(header)
            if magics.contains(bytes) {
                let attrs = try? fm.attributesOfItem(atPath: item.path)
                let perms = (attrs?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o644
                let newPerms = perms | 0o111
                if newPerms != perms {
                    try? fm.setAttributes([.posixPermissions: NSNumber(value: newPerms)], ofItemAtPath: item.path)
                    changed += 1
                }
            }
        }
        return changed
    }
}

