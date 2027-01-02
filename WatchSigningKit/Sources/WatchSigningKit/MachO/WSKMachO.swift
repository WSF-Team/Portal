import Foundation
import WSKNativeCore

// MARK: - Mach-O parser

public struct WSKMachOSlice: Sendable, Equatable {
    public let architecture: WSKArchitecture
    public let cpuType: UInt32
    public let cpuSubtype: UInt32
    public let is64Bit: Bool
    public let fileType: UInt32
    public let platform: WSKPlatform
    public let minimumOSVersion: WSKVersion?
    public let sdkVersion: WSKVersion?
    public let hasCodeSignature: Bool
    public let codeSignatureOffset: UInt32
    public let codeSignatureSize: UInt32
    public let isEncrypted: Bool
    public let uuid: String?
    public let linkeditFileOffset: UInt64
    public let linkeditFileSize: UInt64
    public let linkeditVMAddress: UInt64
    public let linkeditVMSize: UInt64
    public let sliceOffset: Int
    public let sliceSize: Int
    public let headerOffset: Int
    public let ncmds: UInt32
    public let sizeofcmds: UInt32

    public var isExecutable: Bool { fileType == 2 }
    public var isDynamicLibrary: Bool { fileType == 6 }
    public var isBundle: Bool { fileType == 8 }

    public var platformName: String { platform.name }
}

public struct WSKMachOFile: Sendable, Equatable {
    public let url: URL?
    public let isFat: Bool
    public let slices: [WSKMachOSlice]

    public var decodedPlatforms: [WSKPlatform] {
        var seen: [WSKPlatform] = []
        for slice in slices where !seen.contains(slice.platform) {
            seen.append(slice.platform)
        }
        return seen
    }

    public var architectures: [WSKArchitecture] {
        slices.map(\.architecture)
    }

    public var isSimulator: Bool {
        slices.contains { $0.platform.isSimulator || $0.architecture.isSimulatorArchitecture }
    }

    public var isEncrypted: Bool {
        slices.contains { $0.isEncrypted }
    }
}

public enum WSKMachOParser {
    private static let mhMagic: UInt32 = 0xfeedface
    private static let mhCigam: UInt32 = 0xcefaedfe
    private static let mhMagic64: UInt32 = 0xfeedfacf
    private static let mhCigam64: UInt32 = 0xcffaedfe
    // FAT_MAGIC values as seen when the first four bytes are read little-endian
    // (the on-disk fat header itself is big-endian).
    private static let fatMagic: UInt32 = 0xbebafeca
    private static let fatMagic64: UInt32 = 0xbfbafeca

    public static func parse(url: URL) throws -> WSKMachOFile {
        let data = try WSKFile.read(url)
        return try parse(data: data, url: url)
    }

    public static func parse(data: Data, url: URL? = nil) throws -> WSKMachOFile {
        guard data.count >= 28 else {
            throw WSKError(.invalidApplicationStructure, "File is too small to be a Mach-O executable.", diagnosticDetail: url?.lastPathComponent)
        }
        let firstLE = UInt32(data[data.startIndex])
            | (UInt32(data[data.startIndex + 1]) << 8)
            | (UInt32(data[data.startIndex + 2]) << 16)
            | (UInt32(data[data.startIndex + 3]) << 24)

        if firstLE == fatMagic || firstLE == fatMagic64 {
            let is64 = firstLE == fatMagic64
            guard let nfat = WSKByteOrder.readBE32(data, 4), nfat > 0, nfat <= 64 else {
                throw WSKError(.invalidApplicationStructure, "Fat Mach-O header is invalid.", diagnosticDetail: url?.lastPathComponent)
            }
            var slices: [WSKMachOSlice] = []
            var cursor = 8
            for _ in 0..<Int(nfat) {
                let entrySize = is64 ? 32 : 20
                guard cursor + entrySize <= data.count else { break }
                // Fat arch entries are big-endian.
                let cpuType = WSKByteOrder.readBE32(data, cursor) ?? 0
                let cpuSubtype = WSKByteOrder.readBE32(data, cursor + 4) ?? 0
                let offset: UInt64
                let size: UInt64
                if is64 {
                    offset = UInt64(WSKByteOrder.readLE32(data, cursor + 8) ?? 0)
                        | (UInt64(WSKByteOrder.readLE32(data, cursor + 12) ?? 0) << 32)
                    size = UInt64(WSKByteOrder.readLE32(data, cursor + 16) ?? 0)
                        | (UInt64(WSKByteOrder.readLE32(data, cursor + 20) ?? 0) << 32)
                } else {
                    offset = UInt64(WSKByteOrder.readBE32(data, cursor + 8) ?? 0)
                    size = UInt64(WSKByteOrder.readBE32(data, cursor + 12) ?? 0)
                }
                let start = Int(offset)
                let end = Int(min(offset + size, UInt64(data.count)))
                if start >= 0, end > start, end <= data.count {
                    let sliceData = data.subdata(in: start..<end)
                    if let slice = try? parseThin(sliceData, sliceOffset: start, sliceSize: end - start, expectedCPU: (cpuType, cpuSubtype)) {
                        slices.append(slice)
                    }
                }
                cursor += entrySize
            }
            guard !slices.isEmpty else {
                throw WSKError(.invalidApplicationStructure, "Fat Mach-O has no usable slices.", diagnosticDetail: url?.lastPathComponent)
            }
            return WSKMachOFile(url: url, isFat: true, slices: slices)
        }

        let slice = try parseThin(data, sliceOffset: 0, sliceSize: data.count, expectedCPU: nil)
        return WSKMachOFile(url: url, isFat: false, slices: [slice])
    }

    private static func parseThin(
        _ data: Data,
        sliceOffset: Int,
        sliceSize: Int,
        expectedCPU: (UInt32, UInt32)?
    ) throws -> WSKMachOSlice {
        guard data.count >= 28 else {
            throw WSKError(.invalidApplicationStructure, "Mach-O slice is truncated.")
        }
        let rawMagic = data.withUnsafeBytes { raw -> UInt32 in
            var v: UInt32 = 0
            _ = wsk_read_u32_le(raw.bindMemory(to: UInt8.self).baseAddress, data.count, 0, &v)
            return v
        }
        let is64: Bool
        switch rawMagic {
        case mhMagic64, mhCigam64: is64 = true
        case mhMagic, mhCigam: is64 = false
        default:
            throw WSKError(.invalidApplicationStructure, "File has no Mach-O magic.", diagnosticDetail: String(format: "0x%08x", rawMagic))
        }
        let isLittleEndian = rawMagic == mhMagic || rawMagic == mhMagic64
        guard isLittleEndian else {
            // Apple device binaries are little-endian; big-endian files are unsupported.
            throw WSKError(.unsupportedArchitecture, "Big-endian Mach-O binaries are not supported.")
        }

        let cpuType = WSKByteOrder.readLE32(data, 4) ?? 0
        let cpuSubtype = WSKByteOrder.readLE32(data, 8) ?? 0
        let fileType = WSKByteOrder.readLE32(data, 12) ?? 0
        let ncmds = WSKByteOrder.readLE32(data, 16) ?? 0
        let sizeofcmds = WSKByteOrder.readLE32(data, 20) ?? 0
        let headerSize = is64 ? 32 : 28
        let architecture = WSKArchitecture(cpuType: cpuType, cpuSubtype: cpuSubtype)

        var platform: WSKPlatform = .other(0)
        var minOS: WSKVersion?
        var sdk: WSKVersion?
        var hasSignature = false
        var sigOffset: UInt32 = 0
        var sigSize: UInt32 = 0
        var isEncrypted = false
        var uuid: String?
        var linkeditFileOffset: UInt64 = 0
        var linkeditFileSize: UInt64 = 0
        var linkeditVMAddress: UInt64 = 0
        var linkeditVMSize: UInt64 = 0

        var cursor = headerSize
        let commandsEnd = min(data.count, headerSize + Int(sizeofcmds))
        guard Int(ncmds) <= 4096 else {
            throw WSKError(.invalidApplicationStructure, "Mach-O load command count is not plausible.")
        }
        for _ in 0..<Int(ncmds) {
            guard cursor + 8 <= commandsEnd else { break }
            let cmd = WSKByteOrder.readLE32(data, cursor) ?? 0
            let cmdsize = WSKByteOrder.readLE32(data, cursor + 4) ?? 0
            guard cmdsize >= 8, cursor + Int(cmdsize) <= commandsEnd else {
                throw WSKError(.invalidApplicationStructure, "Mach-O load command is malformed.", diagnosticDetail: "cmd \(cmd)")
            }
            switch cmd {
            case 0x19: // LC_SEGMENT_64
                if cmdsize >= 72 {
                    let nameBytes = data.subdata(in: (cursor + 8)..<(cursor + 24))
                    let name = String(bytes: nameBytes.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
                    if name == "__LINKEDIT" {
                        linkeditVMAddress = WSKByteOrder.readLE64(data, cursor + 24) ?? 0
                        linkeditVMSize = WSKByteOrder.readLE64(data, cursor + 32) ?? 0
                        linkeditFileOffset = WSKByteOrder.readLE64(data, cursor + 40) ?? 0
                        linkeditFileSize = WSKByteOrder.readLE64(data, cursor + 48) ?? 0
                    }
                }
            case 0x01: // LC_SEGMENT (32-bit)
                if cmdsize >= 56 {
                    let nameBytes = data.subdata(in: (cursor + 8)..<(cursor + 24))
                    let name = String(bytes: nameBytes.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
                    if name == "__LINKEDIT" {
                        linkeditVMAddress = UInt64(WSKByteOrder.readLE32(data, cursor + 24) ?? 0)
                        linkeditVMSize = UInt64(WSKByteOrder.readLE32(data, cursor + 28) ?? 0)
                        linkeditFileOffset = UInt64(WSKByteOrder.readLE32(data, cursor + 32) ?? 0)
                        linkeditFileSize = UInt64(WSKByteOrder.readLE32(data, cursor + 36) ?? 0)
                    }
                }
            case 0x1d: // LC_CODE_SIGNATURE
                if cmdsize >= 16 {
                    hasSignature = true
                    sigOffset = WSKByteOrder.readLE32(data, cursor + 8) ?? 0
                    sigSize = WSKByteOrder.readLE32(data, cursor + 12) ?? 0
                }
            case 0x21, 0x2c: // LC_ENCRYPTION_INFO(_64)
                if cmdsize >= 20 {
                    let cryptID = WSKByteOrder.readLE32(data, cursor + 16) ?? 0
                    if cryptID != 0 { isEncrypted = true }
                }
            case 0x1b: // LC_UUID
                if cmdsize >= 24 {
                    let bytes = data.subdata(in: (cursor + 8)..<(cursor + 24))
                    uuid = bytes.map { String(format: "%02X", $0) }.joined()
                }
            case 0x32: // LC_BUILD_VERSION
                if cmdsize >= 24 {
                    let rawPlatform = WSKByteOrder.readLE32(data, cursor + 8) ?? 0
                    platform = WSKPlatform(machOPlatform: Int(rawPlatform))
                    minOS = WSKVersion(packed: WSKByteOrder.readLE32(data, cursor + 12) ?? 0)
                    sdk = WSKVersion(packed: WSKByteOrder.readLE32(data, cursor + 16) ?? 0)
                }
            case 0x24, 0x25, 0x2f, 0x30: // LC_VERSION_MIN_*
                if cmdsize >= 16 {
                    let version = WSKVersion(packed: WSKByteOrder.readLE32(data, cursor + 8) ?? 0)
                    let sdkVersion = WSKVersion(packed: WSKByteOrder.readLE32(data, cursor + 12) ?? 0)
                    minOS = minOS ?? version
                    sdk = sdk ?? sdkVersion
                    let rawPlatform: Int
                    switch cmd {
                    case 0x24: rawPlatform = 1
                    case 0x25: rawPlatform = (architecture == .x86_64 || architecture == .i386) ? 7 : 2
                    case 0x2f: rawPlatform = (architecture == .x86_64 || architecture == .i386) ? 8 : 3
                    default: rawPlatform = (architecture == .x86_64 || architecture == .i386) ? 9 : 4
                    }
                    if platform == .other(0) {
                        platform = WSKPlatform(machOPlatform: rawPlatform)
                    }
                }
            default:
                break
            }
            cursor += Int(cmdsize)
        }

        if let expectedCPU, cpuType != expectedCPU.0 {
            throw WSKError(.invalidApplicationStructure, "Fat slice CPU type does not match its entry.")
        }
        return WSKMachOSlice(
            architecture: architecture,
            cpuType: cpuType,
            cpuSubtype: cpuSubtype,
            is64Bit: is64,
            fileType: fileType,
            platform: platform,
            minimumOSVersion: minOS,
            sdkVersion: sdk,
            hasCodeSignature: hasSignature,
            codeSignatureOffset: sigOffset,
            codeSignatureSize: sigSize,
            isEncrypted: isEncrypted,
            uuid: uuid,
            linkeditFileOffset: linkeditFileOffset,
            linkeditFileSize: linkeditFileSize,
            linkeditVMAddress: linkeditVMAddress,
            linkeditVMSize: linkeditVMSize,
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            headerOffset: sliceOffset,
            ncmds: ncmds,
            sizeofcmds: sizeofcmds
        )
    }
}

// MARK: - Inspector, architecture resolver, platform validator

public struct WSKExecutableInspection: Sendable {
    public let url: URL
    public let file: WSKMachOFile
    public var architectures: [WSKArchitecture] { file.architectures }
    public var platforms: [WSKPlatform] { file.decodedPlatforms }
    public var isSimulator: Bool { file.isSimulator }
    public var isEncrypted: Bool { file.isEncrypted }
    public var hasCodeSignature: Bool { file.slices.allSatisfy(\.hasCodeSignature) }
    public var minimumOSVersion: WSKVersion? {
        file.slices.compactMap(\.minimumOSVersion).max()
    }
    public var isWatchExecutable: Bool {
        file.slices.contains { $0.platform == .watchOS } && !isSimulator
    }
    public var isIOSExecutable: Bool {
        file.slices.contains { $0.platform == .iOS || $0.platform == .maccatalyst } && !isSimulator
    }
}

public enum WSKMachOInspector {
    public static func inspect(url: URL) throws -> WSKExecutableInspection {
        let file = try WSKMachOParser.parse(url: url)
        return WSKExecutableInspection(url: url, file: file)
    }
}

public enum WSKArchitectureResolver {
    public static func executableArchitectures(at url: URL) throws -> [WSKArchitecture] {
        try WSKMachOParser.parse(url: url).architectures
    }

    public static func watchDeviceSupport(in architectures: [WSKArchitecture]) -> [WSKArchitecture] {
        architectures.filter(\.isWatchDeviceArchitecture)
    }
}

public enum WSKPlatformValidator {
    public static func validateWatchExecutable(_ inspection: WSKExecutableInspection, bundleID: String? = nil) throws {
        if inspection.isSimulator {
            throw WSKError(
                .incorrectExecutablePlatform,
                "This is a simulator build and cannot be installed on a physical Apple Watch.",
                diagnosticDetail: inspection.platforms.map(\.name).joined(separator: ", "),
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform",
                recoverySuggestion: "Import a device build signed for watchOS."
            )
        }
        guard inspection.isWatchExecutable else {
            throw WSKError(
                .incorrectExecutablePlatform,
                "The executable is not built for watchOS.",
                diagnosticDetail: "Platforms: \(inspection.platforms.map(\.name).joined(separator: ", "))",
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform",
                recoverySuggestion: "Use a watchOS application produced by Xcode."
            )
        }
        guard !inspection.isEncrypted else {
            throw WSKError(
                .unsupportedFeature,
                "The executable is encrypted (App Store FairPlay) and cannot be re-signed.",
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform",
                recoverySuggestion: "Decrypt the application with the owner's authorization before signing."
            )
        }
        guard !WSKArchitectureResolver.watchDeviceSupport(in: inspection.architectures).isEmpty else {
            throw WSKError(
                .unsupportedArchitecture,
                "The executable has no architecture supported by Apple Watch hardware.",
                diagnosticDetail: inspection.architectures.map(\.name).joined(separator: ", "),
                affectedBundle: bundleID,
                failedOperation: "Validate executable architecture"
            )
        }
    }

    public static func validateIOSExecutable(_ inspection: WSKExecutableInspection, bundleID: String? = nil) throws {
        if inspection.isSimulator {
            throw WSKError(
                .incorrectExecutablePlatform,
                "This is a simulator build and cannot be installed on a physical iPhone.",
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform"
            )
        }
        guard inspection.isIOSExecutable else {
            throw WSKError(
                .incorrectExecutablePlatform,
                "The executable is not built for iOS.",
                diagnosticDetail: "Platforms: \(inspection.platforms.map(\.name).joined(separator: ", "))",
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform"
            )
        }
        guard !inspection.isEncrypted else {
            throw WSKError(.unsupportedFeature, "The executable is encrypted and cannot be re-signed.", affectedBundle: bundleID)
        }
    }
}

public enum WSKExecutableValidator {
    public static func validate(url: URL) throws -> WSKExecutableInspection {
        let inspection = try WSKMachOInspector.inspect(url: url)
        guard !inspection.file.slices.isEmpty else {
            throw WSKError(.invalidApplicationStructure, "Executable has no Mach-O slices.", diagnosticDetail: url.lastPathComponent)
        }
        let supported: Set<WSKPlatform> = [.iOS, .watchOS, .maccatalyst, .macOS, .tvOS, .visionOS]
        let hasSupported = inspection.platforms.contains { supported.contains($0) || $0.isSimulator }
        guard hasSupported else {
            throw WSKError(.unsupportedFeature, "Executable targets an unsupported platform.", diagnosticDetail: inspection.platforms.map(\.name).joined(separator: ", "))
        }
        return inspection
    }
}
