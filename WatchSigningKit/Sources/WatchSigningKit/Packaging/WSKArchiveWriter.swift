import Foundation
import Compression
import WSKNativeCore

// MARK: - Archive writer (IPA export)

public enum WSKArchiveWriter {
    private struct FileRecord {
        let archivePath: String
        let source: URL
        let method: UInt16
        let crc: UInt32
        let compressed: Data
        let uncompressedSize: UInt64
        let mode: UInt32
    }

    /// Writes a ZIP archive containing `rootDirectory`'s contents under the
    /// given archive prefix (for example "Payload/App.app").
    public static func write(
        rootDirectory: URL,
        archivePrefix: String,
        to destination: URL,
        progress: ((Double) -> Void)? = nil
    ) throws -> Int {
        let fm = FileManager.default
        let root = rootDirectory.standardizedFileURL
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: []) else {
            throw WSKError(.invalidApplicationStructure, "Cannot enumerate the package directory.")
        }
        var files: [(URL, String)] = []
        while let item = enumerator.nextObject() as? URL {
            let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                throw WSKError(.invalidApplicationStructure, "The package contains a symbolic link, which is not supported for export.", diagnosticDetail: item.lastPathComponent)
            }
            guard values?.isRegularFile == true else { continue }
            let full = item.standardizedFileURL.path
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            guard full.hasPrefix(prefix) else { continue }
            let relative = String(full.dropFirst(prefix.count))
            files.append((item, "\(archivePrefix)/\(relative)"))
        }
        files.sort { $0.1 < $1.1 }

        var records: [FileRecord] = []
        let total = max(1, files.count)
        for (index, pair) in files.enumerated() {
            try Task.checkCancellation()
            let data = try Data(contentsOf: pair.0, options: [.mappedIfSafe])
            let crc = WSKHash.crc32(data)
            var method: UInt16 = 0
            var compressed = data
            // Store already-compressed formats and tiny files; deflate others.
            let ext = pair.0.pathExtension.lowercased()
            let storeOnly: Set<String> = ["png", "jpg", "jpeg", "heic", "mp3", "mp4", "car", "zip", "ipa"]
            if data.count > 512 && !storeOnly.contains(ext) {
                if let deflated = try? WSKZlib.deflate(data), deflated.count < data.count {
                    method = 8
                    compressed = deflated
                }
            }
            let fileAttrs = try? fm.attributesOfItem(atPath: pair.0.path)
            let attrs = (fileAttrs?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o644
            records.append(FileRecord(
                archivePath: pair.1,
                source: pair.0,
                method: method,
                crc: crc,
                compressed: compressed,
                uncompressedSize: UInt64(data.count),
                mode: UInt32(attrs)
            ))
            progress?(Double(index + 1) / Double(total))
        }

        var output = Data()
        var central = Data()
        var offset: UInt64 = 0
        let (dosTime, dosDate) = _dosDateTime(Date())
        for record in records {
            let nameData = Data(record.archivePath.utf8)
            let localOffset = offset
            var local = Data()
            local.appendLE32(0x0403_4b50)
            local.appendLE16(20)
            local.appendLE16(0x0800)
            local.appendLE16(record.method)
            local.appendLE16(dosTime)
            local.appendLE16(dosDate)
            local.appendLE32(record.crc)
            local.appendLE32(UInt32(record.compressed.count))
            local.appendLE32(UInt32(record.uncompressedSize))
            local.appendLE16(UInt16(nameData.count))
            local.appendLE16(0)
            local.append(nameData)
            output.append(local)
            output.append(record.compressed)
            offset += UInt64(local.count) + UInt64(record.compressed.count)

            central.appendLE32(0x0201_4b50)
            central.appendLE16((3 << 8) | 20) // made by: UNIX
            central.appendLE16(20)
            central.appendLE16(0x0800)
            central.appendLE16(record.method)
            central.appendLE16(dosTime)
            central.appendLE16(dosDate)
            central.appendLE32(record.crc)
            central.appendLE32(UInt32(record.compressed.count))
            central.appendLE32(UInt32(record.uncompressedSize))
            central.appendLE16(UInt16(nameData.count))
            central.appendLE16(0)
            central.appendLE16(0)
            central.appendLE16(0)
            central.appendLE16(0)
            central.appendLE32((record.mode & 0xFFFF) << 16)
            central.appendLE32(UInt32(localOffset))
            central.append(nameData)
        }
        let centralOffset = offset
        output.append(central)
        offset += UInt64(central.count)

        var eocd = Data()
        eocd.appendLE32(0x0605_4b50)
        eocd.appendLE16(0)
        eocd.appendLE16(0)
        eocd.appendLE16(UInt16(records.count))
        eocd.appendLE16(UInt16(records.count))
        eocd.appendLE32(UInt32(central.count))
        eocd.appendLE32(UInt32(centralOffset))
        eocd.appendLE16(0)
        output.append(eocd)

        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try output.write(to: destination, options: .atomic)
        progress?(1.0)
        return records.count
    }

    private static func _dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(0, min(127, (c.year ?? 1980) - 1980))
        let dosDate = UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        let dosTime = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | ((c.second ?? 0) / 2))
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
