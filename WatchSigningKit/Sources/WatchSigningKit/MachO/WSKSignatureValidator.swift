import Foundation
import Security
import WSKNativeCore

// MARK: - Signature validator

public enum WSKSignatureValidator {
    public struct Result: Sendable, Equatable {
        public let identifier: String
        public let teamIdentifier: String?
        public let cdHash: String
        public let isAdHoc: Bool
        public let hasCMSSignature: Bool
        public let pageHashesValid: Bool
        public let specialSlotsValid: Bool
        public let signatureValid: Bool
    }

    /// Verifies the embedded signature of an executable: structural parse,
    /// page hashes against the actual slice bytes, and presence of a CMS
    /// signature for non ad-hoc signatures.
    public static func validate(executable url: URL, requireCMSSignature: Bool = false) throws -> Result {
        let data = try Data(contentsOf: url)
        let file = try WSKMachOParser.parse(data: data, url: url)
        guard !file.slices.isEmpty else {
            throw WSKError(.signatureValidationFailure, "Executable has no slices.")
        }
        var firstResult: Result?
        for slice in file.slices {
            firstResult = try _validateSlice(data: data, slice: slice, url: url, requireCMSSignature: requireCMSSignature)
        }
        guard let firstResult else {
            throw WSKError(.signatureValidationFailure, "Executable has no slices.")
        }
        return firstResult
    }

    private static func _validateSlice(data: Data, slice: WSKMachOSlice, url: URL, requireCMSSignature: Bool) throws -> Result {
        guard slice.hasCodeSignature else {
            throw WSKError(.signatureValidationFailure, "Executable has no code signature.", diagnosticDetail: url.lastPathComponent)
        }
        let sliceBase = slice.sliceOffset
        let sigStart = sliceBase + Int(slice.codeSignatureOffset)
        let sigEnd = sigStart + Int(slice.codeSignatureSize)
        guard sigStart >= 0, sigEnd <= data.count else {
            throw WSKError(.signatureValidationFailure, "Signature region is out of range.")
        }
        let signatureBlob = data.subdata(in: sigStart..<sigEnd)
        let info = try WSKCodeSignatureReader.parseSuperBlob(signatureBlob)
        let cd = info.codeDirectory
        guard let cdOffset = _codeDirectoryOffset(in: signatureBlob) else {
            throw WSKError(.signatureValidationFailure, "CodeDirectory not found.")
        }
        let cdBlob = signatureBlob.subdata(in: cdOffset..<signatureBlob.count)
        guard cdBlob.count >= cd.length else {
            throw WSKError(.signatureValidationFailure, "CodeDirectory is truncated.")
        }
        let cdData = cdBlob.subdata(in: 0..<cd.length)

        // Recompute every page hash from the slice bytes.
        let pageSize = 1 << Int(cd.pageSizeLog2)
        let codeLimit = Int(cd.codeLimit)
        guard pageSize > 0, codeLimit >= 0, sliceBase + codeLimit <= data.count else {
            throw WSKError(.signatureValidationFailure, "Code limit is invalid.")
        }
        var computed: [Data] = []
        var offset = 0
        while offset < codeLimit {
            let end = min(offset + pageSize, codeLimit)
            let pageStart = data.startIndex + sliceBase + offset
            let pageEnd = data.startIndex + sliceBase + end
            computed.append(WSKHash.sha256(data.subdata(in: pageStart..<pageEnd)))
            offset = end
        }
        var pageHashesValid = computed.count == cd.nCodeSlots
        if pageHashesValid {
            for index in 0..<cd.nCodeSlots {
                let storedStart = cd.hashOffset + index * cd.hashSize
                let storedEnd = storedStart + cd.hashSize
                guard storedEnd <= cdData.count else { pageHashesValid = false; break }
                let stored = cdData.subdata(in: storedStart..<storedEnd)
                if stored != computed[index] { pageHashesValid = false; break }
            }
        }
        if !pageHashesValid {
            throw WSKError(.signatureValidationFailure, "Code page hashes do not match the executable.", diagnosticDetail: url.lastPathComponent)
        }

        // Validate the Info.plist special slot when provided by the caller of
        // validateBundle; here only check the requirements slot exists.
        var specialValid = info.hasRequirements
        let specialHashes = WSKCodeSignatureReader.readSpecialSlotHashes(signatureBlob)?.slotHashes ?? [:]
        if let reqHash = specialHashes[2], reqHash != WSKHash.sha256(WSKCodeSignatureWriter.makeRequirementsBlob()) {
            specialValid = false
        }
        if requireCMSSignature && !info.hasCMSSignature {
            throw WSKError(.signatureValidationFailure, "The executable has an ad-hoc signature but a CMS signature is required.")
        }
        return Result(
            identifier: cd.identifier,
            teamIdentifier: cd.teamIdentifier,
            cdHash: cd.cdHash.map { String(format: "%02x", $0) }.joined(),
            isAdHoc: info.isAdHoc,
            hasCMSSignature: info.hasCMSSignature,
            pageHashesValid: pageHashesValid,
            specialSlotsValid: specialValid,
            signatureValid: pageHashesValid && specialValid && (!requireCMSSignature || info.hasCMSSignature)
        )
    }

    /// Verifies page hashes against the actual bytes of `data` at the given
    /// slice offset. Used for in-memory validation during signing.
    public static func validateSignatureBlob(
        _ signatureBlob: Data,
        sliceData: Data,
        identifier: String? = nil,
        infoPlistHash: Data? = nil,
        entitlementsBlob: Data? = nil,
        resourceDirectoryHash: Data? = nil
    ) throws -> WSKSignatureInfo {
        let info = try WSKCodeSignatureReader.parseSuperBlob(signatureBlob)
        let cd = info.codeDirectory
        guard let cdOffset = _codeDirectoryOffset(in: signatureBlob) else {
            throw WSKError(.signatureValidationFailure, "CodeDirectory not found.")
        }
        let cdData = signatureBlob.subdata(in: cdOffset..<(cdOffset + cd.length))
        if let identifier, identifier != cd.identifier {
            throw WSKError(.signatureValidationFailure, "CodeDirectory identifier does not match.", diagnosticDetail: "\(cd.identifier) != \(identifier)")
        }
        let pageSize = 1 << Int(cd.pageSizeLog2)
        let codeLimit = Int(cd.codeLimit)
        guard codeLimit <= sliceData.count else {
            throw WSKError(.signatureValidationFailure, "Code limit exceeds the slice.")
        }
        var offset = 0
        var pageIndex = 0
        while offset < codeLimit {
            let end = min(offset + pageSize, codeLimit)
            let hash = WSKHash.sha256(sliceData.subdata(in: offset..<end))
            let storedStart = cd.hashOffset + pageIndex * cd.hashSize
            guard storedStart + cd.hashSize <= cdData.count else {
                throw WSKError(.signatureValidationFailure, "CodeDirectory page hash is out of range.")
            }
            let stored = cdData.subdata(in: storedStart..<(storedStart + cd.hashSize))
            guard stored == hash else {
                throw WSKError(.signatureValidationFailure, "Page \(pageIndex) hash does not match.", diagnosticDetail: "offset \(offset)")
            }
            offset = end
            pageIndex += 1
        }
        let slotHashes = WSKCodeSignatureReader.readSpecialSlotHashes(signatureBlob)?.slotHashes ?? [:]
        func checkSlot(_ slot: Int, expectedHash: Data?, name: String) throws {
            guard let expectedHash else { return }
            guard let stored = slotHashes[slot], stored == expectedHash else {
                throw WSKError(.signatureValidationFailure, "The \(name) special slot hash is invalid.")
            }
        }
        try checkSlot(1, expectedHash: infoPlistHash, name: "Info.plist")
        try checkSlot(2, expectedHash: WSKHash.sha256(WSKCodeSignatureWriter.makeRequirementsBlob()), name: "requirements")
        try checkSlot(3, expectedHash: resourceDirectoryHash, name: "resource directory")
        try checkSlot(5, expectedHash: entitlementsBlob.map { WSKHash.sha256(WSKCodeSignatureWriter.makeEntitlementsBlob($0)) }, name: "entitlements")
        return info
    }

    private static func _codeDirectoryOffset(in data: Data) -> Int? {
        guard let count = WSKByteOrder.readBE32(data, 8) else { return nil }
        for index in 0..<Int(count) {
            let base = 12 + index * 8
            if WSKByteOrder.readBE32(data, base) == WSKCodeSignatureConstants.slotCodeDirectory {
                return WSKByteOrder.readBE32(data, base + 4).map(Int.init)
            }
        }
        return nil
    }
}
