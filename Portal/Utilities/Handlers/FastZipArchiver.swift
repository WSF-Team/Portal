import Foundation

/// Builds an IPA archive quickly.
///
/// The old path used the Zip package with `.BestCompression` (deflate level 9),
/// which is several times slower than needed for large app bundles. This
/// archiver uses raw deflate at `Z_BEST_SPEED` (level 1), compresses several
/// files in parallel on separate cores, and stores already-compressed media
/// without trying to deflate it again.
enum FastZipArchiver {

	enum ArchiveError: Error, LocalizedError {
		case cannotCreateFile(String)
		case compressionFailed(String)
		case readFailed(String)

		var errorDescription: String? {
			switch self {
			case .cannotCreateFile(let name): "Could not create archive file for \(name)."
			case .compressionFailed(let name): "Could not compress \(name)."
			case .readFailed(let name): "Could not read \(name)."
			}
		}
	}

	private struct Entry {
		let archivePath: String
		let sourceURL: URL
		let method: UInt16
		let crc: UInt32
		let compressedSize: UInt64
		let uncompressedSize: UInt64
		let tempURL: URL?
	}

	/// Extensions that are already compressed. Storing them is much faster and
	/// saves the CPU work for files where deflate gives little benefit.
	private static let storedExtensions: Set<String> = [
		"png", "jpg", "jpeg", "heic", "heif", "webp", "gif",
		"mp3", "mp4", "m4a", "m4v", "mov", "aac", "zip", "ipa", "car"
	]

	/// Archives the `Payload` directory inside `payloadURL`'s parent into `destination`.
	@discardableResult
	static func archive(
		payloadURL: URL,
		to destination: URL,
		workDirectory: URL,
		progress: ((Double) -> Void)? = nil
	) async throws -> Int {
		let fm = FileManager.default
		try fm.createDirectory(at: workDirectory, withIntermediateDirectories: true)

		// Collect regular files under Payload/.
		let resolvedRoot = payloadURL.standardizedFileURL.resolvingSymlinksInPath()
		var sources: [(url: URL, archivePath: String)] = []
		if let enumerator = fm.enumerator(
			at: payloadURL,
			includingPropertiesForKeys: [.isRegularFileKey],
			options: []
		) {
			let prefix = resolvedRoot.path.hasSuffix("/")
				? resolvedRoot.path
				: resolvedRoot.path + "/"
			while let object = enumerator.nextObject() {
				guard let fileURL = object as? URL else { continue }
				let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
				guard values?.isRegularFile == true else { continue }
				let path = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
				guard path.hasPrefix(prefix) else { continue }
				let relative = String(path.dropFirst(prefix.count))
				sources.append((fileURL, "Payload/" + relative))
			}
		}
		sources.sort { $0.archivePath < $1.archivePath }

		let tempDirectory = workDirectory.appendingPathComponent(
			"PortalZip_\(UUID().uuidString)", isDirectory: true
		)
		try fm.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
		defer { try? fm.removeItem(at: tempDirectory) }

		// Compress entries in parallel, bounded by a small worker pool.
		var entries = [Entry?](repeating: nil, count: sources.count)
		let maxConcurrent = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount))

		try await withThrowingTaskGroup(of: (Int, Entry).self) { group in
			var nextIndex = 0

			func addTask(_ index: Int) {
				let source = sources[index]
				let extensionName = source.url.pathExtension.lowercased()
				let useStore = storedExtensions.contains(extensionName)
				let tempFile = tempDirectory.appendingPathComponent("\(index).deflate")
				group.addTask {
					let entry = try compress(
						sourceURL: source.url,
						archivePath: source.archivePath,
						tempURL: useStore ? nil : tempFile
					)
					return (index, entry)
				}
			}

			while nextIndex < min(maxConcurrent, sources.count) {
				addTask(nextIndex)
				nextIndex += 1
			}

			while let (index, entry) = try await group.next() {
				entries[index] = entry
				if nextIndex < sources.count {
					addTask(nextIndex)
					nextIndex += 1
				}
			}
		}

		let resolved = entries.compactMap { $0 }
		let totalBytes = max(1, resolved.reduce(UInt64(0)) { $0 + $1.uncompressedSize })

		// Assemble the ZIP in a single sequential pass.
		try fm.createDirectory(
			at: destination.deletingLastPathComponent(),
			withIntermediateDirectories: true
		)
		try? fm.removeItem(at: destination)
		guard fm.createFile(atPath: destination.path, contents: nil) else {
			throw ArchiveError.cannotCreateFile(destination.lastPathComponent)
		}
		let output = try FileHandle(forWritingTo: destination)
		defer { try? output.close() }

		let (dosDate, dosTime) = dosDateTime(for: Date())
		var centralDirectory = Data()
		var offset: UInt64 = 0
		var processed: UInt64 = 0

		for entry in resolved {
			let nameData = Data(entry.archivePath.utf8)
			let localOffset = offset

			var header = Data()
			header.appendLE32(0x0403_4b50)
			header.appendLE16(20)
			header.appendLE16(0x0800)
			header.appendLE16(entry.method)
			header.appendLE16(dosTime)
			header.appendLE16(dosDate)
			header.appendLE32(entry.crc)
			header.appendLE32(UInt32(entry.compressedSize))
			header.appendLE32(UInt32(entry.uncompressedSize))
			header.appendLE16(UInt16(nameData.count))
			header.appendLE16(0)
			header.append(nameData)

			try output.write(contentsOf: header)
			offset += UInt64(header.count)

			if let tempURL = entry.tempURL {
				try copyFile(from: tempURL, to: output)
			} else {
				try copyFile(from: entry.sourceURL, to: output)
			}
			offset += entry.compressedSize
			processed += entry.uncompressedSize

			centralDirectory.appendLE32(0x0201_4b50)
			centralDirectory.appendLE16(20)
			centralDirectory.appendLE16(20)
			centralDirectory.appendLE16(0x0800)
			centralDirectory.appendLE16(entry.method)
			centralDirectory.appendLE16(dosTime)
			centralDirectory.appendLE16(dosDate)
			centralDirectory.appendLE32(entry.crc)
			centralDirectory.appendLE32(UInt32(entry.compressedSize))
			centralDirectory.appendLE32(UInt32(entry.uncompressedSize))
			centralDirectory.appendLE16(UInt16(nameData.count))
			centralDirectory.appendLE16(0)
			centralDirectory.appendLE16(0)
			centralDirectory.appendLE16(0)
			centralDirectory.appendLE16(0)
			centralDirectory.appendLE32(0)
			centralDirectory.appendLE32(UInt32(localOffset))
			centralDirectory.append(nameData)

			progress?(Double(processed) / Double(totalBytes))
		}

		let centralOffset = offset
		try output.write(contentsOf: centralDirectory)
		offset += UInt64(centralDirectory.count)

		var eocd = Data()
		eocd.appendLE32(0x0605_4b50)
		eocd.appendLE16(0)
		eocd.appendLE16(0)
		eocd.appendLE16(UInt16(resolved.count))
		eocd.appendLE16(UInt16(resolved.count))
		eocd.appendLE32(UInt32(centralDirectory.count))
		eocd.appendLE32(UInt32(centralOffset))
		eocd.appendLE16(0)
		try output.write(contentsOf: eocd)

		progress?(1.0)
		return resolved.count
	}

	// MARK: - Per-file work

	private static func compress(
		sourceURL: URL,
		archivePath: String,
		tempURL: URL?
	) throws -> Entry {
		let name = sourceURL.lastPathComponent

		guard let input = try? FileHandle(forReadingFrom: sourceURL) else {
			throw ArchiveError.readFailed(name)
		}
		defer { try? input.close() }

		var crc = uLong(crc32(0, nil, 0))
		var uncompressedSize: UInt64 = 0

		// Stored entry: only compute the CRC and size.
		guard let tempURL else {
			while true {
				let chunk = try input.read(upToCount: 262_144) ?? Data()
				if chunk.isEmpty { break }
				uncompressedSize += UInt64(chunk.count)
				chunk.withUnsafeBytes { raw in
					if let base = raw.bindMemory(to: Bytef.self).baseAddress {
						crc = crc32(crc, base, uInt(chunk.count))
					}
				}
			}
			return Entry(
				archivePath: archivePath,
				sourceURL: sourceURL,
				method: 0,
				crc: UInt32(crc),
				compressedSize: uncompressedSize,
				uncompressedSize: uncompressedSize,
				tempURL: nil
			)
		}

		// Deflated entry: raw deflate (windowBits = -15) at level 1.
		FileManager.default.createFile(atPath: tempURL.path, contents: nil)
		guard let compressedOutput = try? FileHandle(forWritingTo: tempURL) else {
			throw ArchiveError.cannotCreateFile(name)
		}
		defer { try? compressedOutput.close() }

		var stream = z_stream()
		let initResult = deflateInit2_(
			&stream,
			Z_BEST_SPEED,
			Z_DEFLATED,
			-MAX_WBITS,
			8,
			Z_DEFAULT_STRATEGY,
			ZLIB_VERSION,
			Int32(MemoryLayout<z_stream>.size)
		)
		guard initResult == Z_OK else {
			throw ArchiveError.compressionFailed(name)
		}
		defer { deflateEnd(&stream) }

		let bufferSize = 262_144
		var outputBuffer = [UInt8](repeating: 0, count: bufferSize)
		var compressedSize: UInt64 = 0

		while true {
			var chunk = try input.read(upToCount: bufferSize) ?? Data()
			if chunk.isEmpty { break }
			let chunkCount = chunk.count
			uncompressedSize += UInt64(chunkCount)
			try chunk.withUnsafeMutableBytes { raw in
				guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
				crc = crc32(crc, base, uInt(chunkCount))
				stream.next_in = base
				stream.avail_in = uInt(chunkCount)
				while stream.avail_in > 0 {
					try outputBuffer.withUnsafeMutableBytes { outRaw in
						guard let outBase = outRaw.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
						stream.next_out = outBase
						stream.avail_out = uInt(bufferSize)
						let status = deflate(&stream, Z_NO_FLUSH)
						let produced = bufferSize - Int(stream.avail_out)
						if produced > 0 {
							try compressedOutput.write(contentsOf: Data(bytes: outBase, count: produced))
						}
						compressedSize += UInt64(produced)
						if status != Z_OK && status != Z_BUF_ERROR {
							throw ArchiveError.compressionFailed(name)
						}
					}
				}
			}
		}

		// Finish the stream.
		while true {
			var produced = 0
			var status: Int32 = Z_OK
			try outputBuffer.withUnsafeMutableBytes { raw in
				guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
				stream.next_out = base
				stream.avail_out = uInt(bufferSize)
				status = deflate(&stream, Z_FINISH)
				produced = bufferSize - Int(stream.avail_out)
				if produced > 0 {
					try compressedOutput.write(contentsOf: Data(bytes: base, count: produced))
				}
			}
			compressedSize += UInt64(produced)
			if status == Z_STREAM_END { break }
			if status != Z_OK && status != Z_BUF_ERROR {
				throw ArchiveError.compressionFailed(name)
			}
			if produced == 0 { break }
		}
		return Entry(
			archivePath: archivePath,
			sourceURL: sourceURL,
			method: 8,
			crc: UInt32(crc),
			compressedSize: compressedSize,
			uncompressedSize: uncompressedSize,
			tempURL: tempURL
		)
	}

	private static func copyFile(from source: URL, to output: FileHandle) throws {
		guard let input = try? FileHandle(forReadingFrom: source) else {
			throw ArchiveError.readFailed(source.lastPathComponent)
		}
		defer { try? input.close() }
		while true {
			let chunk = try input.read(upToCount: 1_048_576) ?? Data()
			if chunk.isEmpty { break }
			try output.write(contentsOf: chunk)
		}
	}

	private static func dosDateTime(for date: Date) -> (date: UInt16, time: UInt16) {
		let calendar = Calendar(identifier: .gregorian)
		let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
		let year = max(0, min(127, (c.year ?? 1980) - 1980))
		let dosDate = UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
		let dosTime = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | ((c.second ?? 0) / 2))
		return (dosDate, dosTime)
	}
}

private extension Data {
	mutating func appendLE16(_ value: UInt16) {
		var v = value.littleEndian
		Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
	}
	mutating func appendLE32(_ value: UInt32) {
		var v = value.littleEndian
		Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
	}
}
