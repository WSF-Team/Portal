import XCTest
@testable import WatchSigningKit

final class MachOTests: XCTestCase {
    func testParsesWatchPlatformArchitectureAndVersion() throws {
        let dir = try Fixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("WatchApp")
        try Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32, minOS: WSKVersion(major: 9, minor: 1)).write(to: url)

        let inspection = try WSKMachOInspector.inspect(url: url)
        XCTAssertFalse(inspection.isSimulator)
        XCTAssertTrue(inspection.isWatchExecutable)
        XCTAssertEqual(inspection.platforms, [.watchOS])
        XCTAssertEqual(inspection.architectures, [.arm64_32])
        XCTAssertEqual(inspection.minimumOSVersion, WSKVersion(major: 9, minor: 1))
        XCTAssertTrue(inspection.hasCodeSignature)
        try WSKPlatformValidator.validateWatchExecutable(inspection, bundleID: "com.test.watch")
    }

    func testDetectsSimulatorPlatform() throws {
        let dir = try Fixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("WatchSim")
        try Fixtures.makeMachO(platform: .watchOSSimulator, arch: .x86_64).write(to: url)

        let inspection = try WSKMachOInspector.inspect(url: url)
        XCTAssertTrue(inspection.isSimulator)
        XCTAssertThrowsError(try WSKPlatformValidator.validateWatchExecutable(inspection)) { error in
            XCTAssertEqual((error as? WSKError)?.category, .incorrectExecutablePlatform)
        }
    }

    func testDetectsEncryptedExecutable() throws {
        let dir = try Fixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Encrypted")
        try Fixtures.makeMachO(platform: .watchOS, encrypted: true).write(to: url)
        let inspection = try WSKMachOInspector.inspect(url: url)
        XCTAssertTrue(inspection.isEncrypted)
        XCTAssertThrowsError(try WSKPlatformValidator.validateWatchExecutable(inspection)) { error in
            XCTAssertEqual((error as? WSKError)?.category, .unsupportedFeature)
        }
    }

    func testRejectsNonMachOData() {
        let data = Data("not a binary at all, just text padding....".utf8)
        XCTAssertThrowsError(try WSKMachOParser.parse(data: data)) { error in
            XCTAssertEqual((error as? WSKError)?.category, .invalidApplicationStructure)
        }
    }

    func testArchitectureResolver() throws {
        let dir = try Fixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("arm64_32")
        try Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32).write(to: url)
        let archs = try WSKArchitectureResolver.executableArchitectures(at: url)
        XCTAssertEqual(archs, [.arm64_32])
        XCTAssertFalse(WSKArchitectureResolver.watchDeviceSupport(in: [.x86_64]).contains(.x86_64))
    }
}
