import Foundation
import Security
import USKNativeCore

// MARK: - Constants

public enum USKCodeSignatureConstants {
    public static let magicEmbeddedSignature: UInt32 = 0xFADE0CC0
    public static let magicCodeDirectory: UInt32 = 0xFADE0C02
    public static let magicRequirements: UInt32 = 0xFADE0C01
    public static let magicEntitlements: UInt32 = 0xFADE7171

    public static let slotCodeDirectory: UInt32 = 0
    public static let slotRequirements: UInt32 = 2
    public static let slotEntitlements: UInt32 = 5
    public static let slotSignature: UInt32 = 0x10000

    public static let adHocFlag: UInt32 = 0x00000002
    public static let singlePageFlag: UInt32 = 0x00020000

    public static let pageSizeLog2: UInt8 = 12
    public static let pageSize: Int = 4096
    public static let hashSize: Int = 32
    public static let hashTypeSHA256: UInt8 = 2

    public static let lcCodeSignature: UInt32 = 0x1D
    public static let lcSegment64: UInt32 = 0x19
    public static let lcSegment32: UInt32 = 0x01
}

// MARK: - Signature embedder / writer

public struct USKSignatureOptions: Sendable {
    public var identifier: String
    public var teamIdentifier: String?
    public var flags: UInt32
    public var entitlementsXML: Data?
    public var infoPlistHash: Data?
    public var resourceDirectoryHash: Data?
    public var signer: USKCMSSigner?

    public init(
        identifier: String,
        teamIdentifier: String? = nil,
        flags: UInt32 = 0,
        entitlementsXML: Data? = nil,
        infoPlistHash: Data? = nil,
        resourceDirectoryHash: Data? = nil,
        signer: USKCMSSigner? = nil
    ) {
        self.identifier = identifier
        self.teamIdentifier = teamIdentifier
        self.flags = flags
        self.entitlementsXML = entitlementsXML
        self.infoPlistHash = infoPlistHash
        self.resourceDirectoryHash = resourceDirectoryHash
        self.signer = signer
    }
}

public final class USKCMSSigner: @unchecked Sendable {
    public let identity: USKCertificateIdentity
    public init(identity: USKCertificateIdentity) { self.identity = identity }
}

public enum USKCodeSignatureWriter {
    struct LC {
        let cmd: UInt32
        let offset: Int
        let size: Int
    }

    /// Re-signs every slice of the Mach-O file at `url` and writes the result.
    public static func sign(fileAt url: URL, options: USKSignatureOptions) throws -> USKSignatureInfo {
        let original = try Data(contentsOf: url)
        let file = try USKMachOParser.parse(data: original, url: url)
        let fm = FileManager.default

        if file.isFat {
            var slicesOut: [Data] = []
            for slice in file.slices {
                let sliceData = original.subdata(in: slice.sliceOffset..<(slice.sliceOffset + slice.sliceSize))
                let signed = try embedThin(sliceData: sliceData, options: options)
                slicesOut.append(signed)
            }
            // Rebuild a 32-bit fat container. Every slice is 16-byte aligned.
            var fat = Data()
            fat.appendBE32(0xCAFEBABE)
            fat.appendBE32(UInt32(slicesOut.count))
            let headerSize = 8 + 20 * slicesOut.count
            var cursor = align(headerSize, 0x4000)
            var entries = Data()
            var payload = Data()
            for (index, slice) in slicesOut.enumerated() {
                let source = file.slices[index]
                entries.appendBE32(source.cpuType)
                entries.appendBE32(source.cpuSubtype)
                entries.appendBE32(UInt32(cursor))
                entries.appendBE32(UInt32(slice.count))
                entries.appendBE32(UInt32(14)) // 2^14 alignment
                let pad = cursor - (headerSize + payload.count)
                if pad > 0 { payload.append(Data(count: pad)) }
                payload.append(slice)
                cursor += slice.count
                cursor = align(cursor, 0x4000)
            }
            fat.append(entries)
            // `payload` already starts with the pad from headerSize to the first
            // aligned slice offset.
            fat.append(payload)
            try writeAtomically(fat, to: url)
        } else {
            let signed = try embedThin(sliceData: original, options: options)
            try writeAtomically(signed, to: url)
        }

        let inspection = try USKMachOInspector.inspect(url: url)
        guard let first = inspection.file.slices.first, first.hasCodeSignature else {
            throw USKError(.signingFailure, "The signature was not written to the executable.")
        }
        let signedData = try Data(contentsOf: url)
        let sliceBase = first.sliceOffset + Int(first.codeSignatureOffset)
        let sliceEnd = sliceBase + Int(first.codeSignatureSize)
        guard sliceEnd <= signedData.count else {
            throw USKError(.signingFailure, "The written signature is out of range.")
        }
        return try USKCodeSignatureReader.parseSuperBlob(signedData.subdata(in: sliceBase..<sliceEnd))
    }

    /// Signs one thin Mach-O slice and returns the new slice bytes.
    static func embedThin(sliceData: Data, options: USKSignatureOptions) throws -> Data {
        var data = sliceData
        guard data.count >= 32 else {
            throw USKError(.signingFailure, "The executable is too small.")
        }
        let parsed = try USKMachOParser.parse(data: data)
        guard !parsed.isFat, let slice = parsed.slices.first else {
            throw USKError(.signingFailure, "Expected a thin Mach-O slice.")
        }
        let headerSize = slice.is64Bit ? 32 : 28
        let commands = try loadCommands(in: data, slice: slice)

        var sigLC = commands.first { $0.cmd == USKCodeSignatureConstants.lcCodeSignature }
        if sigLC == nil {
            // Insert a new LC_CODE_SIGNATURE in header padding.
            let insertOffset = headerSize + Int(USKByteOrder.readLE32(data, 20) ?? 0)
            guard insertOffset + 16 <= data.count else {
                throw USKError(.signingFailure, "The executable header has no room for a code signature command.")
            }
            let minSectionOffset = _minimumSectionOffset(in: data, slice: slice, commands: commands) ?? Int.max
            guard insertOffset + 16 <= minSectionOffset else {
                throw USKError(
                    .signingFailure,
                    "The executable has no header padding to add a code signature command.",
                    recoverySuggestion: "Sign the binary once with Xcode or ldid so a code signature load command exists."
                )
            }
            var lc = Data()
            lc.appendLE32(USKCodeSignatureConstants.lcCodeSignature)
            lc.appendLE32(16)
            lc.appendLE32(0)
            lc.appendLE32(0)
            data.replaceSubrange(insertOffset..<(insertOffset + 16), with: lc)
            let ncmds = (USKByteOrder.readLE32(data, 16) ?? 0) + 1
            let sizeofcmds = (USKByteOrder.readLE32(data, 20) ?? 0) + 16
            data.writeLE32(ncmds, at: 16)
            data.writeLE32(sizeofcmds, at: 20)
            sigLC = LC(cmd: USKCodeSignatureConstants.lcCodeSignature, offset: insertOffset, size: 16)
        }
        guard let sigCommand = sigLC else {
            throw USKError(.signingFailure, "Code signature command is missing.")
        }
        let linkeditLC = commands.first {
            ($0.cmd == USKCodeSignatureConstants.lcSegment64 || $0.cmd == USKCodeSignatureConstants.lcSegment32)
                && _segmentName(data, at: $0.offset) == "__LINKEDIT"
        }

        let sigOffset: Int
        if slice.codeSignatureOffset > 0 {
            let candidate = Int(slice.codeSignatureOffset)
            guard candidate >= commandsEnd(slice: slice), candidate <= data.count else {
                throw USKError(.signingFailure, "Existing code signature offset is invalid.")
            }
            sigOffset = candidate
        } else {
            sigOffset = align(data.count, 16)
        }
        // Truncate or pad to the signature offset.
        if data.count > sigOffset {
            data.removeSubrange(sigOffset..<data.count)
        } else if data.count < sigOffset {
            data.append(Data(count: sigOffset - data.count))
        }
        // Always write the signature data offset (needed when the load
        // command was inserted above).
        data.writeLE32(UInt32(sigOffset), at: sigCommand.offset + 8)

        let requirements = makeRequirementsBlob()
        let requirementsHash = USKHash.sha256(requirements)
        let entitlementsBlob = options.entitlementsXML.map(makeEntitlementsBlob)

        func pageSizeForLinkedit() -> Int {
            // 16 KiB is the arm64 page size and a safe multiple of 4 KiB.
            0x4000
        }

        var currentSize: UInt32 = slice.codeSignatureSize
        var finalBlob = Data()
        var converged = false

        for _ in 0..<6 {
            // Patch LC_CODE_SIGNATURE datasize.
            data.writeLE32(currentSize, at: sigCommand.offset + 12)
            // Patch __LINKEDIT filesize/vmsize.
            if let linkeditLC {
                let end = sigOffset + Int(currentSize)
                let fileSize = UInt64(max(0, end - Int(slice.linkeditFileOffset)))
                let vmSize = UInt64(align(Int(fileSize), pageSizeForLinkedit()))
                if linkeditLC.cmd == USKCodeSignatureConstants.lcSegment64 {
                    data.writeLE64(vmSize, at: linkeditLC.offset + 32)
                    data.writeLE64(fileSize, at: linkeditLC.offset + 48)
                } else {
                    data.writeLE32(UInt32(min(vmSize, UInt64(UInt32.max))), at: linkeditLC.offset + 28)
                    data.writeLE32(UInt32(min(fileSize, UInt64(UInt32.max))), at: linkeditLC.offset + 36)
                }
            }

            var special: [Int: Data] = [:]
            special[1] = options.infoPlistHash ?? Data(count: 32)
            special[2] = requirementsHash
            if let resourceHash = options.resourceDirectoryHash { special[3] = resourceHash }
            if let blob = entitlementsBlob { special[5] = USKHash.sha256(blob) }

            let cd = try USKCodeDirectory.build(
                code: data,
                codeLimit: sigOffset,
                identifier: options.identifier,
                teamIdentifier: options.teamIdentifier,
                flags: options.flags,
                specialSlotHashes: special
            )
            let cdBlob = cd.serialized()
            var blobs: [(UInt32, Data)] = [
                (USKCodeSignatureConstants.slotCodeDirectory, cdBlob),
                (USKCodeSignatureConstants.slotRequirements, requirements)
            ]
            if let entitlementsBlob {
                blobs.append((USKCodeSignatureConstants.slotEntitlements, entitlementsBlob))
            }
            if let signer = options.signer {
                let cms = try USKCMS.signDetached(
                    content: cdBlob,
                    identity: signer.identity.identity,
                    additionalCertificates: signer.identity.chain
                )
                blobs.append((USKCodeSignatureConstants.slotSignature, cms))
            }
            let blob = makeSuperBlob(blobs)
            finalBlob = blob
            if UInt32(blob.count) == currentSize {
                converged = true
                break
            }
            currentSize = UInt32(blob.count)
        }
        guard converged else {
            throw USKError(.signingFailure, "The signature size did not stabilize.")
        }
        data.append(finalBlob)
        return data
    }

    // MARK: Blob builders

    static func makeRequirementsBlob() -> Data {
        var out = Data()
        out.appendBE32(USKCodeSignatureConstants.magicRequirements)
        out.appendBE32(12)
        out.appendBE32(0)
        return out
    }

    static func makeEntitlementsBlob(_ xml: Data) -> Data {
        var out = Data()
        out.appendBE32(USKCodeSignatureConstants.magicEntitlements)
        out.appendBE32(UInt32(8 + xml.count))
        out.append(xml)
        return out
    }

    static func makeSuperBlob(_ blobs: [(UInt32, Data)]) -> Data {
        let sorted = blobs.sorted { $0.0 < $1.0 }
        let headerSize = 12 + sorted.count * 8
        var content = Data()
        var index = Data()
        for (type, blob) in sorted {
            // Align each blob to 16 bytes.
            let pad = align(headerSize + content.count, 16) - (headerSize + content.count)
            if pad > 0 { content.append(Data(count: pad)) }
            let offset = headerSize + content.count
            index.appendBE32(type)
            index.appendBE32(UInt32(offset))
            content.append(blob)
        }
        var out = Data()
        out.appendBE32(USKCodeSignatureConstants.magicEmbeddedSignature)
        out.appendBE32(0) // patched below
        out.appendBE32(UInt32(sorted.count))
        out.append(index)
        out.append(content)
        let total = align(out.count, 16)
        if total > out.count { out.append(Data(count: total - out.count)) }
        out.writeBE32(UInt32(total), at: 4)
        return out
    }

    // MARK: Load command helpers

    static func loadCommands(in data: Data, slice: USKMachOSlice) throws -> [LC] {
        let headerSize = slice.is64Bit ? 32 : 28
        var commands: [LC] = []
        var cursor = headerSize
        let end = min(data.count, headerSize + Int(slice.sizeofcmds))
        for _ in 0..<Int(slice.ncmds) {
            guard cursor + 8 <= end else { break }
            let cmd = USKByteOrder.readLE32(data, cursor) ?? 0
            let size = Int(USKByteOrder.readLE32(data, cursor + 4) ?? 0)
            guard size >= 8, cursor + size <= end else {
                throw USKError(.signingFailure, "Load command is malformed while signing.")
            }
            commands.append(LC(cmd: cmd, offset: cursor, size: size))
            cursor += size
        }
        return commands
    }

    static func _segmentName(_ data: Data, at offset: Int) -> String {
        guard offset + 24 <= data.count else { return "" }
        let bytes = data.subdata(in: (offset + 8)..<(offset + 24))
        return String(bytes: bytes.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
    }

    static func _minimumSectionOffset(in data: Data, slice: USKMachOSlice, commands: [LC]) -> Int? {
        var minimum: Int?
        for lc in commands {
            guard lc.cmd == USKCodeSignatureConstants.lcSegment64 || lc.cmd == USKCodeSignatureConstants.lcSegment32 else { continue }
            let is64 = lc.cmd == USKCodeSignatureConstants.lcSegment64
            let name = _segmentName(data, at: lc.offset)
            if name == "__TEXT" || name == "__LINKEDIT" || name == "__PAGEZERO" { continue }
            let fileOffset: Int
            if is64 {
                fileOffset = Int(USKByteOrder.readLE64(data, lc.offset + 40) ?? 0)
            } else {
                fileOffset = Int(USKByteOrder.readLE32(data, lc.offset + 32) ?? 0)
            }
            if fileOffset > 0 {
                minimum = min(minimum ?? fileOffset, fileOffset)
            }
        }
        return minimum
    }

    static func commandsEnd(slice: USKMachOSlice) -> Int {
        (slice.is64Bit ? 32 : 28) + Int(slice.sizeofcmds)
    }

    static func align(_ value: Int, _ alignment: Int) -> Int {
        guard alignment > 0 else { return value }
        return ((value + alignment - 1) / alignment) * alignment
    }

    private static func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }
}

