import Foundation
import USKNativeCore

// MARK: - Mach-O parser

public struct USKMachOSlice: Sendable, Equatable {
    public let architecture: USKArchitecture
    public let cpuType: UInt32
    public let cpuSubtype: UInt32
    public let is64Bit: Bool
    public let fileType: UInt32
    public let platform: USKPlatform
    public let minimumOSVersion: USKVersion?
    public let sdkVersion: USKVersion?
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

public struct USKMachOFile: Sendable, Equatable {
    public let url: URL?
    public let isFat: Bool
    public let slices: [USKMachOSlice]

    public var decodedPlatforms: [USKPlatform] {
        var seen: [USKPlatform] = []
        for slice in slices where !seen.contains(slice.platform) {
            seen.append(slice.platform)
        }
        return seen
    }

    public var architectures: [USKArchitecture] {
        slices.map(\.architecture)
    }

    public var isSimulator: Bool {
        slices.contains { $0.platform.isSimulator || $0.architecture.isSimulatorArchitecture }
    }

    public var isEncrypted: Bool {
        slices.contains { $0.isEncrypted }
    }
}

public enum USKMachOParser {
    private static let mhMagic: UInt32 = 0xfeedface
    private static let mhCigam: UInt32 = 0xcefaedfe
    private static let mhMagic64: UInt32 = 0xfeedfacf
    private static let mhCigam64: UInt32 = 0xcffaedfe
    // FAT_MAGIC values as seen when the first four bytes are read little-endian
    // (the on-disk fat header itself is big-endian).
    private static let fatMagic: UInt32 = 0xbebafeca
    private static let fatMagic64: UInt32 = 0xbfbafeca

    public static func parse(url: URL) throws -> USKMachOFile {
        let data = try USKFile.read(url)
        return try parse(data: data, url: url)
    }

    public static func parse(data: Data, url: URL? = nil) throws -> USKMachOFile {
        guard data.count >= 28 else {
            throw USKError(.invalidApplicationStructure, "File is too small to be a Mach-O executable.", diagnosticDetail: url?.lastPathComponent)
        }
        let firstLE = UInt32(data[data.startIndex])
            | (UInt32(data[data.startIndex + 1]) << 8)
            | (UInt32(data[data.startIndex + 2]) << 16)
            | (UInt32(data[data.startIndex + 3]) << 24)

        if firstLE == fatMagic || firstLE == fatMagic64 {
            let is64 = firstLE == fatMagic64
            guard let nfat = USKByteOrder.readBE32(data, 4), nfat > 0, nfat <= 64 else {
                throw USKError(.invalidApplicationStructure, "Fat Mach-O header is invalid.", diagnosticDetail: url?.lastPathComponent)
            }
            var slices: [USKMachOSlice] = []
            var cursor = 8
            for _ in 0..<Int(nfat) {
                let entrySize = is64 ? 32 : 20
                guard cursor + entrySize <= data.count else { break }
                // Fat arch entries are big-endian.
                let cpuType = USKByteOrder.readBE32(data, cursor) ?? 0
                let cpuSubtype = USKByteOrder.readBE32(data, cursor + 4) ?? 0
                let offset: UInt64
                let size: UInt64
                if is64 {
                    offset = UInt64(USKByteOrder.readLE32(data, cursor + 8) ?? 0)
                        | (UInt64(USKByteOrder.readLE32(data, cursor + 12) ?? 0) << 32)
                    size = UInt64(USKByteOrder.readLE32(data, cursor + 16) ?? 0)
                        | (UInt64(USKByteOrder.readLE32(data, cursor + 20) ?? 0) << 32)
                } else {
                    offset = UInt64(USKByteOrder.readBE32(data, cursor + 8) ?? 0)
                    size = UInt64(USKByteOrder.readBE32(data, cursor + 12) ?? 0)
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
                throw USKError(.invalidApplicationStructure, "Fat Mach-O has no usable slices.", diagnosticDetail: url?.lastPathComponent)
            }
            return USKMachOFile(url: url, isFat: true, slices: slices)
        }

        let slice = try parseThin(data, sliceOffset: 0, sliceSize: data.count, expectedCPU: nil)
        return USKMachOFile(url: url, isFat: false, slices: [slice])
    }

    private static func parseThin(
        _ data: Data,
        sliceOffset: Int,
        sliceSize: Int,
        expectedCPU: (UInt32, UInt32)?
    ) throws -> USKMachOSlice {
        guard data.count >= 28 else {
            throw USKError(.invalidApplicationStructure, "Mach-O slice is truncated.")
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
            throw USKError(.invalidApplicationStructure, "File has no Mach-O magic.", diagnosticDetail: String(format: "0x%08x", rawMagic))
        }
        let isLittleEndian = rawMagic == mhMagic || rawMagic == mhMagic64
        guard isLittleEndian else {
            // Apple device binaries are little-endian; big-endian files are unsupported.
            throw USKError(.unsupportedArchitecture, "Big-endian Mach-O binaries are not supported.")
        }

        let cpuType = USKByteOrder.readLE32(data, 4) ?? 0
        let cpuSubtype = USKByteOrder.readLE32(data, 8) ?? 0
        let fileType = USKByteOrder.readLE32(data, 12) ?? 0
        let ncmds = USKByteOrder.readLE32(data, 16) ?? 0
        let sizeofcmds = USKByteOrder.readLE32(data, 20) ?? 0
        let headerSize = is64 ? 32 : 28
        let architecture = USKArchitecture(cpuType: cpuType, cpuSubtype: cpuSubtype)

        var platform: USKPlatform = .other(0)
        var minOS: USKVersion?
        var sdk: USKVersion?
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
            throw USKError(.invalidApplicationStructure, "Mach-O load command count is not plausible.")
        }
        for _ in 0..<Int(ncmds) {
            guard cursor + 8 <= commandsEnd else { break }
            let cmd = USKByteOrder.readLE32(data, cursor) ?? 0
            let cmdsize = USKByteOrder.readLE32(data, cursor + 4) ?? 0
            guard cmdsize >= 8, cursor + Int(cmdsize) <= commandsEnd else {
                throw USKError(.invalidApplicationStructure, "Mach-O load command is malformed.", diagnosticDetail: "cmd \(cmd)")
            }
            switch cmd {
            case 0x19: // LC_SEGMENT_64
                if cmdsize >= 72 {
                    let nameBytes = data.subdata(in: (cursor + 8)..<(cursor + 24))
                    let name = String(bytes: nameBytes.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
                    if name == "__LINKEDIT" {
                        linkeditVMAddress = USKByteOrder.readLE64(data, cursor + 24) ?? 0
                        linkeditVMSize = USKByteOrder.readLE64(data, cursor + 32) ?? 0
                        linkeditFileOffset = USKByteOrder.readLE64(data, cursor + 40) ?? 0
                        linkeditFileSize = USKByteOrder.readLE64(data, cursor + 48) ?? 0
                    }
                }
            case 0x01: // LC_SEGMENT (32-bit)
                if cmdsize >= 56 {
                    let nameBytes = data.subdata(in: (cursor + 8)..<(cursor + 24))
                    let name = String(bytes: nameBytes.prefix(while: { $0 != 0 }), encoding: .utf8) ?? ""
                    if name == "__LINKEDIT" {
                        linkeditVMAddress = UInt64(USKByteOrder.readLE32(data, cursor + 24) ?? 0)
                        linkeditVMSize = UInt64(USKByteOrder.readLE32(data, cursor + 28) ?? 0)
                        linkeditFileOffset = UInt64(USKByteOrder.readLE32(data, cursor + 32) ?? 0)
                        linkeditFileSize = UInt64(USKByteOrder.readLE32(data, cursor + 36) ?? 0)
                    }
                }
            case 0x1d: // LC_CODE_SIGNATURE
                if cmdsize >= 16 {
                    hasSignature = true
                    sigOffset = USKByteOrder.readLE32(data, cursor + 8) ?? 0
                    sigSize = USKByteOrder.readLE32(data, cursor + 12) ?? 0
                }
            case 0x21, 0x2c: // LC_ENCRYPTION_INFO(_64)
                if cmdsize >= 20 {
                    let cryptID = USKByteOrder.readLE32(data, cursor + 16) ?? 0
                    if cryptID != 0 { isEncrypted = true }
                }
            case 0x1b: // LC_UUID
                if cmdsize >= 24 {
                    let bytes = data.subdata(in: (cursor + 8)..<(cursor + 24))
                    uuid = bytes.map { String(format: "%02X", $0) }.joined()
                }
            case 0x32: // LC_BUILD_VERSION
                if cmdsize >= 24 {
                    let rawPlatform = USKByteOrder.readLE32(data, cursor + 8) ?? 0
                    platform = USKPlatform(machOPlatform: Int(rawPlatform))
                    minOS = USKVersion(packed: USKByteOrder.readLE32(data, cursor + 12) ?? 0)
                    sdk = USKVersion(packed: USKByteOrder.readLE32(data, cursor + 16) ?? 0)
                }
            case 0x24, 0x25, 0x2f, 0x30: // LC_VERSION_MIN_*
                if cmdsize >= 16 {
                    let version = USKVersion(packed: USKByteOrder.readLE32(data, cursor + 8) ?? 0)
                    let sdkVersion = USKVersion(packed: USKByteOrder.readLE32(data, cursor + 12) ?? 0)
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
                        platform = USKPlatform(machOPlatform: rawPlatform)
                    }
                }
            default:
                break
            }
            cursor += Int(cmdsize)
        }

        if let expectedCPU, cpuType != expectedCPU.0 {
            throw USKError(.invalidApplicationStructure, "Fat slice CPU type does not match its entry.")
        }
        return USKMachOSlice(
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

public struct USKExecutableInspection: Sendable {
    public let url: URL
    public let file: USKMachOFile
    public var architectures: [USKArchitecture] { file.architectures }
    public var platforms: [USKPlatform] { file.decodedPlatforms }
    public var isSimulator: Bool { file.isSimulator }
    public var isEncrypted: Bool { file.isEncrypted }
    public var hasCodeSignature: Bool { file.slices.allSatisfy(\.hasCodeSignature) }
    public var minimumOSVersion: USKVersion? {
        file.slices.compactMap(\.minimumOSVersion).max()
    }
    public var isWatchExecutable: Bool {
        file.slices.contains { $0.platform == .watchOS } && !isSimulator
    }
    public var isIOSExecutable: Bool {
        file.slices.contains { $0.platform == .iOS || $0.platform == .maccatalyst } && !isSimulator
    }
}

public enum USKMachOInspector {
    public static func inspect(url: URL) throws -> USKExecutableInspection {
        let file = try USKMachOParser.parse(url: url)
        return USKExecutableInspection(url: url, file: file)
    }
}

public enum USKArchitectureResolver {
    public static func executableArchitectures(at url: URL) throws -> [USKArchitecture] {
        try USKMachOParser.parse(url: url).architectures
    }

    public static func watchDeviceSupport(in architectures: [USKArchitecture]) -> [USKArchitecture] {
        architectures.filter(\.isWatchDeviceArchitecture)
    }
}

public enum USKPlatformValidator {
    public static func validateWatchExecutable(_ inspection: USKExecutableInspection, bundleID: String? = nil) throws {
        if inspection.isSimulator {
            throw USKError(
                .incorrectExecutablePlatform,
                "This is a simulator build and cannot be installed on a physical Apple Watch.",
                diagnosticDetail: inspection.platforms.map(\.name).joined(separator: ", "),
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform",
                recoverySuggestion: "Import a device build signed for watchOS."
            )
        }
        guard inspection.isWatchExecutable else {
            throw USKError(
                .incorrectExecutablePlatform,
                "The executable is not built for watchOS.",
                diagnosticDetail: "Platforms: \(inspection.platforms.map(\.name).joined(separator: ", "))",
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform",
                recoverySuggestion: "Use a watchOS application produced by Xcode."
            )
        }
        guard !inspection.isEncrypted else {
            throw USKError(
                .unsupportedFeature,
                "The executable is encrypted (App Store FairPlay) and cannot be re-signed.",
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform",
                recoverySuggestion: "Decrypt the application with the owner's authorization before signing."
            )
        }
        guard !USKArchitectureResolver.watchDeviceSupport(in: inspection.architectures).isEmpty else {
            throw USKError(
                .unsupportedArchitecture,
                "The executable has no architecture supported by Apple Watch hardware.",
                diagnosticDetail: inspection.architectures.map(\.name).joined(separator: ", "),
                affectedBundle: bundleID,
                failedOperation: "Validate executable architecture"
            )
        }
    }

    public static func validateIOSExecutable(_ inspection: USKExecutableInspection, bundleID: String? = nil) throws {
        if inspection.isSimulator {
            throw USKError(
                .incorrectExecutablePlatform,
                "This is a simulator build and cannot be installed on a physical iPhone.",
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform"
            )
        }
        guard inspection.isIOSExecutable else {
            throw USKError(
                .incorrectExecutablePlatform,
                "The executable is not built for iOS.",
                diagnosticDetail: "Platforms: \(inspection.platforms.map(\.name).joined(separator: ", "))",
                affectedBundle: bundleID,
                failedOperation: "Validate executable platform"
            )
        }
        guard !inspection.isEncrypted else {
            throw USKError(.unsupportedFeature, "The executable is encrypted and cannot be re-signed.", affectedBundle: bundleID)
        }
    }
}

public enum USKExecutableValidator {
    public static func validate(url: URL) throws -> USKExecutableInspection {
        let inspection = try USKMachOInspector.inspect(url: url)
        guard !inspection.file.slices.isEmpty else {
            throw USKError(.invalidApplicationStructure, "Executable has no Mach-O slices.", diagnosticDetail: url.lastPathComponent)
        }
        let supported: Set<USKPlatform> = [.iOS, .watchOS, .maccatalyst, .macOS, .tvOS, .visionOS]
        let hasSupported = inspection.platforms.contains { supported.contains($0) || $0.isSimulator }
        guard hasSupported else {
            throw USKError(.unsupportedFeature, "Executable targets an unsupported platform.", diagnosticDetail: inspection.platforms.map(\.name).joined(separator: ", "))
        }
        return inspection
    }
}
