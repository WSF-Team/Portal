import Foundation
import Compression
import WSKNativeCore

// MARK: - ZIP archive model

public struct WSKZipEntry: Sendable, Equatable {
    public let path: String
    public let compressionMethod: UInt16
    public let crc32: UInt32
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let localHeaderOffset: UInt64
    public let externalAttributes: UInt32
    public let isSymlink: Bool
    public let isDirectory: Bool
}

public enum WSKArchiveError: Error {
    case invalid
}

// MARK: - Streaming deflate / inflate helpers

enum WSKZlib {
    static func inflate(_ data: Data, expectedSize: Int? = nil) throws -> Data {
        if data.isEmpty { return Data() }
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }
        guard compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw WSKError(.invalidArchive, "Could not start the deflate decoder.")
        }
        defer { compression_stream_destroy(streamPtr) }

        var output = Data()
        let chunkSize = 256 * 1024
        let outBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { outBuffer.deallocate() }

        try data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var status = COMPRESSION_STATUS_OK
            streamPtr.pointee.src_ptr = base
            streamPtr.pointee.src_size = data.count
            repeat {
                streamPtr.pointee.dst_ptr = outBuffer
                streamPtr.pointee.dst_size = chunkSize
                status = compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - streamPtr.pointee.dst_size
                if produced > 0 { output.append(outBuffer, count: produced) }
                if let expectedSize, output.count > expectedSize + 1 {
                    throw WSKError(.invalidArchive, "Compressed member expands past its declared size.")
                }
                if status == COMPRESSION_STATUS_ERROR {
                    throw WSKError(.invalidArchive, "Archive member has invalid deflate data.")
                }
            } while status == COMPRESSION_STATUS_OK
        }
        return output
    }

    static func deflate(_ data: Data) throws -> Data {
        if data.isEmpty { return Data() }
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPtr.deallocate() }
        guard compression_stream_init(streamPtr, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw WSKError(.invalidArchive, "Could not start the deflate encoder.")
        }
        defer { compression_stream_destroy(streamPtr) }

        var output = Data()
        let chunkSize = 256 * 1024
        let outBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { outBuffer.deallocate() }

        try data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            streamPtr.pointee.src_ptr = base
            streamPtr.pointee.src_size = data.count
            while true {
                streamPtr.pointee.dst_ptr = outBuffer
                streamPtr.pointee.dst_size = chunkSize
                let status = compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - streamPtr.pointee.dst_size
                if produced > 0 { output.append(outBuffer, count: produced) }
                if status == COMPRESSION_STATUS_END { break }
                if status == COMPRESSION_STATUS_ERROR {
                    throw WSKError(.invalidArchive, "Deflate encoding failed.")
                }
                if produced == 0 && streamPtr.pointee.src_size == 0 { break }
            }
        }
        return output
    }
}

// MARK: - Archive reader

public final class WSKArchiveReader {
    public let url: URL
    private let data: Data
    private let entries: [WSKZipEntry]

    public init(url: URL) throws {
        self.url = url
        let size = WSKFile.fileSize(url)
        guard size > 0 else {
            throw WSKError(.invalidArchive, "The archive is empty.", diagnosticDetail: url.lastPathComponent)
        }
        guard size <= 8 * 1024 * 1024 * 1024 else {
            throw WSKError(.invalidArchive, "The archive is too large to process.", diagnosticDetail: "\(size) bytes")
        }
        self.data = try Data(contentsOf: url, options: [.mappedIfSafe])
        self.entries = try WSKArchiveReader.parseCentralDirectory(data)
    }

    public var allEntries: [WSKZipEntry] { entries }

    public static func parseCentralDirectory(_ data: Data) throws -> [WSKZipEntry] {
        guard data.count >= 22 else {
            throw WSKError(.invalidArchive, "The file is too small to be a ZIP archive.")
        }
        // Find End Of Central Directory (last 64 KiB).
        let searchStart = max(0, data.count - 65_557)
        var eocdOffset: Int?
        var cursor = data.count - 22
        while cursor >= searchStart {
            if let sig = WSKByteOrder.readLE32(data, cursor), sig == 0x0605_4b50 {
                eocdOffset = cursor
                break
            }
            cursor -= 1
        }
        guard let eocd = eocdOffset else {
            throw WSKError(.invalidArchive, "The file is not a ZIP archive (no central directory).")
        }
        let totalEntries = Int(UInt16(WSKByteOrder.readLE32(data, eocd + 10)! & 0xFFFF))
        let cdSize = Int(WSKByteOrder.readLE32(data, eocd + 12) ?? 0)
        let cdOffset = Int(WSKByteOrder.readLE32(data, eocd + 16) ?? 0)
        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= data.count, totalEntries <= 200_000 else {
            throw WSKError(.invalidArchive, "ZIP central directory is invalid.")
        }
        var entries: [WSKZipEntry] = []
        var p = cdOffset
        for _ in 0..<totalEntries {
            guard p + 46 <= data.count else {
                throw WSKError(.invalidArchive, "ZIP central directory is truncated.")
            }
            guard let sig = WSKByteOrder.readLE32(data, p), sig == 0x0201_4b50 else {
                throw WSKError(.invalidArchive, "ZIP central directory entry is malformed.")
            }
            let method = UInt16(WSKByteOrder.readLE32(data, p + 10)! & 0xFFFF)
            let crc = WSKByteOrder.readLE32(data, p + 16) ?? 0
            let compressed = UInt64(WSKByteOrder.readLE32(data, p + 20) ?? 0)
            let uncompressed = UInt64(WSKByteOrder.readLE32(data, p + 24) ?? 0)
            let nameLen = Int(UInt16(WSKByteOrder.readLE32(data, p + 28)! & 0xFFFF))
            let extraLen = Int(UInt16(WSKByteOrder.readLE32(data, p + 30)! & 0xFFFF))
            let commentLen = Int(UInt16(WSKByteOrder.readLE32(data, p + 32)! & 0xFFFF))
            let external = WSKByteOrder.readLE32(data, p + 38) ?? 0
            let localOffset = UInt64(WSKByteOrder.readLE32(data, p + 42) ?? 0)
            guard p + 46 + nameLen + extraLen + commentLen <= data.count else {
                throw WSKError(.invalidArchive, "ZIP entry name exceeds archive size.")
            }
            let nameData = data.subdata(in: (p + 46)..<(p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            let unixMode = (external >> 16) & 0xFFFF
            let isSymlink = (unixMode & 0xF000) == 0xA000
            let isDirectory = name.hasSuffix("/") || (unixMode & 0xF000) == 0x4000
            entries.append(WSKZipEntry(
                path: name,
                compressionMethod: method,
                crc32: crc,
                compressedSize: compressed,
                uncompressedSize: uncompressed,
                localHeaderOffset: localOffset,
                externalAttributes: external,
                isSymlink: isSymlink,
                isDirectory: isDirectory
            ))
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }
}

