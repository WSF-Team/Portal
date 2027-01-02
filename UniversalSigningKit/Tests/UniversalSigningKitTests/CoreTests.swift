import XCTest
@testable import UniversalSigningKit

final class MachOTests: XCTestCase {
    func testParsesWatchPlatformArchitectureAndVersion() throws {
        let dir = try Fixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("WatchApp")
        try Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32, minOS: USKVersion(major: 9, minor: 1)).write(to: url)

        let inspection = try USKMachOInspector.inspect(url: url)
        XCTAssertFalse(inspection.isSimulator)
        XCTAssertTrue(inspection.isWatchExecutable)
        XCTAssertEqual(inspection.platforms, [.watchOS])
        XCTAssertEqual(inspection.architectures, [.arm64_32])
        XCTAssertEqual(inspection.minimumOSVersion, USKVersion(major: 9, minor: 1))
        XCTAssertTrue(inspection.hasCodeSignature)
        try USKPlatformValidator.validateWatchExecutable(inspection, bundleID: "com.test.watch")
    }

    func testDetectsSimulatorPlatform() throws {
        let dir = try Fixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("WatchSim")
        try Fixtures.makeMachO(platform: .watchOSSimulator, arch: .x86_64).write(to: url)

        let inspection = try USKMachOInspector.inspect(url: url)
        XCTAssertTrue(inspection.isSimulator)
        XCTAssertThrowsError(try USKPlatformValidator.validateWatchExecutable(inspection)) { error in
            XCTAssertEqual((error as? USKError)?.category, .incorrectExecutablePlatform)
        }
    }

    func testDetectsEncryptedExecutable() throws {
        let dir = try Fixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Encrypted")
        try Fixtures.makeMachO(platform: .watchOS, encrypted: true).write(to: url)
        let inspection = try USKMachOInspector.inspect(url: url)
        XCTAssertTrue(inspection.isEncrypted)
        XCTAssertThrowsError(try USKPlatformValidator.validateWatchExecutable(inspection)) { error in
            XCTAssertEqual((error as? USKError)?.category, .unsupportedFeature)
        }
    }

    func testRejectsNonMachOData() {
        let data = Data("not a binary at all, just text padding....".utf8)
        XCTAssertThrowsError(try USKMachOParser.parse(data: data)) { error in
            XCTAssertEqual((error as? USKError)?.category, .invalidApplicationStructure)
        }
    }

    func testArchitectureResolver() throws {
        let dir = try Fixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("arm64_32")
        try Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32).write(to: url)
        let archs = try USKArchitectureResolver.executableArchitectures(at: url)
        XCTAssertEqual(archs, [.arm64_32])
        XCTAssertFalse(USKArchitectureResolver.watchDeviceSupport(in: [.x86_64]).contains(.x86_64))
    }
}
