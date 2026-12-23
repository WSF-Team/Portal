import Foundation
import OSLog

/// A tolerant ZIP reader used as a fallback when the Minizip-based `Zip`
/// module fails on an archive. It reads the End Of Central Directory and
/// central directory directly, so it handles archives Minizip rejects
/// (data descriptors, prepended data, unusual flags) as long as entries use
/// stored or raw-deflate compression. Path-traversal entries are skipped.
enum TolerantZipExtractor {

	struct Entry {
		let name: String
		let method: UInt16
		let compressedSize: UInt64
		let localHeaderOffset: UInt64
		let isDirectory: Bool
	}

	enum ExtractError: Error, LocalizedError {
		case notAZip
		case unsupportedCompression(UInt16)
		case corruptEntry(String)

		var errorDescription: String? {
			switch self {
			case .notAZip:
				"The file is not a valid ZIP archive (missing end-of-central-directory record). It may be corrupted or not an IPA at all."
			case .unsupportedCompression(let method):
				"The archive uses an unsupported compression method (\(method)). Only stored and deflated entries can be extracted."
			case .corruptEntry(let name):
				"Could not extract \"\(name)\" from the archive."
			}
		}
	}

	/// Extracts `zipURL` into `destination`, which must already exist.
	/// Returns the number of files written.
	@discardableResult
	static func extract(zipAt zipURL: URL, to destination: URL) throws -> Int {
		let entries: [Entry]
		do {
			entries = try centralDirectoryEntries(of: zipURL)
		} catch {
			// No usable central directory (e.g. a truncated archive): recover
			// by walking local file headers sequentially. All entry data is
			// written before the central directory, so it is usually intact.
			LoggingManager.warning("[TolerantZip] central directory unusable (\(error)); scanning local headers", category: "Import")
			entries = try localScanEntries(of: zipURL)
		}
		let handle = try FileHandle(forReadingFrom: zipURL)
		defer { try? handle.close() }

		var written = 0
		for entry in entries {
			guard isSafePath(entry.name) else { continue }

			let outputURL = destination.appendingPathComponent(entry.name)
			if entry.isDirectory {
				try FileManager.default.createDirectory(
					at: outputURL, withIntermediateDirectories: true
				)
				continue
			}

			try FileManager.default.createDirectory(
				at: outputURL.deletingLastPathComponent(),
				withIntermediateDirectories: true
			)

			let dataStart = try localDataOffset(handle: handle, entry: entry)
			try handle.seek(toOffset: dataStart)

			switch entry.method {
			case 0:
				try copyStored(handle: handle, entry: entry, to: outputURL)
			case 8:
				try inflateDeflate(handle: handle, entry: entry, to: outputURL)
			default:
				throw ExtractError.unsupportedCompression(entry.method)
			}
			written += 1
		}
		return written
	}

	// MARK: - Central directory

	private static func centralDirectoryEntries(of url: URL) throws -> [Entry] {
		let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
		guard let size = attributes[.size] as? UInt64, size >= 22 else {
			throw ExtractError.notAZip
		}

		let handle = try FileHandle(forReadingFrom: url)
		defer { try? handle.close() }

		// EOCD record: signature 0x06054b50, 22 fixed bytes + comment.
		let tailSize = min(size, UInt64(22 + 0xFFFF))
		try handle.seek(toOffset: size - tailSize)
		let tail = try handle.read(upToCount: Int(tailSize)) ?? Data()
		guard tail.count >= 22 else { throw ExtractError.notAZip }

		var eocd = -1
		for i in stride(from: tail.count - 22, through: 0, by: -1) {
			if tail[i] == 0x50, tail[i + 1] == 0x4B,
			   tail[i + 2] == 0x05, tail[i + 3] == 0x06 {
				eocd = i
				break
			}
		}
		guard eocd >= 0 else { throw ExtractError.notAZip }

		func u16(_ o: Int) -> UInt16 {
			UInt16(tail[o]) | UInt16(tail[o + 1]) << 8
		}
		func u32(_ o: Int) -> UInt32 {
			UInt32(tail[o]) | UInt32(tail[o + 1]) << 8
				| UInt32(tail[o + 2]) << 16 | UInt32(tail[o + 3]) << 24
		}
		func u64(_ o: Int) -> UInt64 {
			UInt64(u32(o)) | UInt64(u32(o + 4)) << 32
		}

		var count = Int(u16(eocd + 10))
		var cdOffset = u64(eocd + 16)

		// Zip64 EOCD locator sits right before the EOCD record.
		if count == 0xFFFF || cdOffset == 0xFFFFFFFF {
			guard eocd >= 20,
			      tail[eocd - 20] == 0x50, tail[eocd - 19] == 0x4B,
			      tail[eocd - 18] == 0x06, tail[eocd - 17] == 0x07 else {
				throw ExtractError.notAZip
			}
			let zip64Offset = u64(eocd - 12)
			try handle.seek(toOffset: zip64Offset)
			guard let z64 = try handle.read(upToCount: 56), z64.count >= 56,
			      z64[0] == 0x50, z64[1] == 0x4B, z64[2] == 0x06, z64[3] == 0x06 else {
				throw ExtractError.notAZip
			}
			func z64u64(_ o: Int) -> UInt64 {
				(0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(z64[o + $1]) }
			}
			count = Int(z64u64(32))
			cdOffset = z64u64(48)
		}

		var entries: [Entry] = []
		entries.reserveCapacity(min(count, 1 << 20))

		for _ in 0..<count {
			try handle.seek(toOffset: cdOffset)
			guard let header = try handle.read(upToCount: 46), header.count == 46,
			      header[0] == 0x50, header[1] == 0x4B,
			      header[2] == 0x01, header[3] == 0x02 else {
				throw ExtractError.corruptEntry("(central directory)")
			}

			func h16(_ o: Int) -> UInt16 {
				UInt16(header[o]) | UInt16(header[o + 1]) << 8
			}
			func h32(_ o: Int) -> UInt32 {
				UInt32(header[o]) | UInt32(header[o + 1]) << 8
					| UInt32(header[o + 2]) << 16 | UInt32(header[o + 3]) << 24
			}

			let method = h16(10)
			var compressed = UInt64(h32(20))
			let nameLen = Int(h16(28))
			let extraLen = Int(h16(30))
			let commentLen = Int(h16(32))
			var localOffset = UInt64(h32(42))

			// Zip64 extra field (tag 0x0001) carries 64-bit sizes/offset when
			// the 32-bit fields above are saturated. Order: uncompressed,
			// compressed, offset, disk — each present only if its field is
			// 0xFFFFFFFF.
			if compressed == 0xFFFFFFFF || localOffset == 0xFFFFFFFF {
				try handle.seek(toOffset: cdOffset + 46 + UInt64(nameLen))
				if let extra = try handle.read(upToCount: extraLen), extra.count >= 4 {
					var e = 0
					while e + 4 <= extra.count {
						let tag = UInt16(extra[e]) | UInt16(extra[e + 1]) << 8
						let len = Int(UInt16(extra[e + 2]) | UInt16(extra[e + 3]) << 8)
						e += 4
						guard e + len <= extra.count else { break }
						if tag == 0x0001 {
							var p = e
							func next64() -> UInt64? {
								guard p + 8 <= e + len else { return nil }
								let v = (0..<8).reduce(UInt64(0)) {
									$0 << 8 | UInt64(extra[p + $1])
								}
								p += 8
								return v
							}
							// First field is uncompressed size — skip it if present.
							let hasUncompressed = UInt64(h32(24)) == 0xFFFFFFFF
							if hasUncompressed { _ = next64() }
							if compressed == 0xFFFFFFFF, let v = next64() { compressed = v }
							if localOffset == 0xFFFFFFFF, let v = next64() { localOffset = v }
						}
						e += len
					}
				}
			}

			try handle.seek(toOffset: cdOffset + 46)
			let nameData = try handle.read(upToCount: nameLen) ?? Data()
			guard var name = String(data: nameData, encoding: .utf8) else {
				throw ExtractError.corruptEntry("(filename encoding)")
			}
			let isDirectory = nameData.last == UInt8(ascii: "/")
			if name.hasSuffix("/") {
				name.removeLast()
			}

			cdOffset += 46 + UInt64(nameLen) + UInt64(extraLen) + UInt64(commentLen)

			entries.append(Entry(
				name: name,
				method: method,
				compressedSize: compressed,
				localHeaderOffset: localOffset,
				isDirectory: isDirectory
			))
		}

		return entries
	}

	// MARK: - Local header scan (truncated archives)

	/// Recovery path for archives whose central directory is missing or
	/// truncated: walks local file headers (`PK\x03\x04`) sequentially from
	/// the first one. Entries using data descriptors (flag bit 3) get their
	/// size from the distance to the next signature, which is best-effort.
	private static func localScanEntries(of url: URL) throws -> [Entry] {
		let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
		guard let size = attributes[.size] as? UInt64, size >= 30 else {
			throw ExtractError.notAZip
		}

		let handle = try FileHandle(forReadingFrom: url)
		defer { try? handle.close() }

		// Find the first local header, tolerating prepended data.
		let scanLimit = min(size, UInt64(4 << 20))
		try handle.seek(toOffset: 0)
		let head = try handle.read(upToCount: Int(scanLimit)) ?? Data()
		guard let first = head.range(of: Data([0x50, 0x4B, 0x03, 0x04])) else {
			throw ExtractError.notAZip
		}

		var entries: [Entry] = []
		var offset = UInt64(first.lowerBound)

		while offset + 30 <= size, entries.count < 1_000_000 {
			guard let header = try readAt(handle: handle, offset: offset, count: 30),
			      header.count == 30,
			      header[0] == 0x50, header[1] == 0x4B,
			      header[2] == 0x03, header[3] == 0x04 else {
				// Resynchronise on the next local header if one exists.
				guard let next = try nextLocalHeaderOffset(handle: handle, from: offset + 4, limit: size) else { break }
				offset = next
				continue
			}

			func r16(_ o: Int) -> UInt16 {
				UInt16(header[o]) | UInt16(header[o + 1]) << 8
			}
			func r32(_ o: Int) -> UInt32 {
				UInt32(header[o]) | UInt32(header[o + 1]) << 8
					| UInt32(header[o + 2]) << 16 | UInt32(header[o + 3]) << 24
			}

			let flags = r16(6)
			let method = r16(8)
			var compressed = UInt64(r32(18))
			let nameLen = Int(r16(26))
			let extraLen = Int(r16(28))
			let nameOffset = offset + 30
			let dataStart = nameOffset + UInt64(nameLen) + UInt64(extraLen)

			guard dataStart <= size,
			      let nameData = try readAt(handle: handle, offset: nameOffset, count: UInt64(nameLen)),
			      nameData.count == nameLen,
			      var name = String(data: nameData, encoding: .utf8) else { break }

			let isDirectory = nameData.last == UInt8(ascii: "/")
			if name.hasSuffix("/") { name.removeLast() }

			if flags & 0x08 != 0 || (method != 0 && compressed == 0 && !isDirectory) {
				// Sizes live in a trailing data descriptor; data runs to the
				// next ZIP signature. Deflate streams self-terminate, so an
				// over-estimate is harmless there.
				let next = try nextZipSignatureOffset(handle: handle, from: dataStart, limit: size)
				let end = next ?? size
				var dataEnd = end
				if end >= dataStart + 16,
				   let sig = try readAt(handle: handle, offset: end - 16, count: 16),
				   sig[0] == 0x50, sig[1] == 0x4B, sig[2] == 0x07, sig[3] == 0x08 {
					dataEnd = end - 16
				} else if method == 0, end >= dataStart + 12 {
					dataEnd = end - 12
				}
				compressed = dataEnd > dataStart ? dataEnd - dataStart : 0
			}

			entries.append(Entry(
				name: name,
				method: method,
				compressedSize: compressed,
				localHeaderOffset: offset,
				isDirectory: isDirectory
			))

			offset = dataStart + compressed
		}

		return entries
	}

	private static func readAt(handle: FileHandle, offset: UInt64, count: UInt64) throws -> Data? {
		try handle.seek(toOffset: offset)
		return try handle.read(upToCount: Int(count))
	}

	/// Offset of the next `PK\x03\x04` local header at or after `from`.
	private static func nextLocalHeaderOffset(handle: FileHandle, from start: UInt64, limit: UInt64) throws -> UInt64? {
		try nextSignatureOffset(handle: handle, from: start, limit: limit, signature: [0x50, 0x4B, 0x03, 0x04])
	}

	/// Offset of the next ZIP record signature (`PK\x03\x04`, `PK\x01\x02`
	/// or `PK\x05\x06`) at or after `from`.
	private static func nextZipSignatureOffset(handle: FileHandle, from start: UInt64, limit: UInt64) throws -> UInt64? {
		let signatures: [[UInt8]] = [
			[0x50, 0x4B, 0x03, 0x04], [0x50, 0x4B, 0x01, 0x02], [0x50, 0x4B, 0x05, 0x06],
		]
		var best: UInt64?
		for sig in signatures {
			if let off = try nextSignatureOffset(handle: handle, from: start, limit: limit, signature: sig),
			   best == nil || off < best! {
				best = off
			}
		}
		return best
	}

	private static func nextSignatureOffset(handle: FileHandle, from start: UInt64, limit: UInt64, signature: [UInt8]) throws -> UInt64? {
		let needle = Data(signature)
		var position = start
		while position + UInt64(signature.count) <= limit {
			let chunkSize = min(UInt64(1 << 20), limit - position)
			try handle.seek(toOffset: position)
			guard let chunk = try handle.read(upToCount: Int(chunkSize)), !chunk.isEmpty else { return nil }
			if let range = chunk.range(of: needle) {
				return position + UInt64(range.lowerBound)
			}
			// Keep overlap so a signature spanning the boundary is found.
			let overlap = UInt64(needle.count - 1)
			position += UInt64(chunk.count) > overlap ? UInt64(chunk.count) - overlap : UInt64(chunk.count)
		}
		return nil
	}

	private static func isSafePath(_ path: String) -> Bool {
		guard !path.isEmpty, !path.hasPrefix("/") else { return false }
		return !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
	}

	// MARK: - Entry data

	/// Offset of the entry's compressed data: local header + its name/extra.
	private static func localDataOffset(handle: FileHandle, entry: Entry) throws -> UInt64 {
		try handle.seek(toOffset: entry.localHeaderOffset)
		guard let header = try handle.read(upToCount: 30), header.count == 30,
		      header[0] == 0x50, header[1] == 0x4B,
		      header[2] == 0x03, header[3] == 0x04 else {
			throw ExtractError.corruptEntry(entry.name)
		}
		func h16(_ o: Int) -> UInt16 {
			UInt16(header[o]) | UInt16(header[o + 1]) << 8
		}
		return entry.localHeaderOffset + 30 + UInt64(h16(26)) + UInt64(h16(28))
	}

	private static func copyStored(handle: FileHandle, entry: Entry, to url: URL) throws {
		FileManager.default.createFile(atPath: url.path, contents: nil)
		guard let out = try? FileHandle(forWritingTo: url) else {
			throw ExtractError.corruptEntry(entry.name)
		}
		defer { try? out.close() }

		var remaining = entry.compressedSize
		while remaining > 0 {
			let want = Int(min(remaining, UInt64(1 << 20)))
			guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else {
				throw ExtractError.corruptEntry(entry.name)
			}
			try out.write(contentsOf: chunk)
			remaining -= UInt64(chunk.count)
		}
	}

	/// Inflates a raw-deflate (RFC 1951) entry. ZIP method 8 carries no zlib
	/// wrapper, so `inflateInit2` is used with `windowBits = -15`.
	private static func inflateDeflate(handle: FileHandle, entry: Entry, to url: URL) throws {
		FileManager.default.createFile(atPath: url.path, contents: nil)
		guard let out = try? FileHandle(forWritingTo: url) else {
			throw ExtractError.corruptEntry(entry.name)
		}
		defer { try? out.close() }

		var stream = z_stream()
		guard inflateInit2_(
			&stream, -15, zlibVersion(), Int32(MemoryLayout<z_stream>.size)
		) == Z_OK else {
			throw ExtractError.corruptEntry(entry.name)
		}
		defer { inflateEnd(&stream) }

		var remaining = entry.compressedSize
		var output = [UInt8](repeating: 0, count: 1 << 20)
		let inputCapacity = 1 << 20
		let outputCapacity = output.count
		var finished = false

		while remaining > 0 && !finished {
			let want = Int(min(remaining, UInt64(inputCapacity)))
			guard var chunk = try handle.read(upToCount: want), !chunk.isEmpty else {
				throw ExtractError.corruptEntry(entry.name)
			}
			remaining -= UInt64(chunk.count)
			let chunkCount = chunk.count

			try chunk.withUnsafeMutableBytes { srcRaw in
				guard var srcPtr = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
					return
				}
				var srcLeft = chunkCount

				while srcLeft > 0 && !finished {
					try output.withUnsafeMutableBytes { dstRaw in
						guard let dstBase = dstRaw.baseAddress else { return }
						stream.next_in = srcPtr
						stream.avail_in = uInt(srcLeft)
						stream.next_out = dstBase.assumingMemoryBound(to: UInt8.self)
						stream.avail_out = uInt(outputCapacity)

						let status = inflate(&stream, Z_NO_FLUSH)
						let produced = outputCapacity - Int(stream.avail_out)
						let consumed = srcLeft - Int(stream.avail_in)
						if produced > 0 {
							try out.write(contentsOf: Data(bytes: dstBase, count: produced))
						}
						srcPtr = srcPtr.advanced(by: consumed)
						srcLeft = Int(stream.avail_in)

						if status == Z_STREAM_END {
							finished = true
						} else if status != Z_OK && status != Z_BUF_ERROR {
							throw ExtractError.corruptEntry(entry.name)
						} else if produced == 0 && consumed == 0 {
							throw ExtractError.corruptEntry(entry.name)
						}
					}
				}
			}
		}

		guard finished || entry.compressedSize == 0 else {
			throw ExtractError.corruptEntry(entry.name)
		}
	}
}
