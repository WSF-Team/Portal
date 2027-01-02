import Foundation
import Security
import USKNativeCore

// MARK: - Parsed signature

public struct USKSignatureInfo: Sendable, Equatable {
    public let superBlobLength: Int
    public let codeDirectory: USKCodeDirectoryInfo
    public let hasRequirements: Bool
    public let hasEntitlements: Bool
    public let hasCMSSignature: Bool
    public let isAdHoc: Bool
    public let entitlementsXML: Data?
}

public struct USKCodeDirectoryInfo: Sendable, Equatable {
    public let magic: UInt32
    public let length: Int
    public let version: UInt32
    public let flags: UInt32
    public let hashOffset: Int
    public let identOffset: Int
    public let nSpecialSlots: Int
    public let nCodeSlots: Int
    public let codeLimit: UInt32
    public let hashSize: Int
    public let hashType: UInt8
    public let pageSizeLog2: UInt8
    public let identifier: String
    public let teamIdentifier: String?
    public let cdHash: Data

    public var isAdHoc: Bool { flags & USKCodeSignatureConstants.adHocFlag != 0 }
}

public enum USKCodeSignatureReader {
    public static func parseSuperBlob(_ data: Data) throws -> USKSignatureInfo {
        guard let magic = USKByteOrder.readBE32(data, 0), magic == USKCodeSignatureConstants.magicEmbeddedSignature else {
            throw USKError(.signatureValidationFailure, "The code signature has no embedded signature magic.")
        }
        guard let length = USKByteOrder.readBE32(data, 4), let count = USKByteOrder.readBE32(data, 8) else {
            throw USKError(.signatureValidationFailure, "The code signature header is truncated.")
        }
        guard Int(length) <= data.count, count <= 16 else {
            throw USKError(.signatureValidationFailure, "The code signature length is invalid.")
        }
        var blobs: [UInt32: Data] = [:]
        for index in 0..<Int(count) {
            let base = 12 + index * 8
            guard let type = USKByteOrder.readBE32(data, base), let offset = USKByteOrder.readBE32(data, base + 4) else {
                throw USKError(.signatureValidationFailure, "The code signature index is truncated.")
            }
            guard Int(offset) < Int(length) else {
                throw USKError(.signatureValidationFailure, "A code signature blob offset is invalid.")
            }
            var blobLength: Int
            if type == USKCodeSignatureConstants.slotSignature {
                blobLength = Int(length) - Int(offset)
            } else {
                guard let blobMagic = USKByteOrder.readBE32(data, Int(offset)) else {
                    throw USKError(.signatureValidationFailure, "A code signature blob is truncated.")
                }
                let expectedMagic: UInt32
                switch type {
                case USKCodeSignatureConstants.slotCodeDirectory: expectedMagic = USKCodeSignatureConstants.magicCodeDirectory
                case USKCodeSignatureConstants.slotRequirements: expectedMagic = USKCodeSignatureConstants.magicRequirements
                case USKCodeSignatureConstants.slotEntitlements: expectedMagic = USKCodeSignatureConstants.magicEntitlements
                default: expectedMagic = blobMagic
                }
                guard blobMagic == expectedMagic else {
                    throw USKError(.signatureValidationFailure, "A code signature blob has the wrong magic.")
                }
                guard let rawLength = USKByteOrder.readBE32(data, Int(offset) + 4) else {
                    throw USKError(.signatureValidationFailure, "A code signature blob length is missing.")
                }
                guard Int(offset) + Int(rawLength) <= Int(length) else {
                    throw USKError(.signatureValidationFailure, "A code signature blob exceeds the signature.")
                }
                blobLength = Int(rawLength)
            }
            blobs[type] = data.subdata(in: Int(offset)..<(Int(offset) + blobLength))
        }
        guard let cdBlob = blobs[USKCodeSignatureConstants.slotCodeDirectory] else {
            throw USKError(.signatureValidationFailure, "The code signature has no CodeDirectory.")
        }
        let cd = try parseCodeDirectory(cdBlob, fullBlob: cdBlob)
        let entitlements = blobs[USKCodeSignatureConstants.slotEntitlements]
        return USKSignatureInfo(
            superBlobLength: Int(length),
            codeDirectory: cd,
            hasRequirements: blobs[USKCodeSignatureConstants.slotRequirements] != nil,
            hasEntitlements: entitlements != nil,
            hasCMSSignature: blobs[USKCodeSignatureConstants.slotSignature] != nil,
            isAdHoc: cd.isAdHoc,
            entitlementsXML: entitlements.flatMap { $0.count > 8 ? $0.subdata(in: 8..<$0.count) : nil }
        )
    }

    public static func parseCodeDirectory(_ data: Data, fullBlob: Data) throws -> USKCodeDirectoryInfo {
        guard let magic = USKByteOrder.readBE32(data, 0), magic == USKCodeSignatureConstants.magicCodeDirectory else {
            throw USKError(.signatureValidationFailure, "The CodeDirectory magic is invalid.")
        }
        guard data.count >= 44 else {
            throw USKError(.signatureValidationFailure, "The CodeDirectory is truncated.")
        }
        let length = Int(USKByteOrder.readBE32(data, 4) ?? 0)
        guard length <= data.count else {
            throw USKError(.signatureValidationFailure, "The CodeDirectory length is invalid.")
        }
        let version = USKByteOrder.readBE32(data, 8) ?? 0
        let flags = USKByteOrder.readBE32(data, 12) ?? 0
        let hashOffset = Int(USKByteOrder.readBE32(data, 16) ?? 0)
        let identOffset = Int(USKByteOrder.readBE32(data, 20) ?? 0)
        let nSpecial = Int(USKByteOrder.readBE32(data, 24) ?? 0)
        let nCode = Int(USKByteOrder.readBE32(data, 28) ?? 0)
        let codeLimit = USKByteOrder.readBE32(data, 32) ?? 0
        let hashSize = Int(data[data.startIndex + 36])
        let hashType = data[data.startIndex + 37]
        let pageSizeLog2 = data[data.startIndex + 39]
        guard hashSize == 32 || hashSize == 20, nSpecial <= 64, nCode <= 2_000_000 else {
            throw USKError(.signatureValidationFailure, "The CodeDirectory header values are invalid.")
        }
        let teamOffset = version >= 0x20200 && data.count >= 52 ? Int(USKByteOrder.readBE32(data, 48) ?? 0) : 0
        guard identOffset >= 44, identOffset < data.count else {
            throw USKError(.signatureValidationFailure, "The CodeDirectory identifier offset is invalid.")
        }
        let identifier = _cString(in: data, at: identOffset)
        let team = teamOffset > 0 ? _cString(in: data, at: teamOffset) : nil
        let cdBlob = data.subdata(in: 0..<length)
        return USKCodeDirectoryInfo(
            magic: magic,
            length: length,
            version: version,
            flags: flags,
            hashOffset: hashOffset,
            identOffset: identOffset,
            nSpecialSlots: nSpecial,
            nCodeSlots: nCode,
            codeLimit: codeLimit,
            hashSize: hashSize,
            hashType: hashType,
            pageSizeLog2: pageSizeLog2,
            identifier: identifier,
            teamIdentifier: team,
            cdHash: USKHash.sha256(cdBlob)
        )
    }

    private static func _cString(in data: Data, at offset: Int) -> String {
        var bytes: [UInt8] = []
        var index = offset
        while index < data.count {
            let byte = data[data.startIndex + index]
            if byte == 0 { break }
            bytes.append(byte)
            index += 1
            if bytes.count > 4096 { break }
        }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }

    /// Reads the signature info and special-slot hashes from a signature blob.
    public static func readSpecialSlotHashes(_ signatureBlob: Data) -> (info: USKSignatureInfo, slotHashes: [Int: Data])? {
        guard let info = try? parseSuperBlob(signatureBlob),
              let cdMagicOffset = _codeDirectoryOffset(in: signatureBlob) else { return nil }
        let cd = signatureBlob.subdata(in: cdMagicOffset..<signatureBlob.count)
        var hashes: [Int: Data] = [:]
        let hashSize = info.codeDirectory.hashSize
        for slot in 1...max(1, info.codeDirectory.nSpecialSlots) {
            let start = info.codeDirectory.hashOffset - slot * hashSize
            let end = start + hashSize
            guard start >= 0, end <= cd.count else { continue }
            let hash = cd.subdata(in: start..<end)
            if hash.contains(where: { $0 != 0 }) { hashes[slot] = hash }
        }
        return (info, hashes)
    }

    private static func _codeDirectoryOffset(in data: Data) -> Int? {
        guard let count = USKByteOrder.readBE32(data, 8) else { return nil }
        for index in 0..<Int(count) {
            let base = 12 + index * 8
            if USKByteOrder.readBE32(data, base) == USKCodeSignatureConstants.slotCodeDirectory {
                return USKByteOrder.readBE32(data, base + 4).map(Int.init)
            }
        }
        return nil
    }
}

