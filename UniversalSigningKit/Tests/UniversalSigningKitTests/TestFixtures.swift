import Foundation
import USKNativeCore
@testable import UniversalSigningKit

enum Fixtures {
    struct CPU {
        let type: UInt32
        let subtype: UInt32
    }

    static func cpu(for arch: USKArchitecture) -> CPU {
        switch arch {
        case .arm64: return CPU(type: 0x0100000C, subtype: 0)
        case .arm64e: return CPU(type: 0x0100000C, subtype: 2)
        case .arm64_32: return CPU(type: 0x0200000C, subtype: 0)
        case .armv7k: return CPU(type: 12, subtype: 12)
        case .x86_64: return CPU(type: 0x01000007, subtype: 3)
        default: return CPU(type: 0x0100000C, subtype: 0)
        }
    }

    static func platformInt(_ platform: USKPlatform) -> UInt32 {
        switch platform {
        case .iOS: return 2
        case .tvOS: return 3
        case .visionOS: return 11
        case .watchOS: return 4
        case .watchOSSimulator: return 9
        case .visionOSSimulator: return 12
        case .iOSSimulator: return 7
        default: return 2
        }
    }

    /// Builds a minimal little-endian 64-bit Mach-O executable with an
    /// existing LC_CODE_SIGNATURE region at offset 0x1000.
    static func makeMachO(
        platform: USKPlatform,
        arch: USKArchitecture = .arm64,
        fileType: UInt32 = 2,
        minOS: USKVersion = USKVersion(major: 9, minor: 0),
        encrypted: Bool = false
    ) -> Data {
        let cpuInfo = cpu(for: arch)
        var commands = Data()

        func appendSegment64(name: String, vmaddr: UInt64, vmsize: UInt64, fileoff: UInt64, filesize: UInt64, maxprot: UInt32, initprot: UInt32) {
            var cmd = Data()
            cmd.appendLE32(0x19)
            cmd.appendLE32(72)
            var nameBytes = Data(name.utf8)
            nameBytes.append(Data(count: max(0, 16 - nameBytes.count)))
            cmd.append(nameBytes.prefix(16))
            cmd.appendLE64(vmaddr)
            cmd.appendLE64(vmsize)
            cmd.appendLE64(fileoff)
            cmd.appendLE64(filesize)
            cmd.appendLE32(maxprot)
            cmd.appendLE32(initprot)
            cmd.appendLE32(0) // nsects
            cmd.appendLE32(0) // flags
            commands.append(cmd)
        }

        appendSegment64(name: "__TEXT", vmaddr: 0x1_0000_0000, vmsize: 0x4000, fileoff: 0, filesize: 0x1000, maxprot: 5, initprot: 5)
        appendSegment64(name: "__LINKEDIT", vmaddr: 0x1_0000_4000, vmsize: 0x4000, fileoff: 0x1000, filesize: 0x100, maxprot: 1, initprot: 1)

        var build = Data()
        build.appendLE32(0x32)
        build.appendLE32(24)
        build.appendLE32(platformInt(platform))
        build.appendLE32(minOS.packed)
        build.appendLE32(minOS.packed)
        build.appendLE32(0)
        commands.append(build)

        var sig = Data()
        sig.appendLE32(0x1D)
        sig.appendLE32(16)
        sig.appendLE32(0x1000)
        sig.appendLE32(0x100)
        commands.append(sig)

        if encrypted {
            var enc = Data()
            enc.appendLE32(0x2C)
            enc.appendLE32(24)
            enc.appendLE32(0x100)
            enc.appendLE32(0x200)
            enc.appendLE32(1)
            enc.appendLE32(0)
            commands.append(enc)
        }

        var data = Data()
        data.appendLE32(0xFEEDFACF)
        data.appendLE32(cpuInfo.type)
        data.appendLE32(cpuInfo.subtype)
        data.appendLE32(fileType)
        data.appendLE32(UInt32(encrypted ? 5 : 4))
        data.appendLE32(UInt32(commands.count))
        data.appendLE32(0)
        data.appendLE32(0)
        data.append(commands)
        data.append(Data(repeating: 0xAA, count: 0x1000 - data.count))
        data.append(Data(repeating: 0xBB, count: 0x100))
        return data
    }

    /// Builds a 32-bit fat (universal) container from thin slices.
    static func makeFat(thin: [(cpu: CPU, data: Data)]) -> Data {
        var fat = Data()
        fat.appendBE32(0xCAFEBABE)
        fat.appendBE32(UInt32(thin.count))
        let headerSize = 8 + 20 * thin.count
        var cursor = (headerSize + 0x3FFF) & ~0x3FFF
        var entries = Data()
        var payload = Data()
        for item in thin {
            entries.appendBE32(item.cpu.type)
            entries.appendBE32(item.cpu.subtype)
            entries.appendBE32(UInt32(cursor))
            entries.appendBE32(UInt32(item.data.count))
            entries.appendBE32(UInt32(14)) // 2^14 alignment
            let pad = cursor - (headerSize + payload.count)
            if pad > 0 { payload.append(Data(count: pad)) }
            payload.append(item.data)
            cursor = (cursor + item.data.count + 0x3FFF) & ~0x3FFF
        }
        fat.append(entries)
        // `payload` already starts with the pad from headerSize to the first
        // aligned slice offset.
        fat.append(payload)
        return fat
    }

    static func writeBundle(
        at url: URL,
        info: [String: Any],
        executableName: String,
        executableData: Data,
        resources: [String: Data] = [:]
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plistData.write(to: url.appendingPathComponent("Info.plist"))
        try executableData.write(to: url.appendingPathComponent(executableName))
        for (name, data) in resources {
            let target = url.appendingPathComponent(name)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
        }
    }

    static func makeTempDirectory(prefix: String = "USKTest") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func watchInfo(bundleID: String = "com.example.app.watchkitapp", executable: String = "WatchApp", companion: String? = nil, minOS: String = "9.0", watchOnly: Bool = false) -> [String: Any] {
        var info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": executable,
            "CFBundleName": "WatchApp",
            "CFBundleDisplayName": "Watch App",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "CFBundleSupportedPlatforms": ["WatchOS"],
            "MinimumOSVersion": minOS,
            "WKApplication": true
        ]
        if let companion { info["WKCompanionAppBundleIdentifier"] = companion }
        if watchOnly { info["WKWatchOnly"] = true }
        return info
    }

    static func iosAppInfo(bundleID: String = "com.example.app", executable: String = "App") -> [String: Any] {
        [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": executable,
            "CFBundleName": "App",
            "CFBundleDisplayName": "App",
            "CFBundleShortVersionString": "2.0",
            "CFBundleVersion": "20",
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
            "MinimumOSVersion": "16.0"
        ]
    }

    static func makeProfile(
        uuid: String = UUID().uuidString,
        name: String = "Test Profile",
        team: String = "ABCDE12345",
        applicationIdentifier: String = "ABCDE12345.com.example.app",
        expiration: Date = Date().addingTimeInterval(86_400 * 30),
        devices: [String]? = ["DEVICE-IPHONE", "DEVICE-WATCH"],
        provisionsAllDevices: Bool = false,
        certificates: [Data] = [Data("CERT".utf8)],
        getTaskAllow: Bool = true
    ) -> USKProvisioningProfile {
        var entitlements: USKEntitlementDictionary = [
            "application-identifier": .string(applicationIdentifier),
            "com.apple.developer.team-identifier": .string(team),
            "keychain-access-groups": .array([.string("\(team).*")]),
            "get-task-allow": .bool(getTaskAllow)
        ]
        entitlements["aps-environment"] = .string("development")
        return USKProvisioningProfile(
            uuid: uuid,
            name: name,
            appIDName: "Test",
            teamIdentifiers: [team],
            teamName: "Test Team",
            applicationIdentifierPrefix: [team],
            creationDate: Date().addingTimeInterval(-3600),
            expirationDate: expiration,
            platforms: ["iOS"],
            provisionedDevices: devices,
            provisionsAllDevices: provisionsAllDevices,
            developerCertificates: certificates,
            entitlements: entitlements,
            isXcodeManaged: false,
            timeToLive: 30,
            rawData: Data("PROFILE".utf8)
        )
    }

    static func profilePlistData(_ info: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
