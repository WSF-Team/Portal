import Foundation
import Security
import WSKNativeCore

// MARK: - CodeDirectory

public struct WSKCodeDirectory: Sendable {
    public let version: UInt32
    public let flags: UInt32
    public let identifier: String
    public let teamIdentifier: String?
    public let hashType: UInt8
    public let hashSize: Int
    public let pageSizeLog2: UInt8
    public let codeLimit: UInt32
    public let nSpecialSlots: Int
    public let specialSlotHashes: [Int: Data] // keyed 1...5 (-1 ... -5)
    public let codeSlotHashes: [Data]
    public let execSegBase: UInt64
    public let execSegLimit: UInt64
    public let execSegFlags: UInt64

    public var codeLimit64: UInt64 { UInt64(codeLimit) }
    public var cdHash: Data { WSKHash.sha256(serialized()) }

    public static func build(
        code: Data,
        codeLimit: Int,
        identifier: String,
        teamIdentifier: String?,
        flags: UInt32,
        specialSlotHashes: [Int: Data],
        execSegFlags: UInt64 = 1
    ) throws -> WSKCodeDirectory {
        guard codeLimit >= 0, codeLimit <= code.count else {
            throw WSKError(.signingFailure, "Code limit is outside the executable.")
        }
        guard codeLimit <= Int(UInt32.max) else {
            throw WSKError(.signingFailure, "Executable is too large for this CodeDirectory format.")
        }
        let size = WSKCodeSignatureConstants.pageSize
        var hashes: [Data] = []
        var offset = 0
        while offset < codeLimit {
            let end = min(offset + size, codeLimit)
            hashes.append(WSKHash.sha256(code.subdata(in: offset..<end)))
            offset = end
        }
        return WSKCodeDirectory(
            version: 0x20400,
            flags: flags,
            identifier: identifier,
            teamIdentifier: teamIdentifier,
            hashType: WSKCodeSignatureConstants.hashTypeSHA256,
            hashSize: WSKCodeSignatureConstants.hashSize,
            pageSizeLog2: WSKCodeSignatureConstants.pageSizeLog2,
            codeLimit: UInt32(codeLimit),
            nSpecialSlots: 5,
            specialSlotHashes: specialSlotHashes,
            codeSlotHashes: hashes,
            execSegBase: 0,
            execSegLimit: UInt64(codeLimit),
            execSegFlags: execSegFlags
        )
    }

    public func serialized() -> Data {
        let identData = Data(identifier.utf8) + Data([0])
        let teamData = (teamIdentifier.map { Data($0.utf8) + Data([0]) })
        let headerLength = 88
        let identOffset = headerLength
        let teamOffset = teamData != nil ? identOffset + identData.count : 0
        let specialBytes = nSpecialSlots * hashSize
        let hashOffset = identOffset + identData.count + (teamData?.count ?? 0) + specialBytes
        let totalLength = hashOffset + codeSlotHashes.count * hashSize

        var out = Data()
        out.appendBE32(WSKCodeSignatureConstants.magicCodeDirectory)
        out.appendBE32(UInt32(totalLength))
        out.appendBE32(version)
        out.appendBE32(flags)
        out.appendBE32(UInt32(hashOffset))
        out.appendBE32(UInt32(identOffset))
        out.appendBE32(UInt32(nSpecialSlots))
        out.appendBE32(UInt32(codeSlotHashes.count))
        out.appendBE32(codeLimit)
        out.append(hashSize == 32 ? 32 : UInt8(hashSize))
        out.append(hashType)
        out.append(0) // platform
        out.append(pageSizeLog2)
        out.appendBE32(0) // spare2
        out.appendBE32(0) // scatterOffset
        out.appendBE32(teamData != nil ? UInt32(teamOffset) : 0)
        out.appendBE32(0) // spare3
        out.appendBE64(codeLimit64)
        out.appendBE64(execSegBase)
        out.appendBE64(execSegLimit)
        out.appendBE64(execSegFlags)
        out.append(identData)
        if let teamData { out.append(teamData) }

        let zeroHash = Data(count: hashSize)
        // Special slots are stored from -nSpecialSlots up to -1.
        for slot in stride(from: nSpecialSlots, through: 1, by: -1) {
            let hash = specialSlotHashes[slot] ?? zeroHash
            if hash.count == hashSize {
                out.append(hash)
            } else {
                out.append(zeroHash)
            }
        }
        for hash in codeSlotHashes {
            out.append(hash.count == hashSize ? hash : zeroHash)
        }
        return out
    }
}

