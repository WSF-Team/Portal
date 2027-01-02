import XCTest
@testable import WatchSigningKit

final class ArchiveAndPackageTests: XCTestCase {
    func testArchiveRoundTripStoredAndDeflated() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKZip")
        defer { try? FileManager.default.removeItem(at: dir) }
        let payload = dir.appendingPathComponent("Payload/App.app", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        let big = Data(repeating: 0x41, count: 5000)
        try big.write(to: payload.appendingPathComponent("repeat.txt"))
        try Data("small".utf8).write(to: payload.appendingPathComponent("small.txt"))

        let zip = dir.appendingPathComponent("archive.ipa")
        let count = try WSKArchiveWriter.write(rootDirectory: dir.appendingPathComponent("Payload"), archivePrefix: "Payload", to: zip)
        XCTAssertEqual(count, 2)

        let report = try WSKArchiveValidator.validate(url: zip)
        XCTAssertEqual(report.entryCount, 2)
        XCTAssertTrue(report.paths.contains("Payload/App.app/repeat.txt"))

        let out = dir.appendingPathComponent("Out", isDirectory: true)
        let written = try WSKArchiveExtractor().extract(archive: zip, into: out)
        XCTAssertEqual(written.count, 2)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("Payload/App.app/repeat.txt")), big)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent("Payload/App.app/small.txt")), Data("small".utf8))
    }

    func testArchiveRejectsPathTraversal() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKZipTraversal")
        defer { try? FileManager.default.removeItem(at: dir) }
        let zip = dir.appendingPathComponent("evil.ipa")
        try buildRawZip(entries: [("../evil.txt", Data("evil".utf8))]).write(to: zip)
        XCTAssertThrowsError(try WSKArchiveValidator.validate(url: zip)) { error in
            XCTAssertEqual((error as? WSKError)?.category, .invalidArchive)
        }
        let out = dir.appendingPathComponent("Out", isDirectory: true)
        do {
            _ = try WSKArchiveExtractor().extract(archive: zip, into: out)
            XCTFail("Extraction of a traversal archive must fail")
        } catch {
            XCTAssertEqual((error as? WSKError)?.category, .invalidArchive)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("evil.txt").path))
    }

    func testArchiveRejectsBadCRC() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKZipCRC")
        defer { try? FileManager.default.removeItem(at: dir) }
        let zip = dir.appendingPathComponent("bad.ipa")
        var data = buildRawZip(entries: [("file.txt", Data("content".utf8))])
        // Corrupt the file content after the local header (offset 30+8).
        data[30 + 8] ^= 0xFF
        try data.write(to: zip)
        let reader = try WSKArchiveReader(url: zip)
        XCTAssertEqual(reader.allEntries.count, 1)
        let out = dir.appendingPathComponent("Out", isDirectory: true)
        XCTAssertThrowsError(try WSKArchiveExtractor().extract(archive: zip, into: out))
    }

    func testPackageClassificationAndImportRejectsMissingWatch() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKImport")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Payload/Plain.app", isDirectory: true)
        try Fixtures.writeBundle(at: app, info: Fixtures.iosAppInfo(), executableName: "App", executableData: Fixtures.makeMachO(platform: .iOS))

        let ipa = dir.appendingPathComponent("plain.ipa")
        _ = try WSKArchiveWriter.write(rootDirectory: dir.appendingPathComponent("Payload"), archivePrefix: "Payload", to: ipa)
        let kind = try WSKPackageClassifier.classify(fileURL: ipa)
        XCTAssertEqual(kind, .iosApplication)

        let manager = WSKPackageManager()
        do {
            _ = try await manager.importPackage(at: ipa)
            XCTFail("An app without a watchOS app must be rejected")
        } catch {
            XCTAssertEqual((error as? WSKError)?.category, .invalidApplicationStructure)
        }
    }

    func testImportAndClassifyCompanionPackage() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKImportCompanion")
        defer { try? FileManager.default.removeItem(at: dir) }
        let payloadParent = dir
        let app = payloadParent.appendingPathComponent("Payload/App.app", isDirectory: true)
        try Fixtures.writeBundle(at: app, info: Fixtures.iosAppInfo(), executableName: "App", executableData: Fixtures.makeMachO(platform: .iOS))
        let watch = app.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(at: watch, info: Fixtures.watchInfo(companion: "com.example.app"), executableName: "WatchApp", executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32))

        let ipa = dir.appendingPathComponent("companion.ipa")
        _ = try WSKArchiveWriter.write(rootDirectory: payloadParent.appendingPathComponent("Payload"), archivePrefix: "Payload", to: ipa)
        let manager = WSKPackageManager()
        let imported = try await manager.importPackage(at: ipa)
        XCTAssertEqual(imported.metadata.packageKind, .iosWithWatchApplication)
        XCTAssertEqual(imported.metadata.watchBundleIdentifier, "com.example.app.watchkitapp")
        XCTAssertEqual(imported.graph.watchBundleID, "com.example.app.watchkitapp")
        XCTAssertTrue(imported.metadata.watchArchitectures.contains("arm64_32"))
        let plan = WSKSigningPlanBuilder.makePlan(graph: imported.graph, configuration: WSKSigningConfiguration())
        XCTAssertEqual(plan.steps.last?.bundleIdentifier, "com.example.app")
        XCTAssertEqual(plan.steps.first?.bundleIdentifier, "com.example.app.watchkitapp")
    }

    func testSimulatorPackageRejected() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKSim")
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Payload/Sim.app", isDirectory: true)
        try Fixtures.writeBundle(at: app, info: Fixtures.iosAppInfo(), executableName: "App", executableData: Fixtures.makeMachO(platform: .iOSSimulator, arch: .x86_64))
        let watch = app.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(at: watch, info: Fixtures.watchInfo(companion: "com.example.app"), executableName: "WatchApp", executableData: Fixtures.makeMachO(platform: .watchOSSimulator, arch: .x86_64))
        let ipa = dir.appendingPathComponent("sim.ipa")
        _ = try WSKArchiveWriter.write(rootDirectory: dir.appendingPathComponent("Payload"), archivePrefix: "Payload", to: ipa)

        let manager = WSKPackageManager()
        do {
            _ = try await manager.importPackage(at: ipa)
            XCTFail("Simulator packages must be rejected")
        } catch let error as WSKError {
            XCTAssertTrue(error.category == .incorrectExecutablePlatform || error.category == .invalidApplicationStructure)
        }
    }

    func testCorruptedArchiveRejected() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "WSKCorrupt")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("corrupt.ipa")
        try Data("this is not a zip".utf8).write(to: url)
        XCTAssertThrowsError(try WSKArchiveValidator.validate(url: url)) { error in
            XCTAssertEqual((error as? WSKError)?.category, .invalidArchive)
        }
    }

    // MARK: Raw ZIP builder for adversarial tests (stored entries only)

    private func buildRawZip(entries: [(name: String, data: Data)]) -> Data {
        var output = Data()
        var central = Data()
        var offset: UInt32 = 0
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = WSKHash.crc32(entry.data)
            var local = Data()
            local.appendLE32(0x0403_4b50)
            local.appendLE16(20)
            local.appendLE16(0x0800)
            local.appendLE16(0)
            local.appendLE16(0)
            local.appendLE16(0)
            local.appendLE32(crc)
            local.appendLE32(UInt32(entry.data.count))
            local.appendLE32(UInt32(entry.data.count))
            local.appendLE16(UInt16(nameData.count))
            local.appendLE16(0)
            local.append(nameData)
            output.append(local)
            output.append(entry.data)
            offset += UInt32(local.count + entry.data.count)

            central.appendLE32(0x0201_4b50)
            central.appendLE16(20)
            central.appendLE16(20)
            central.appendLE16(0x0800)
            central.appendLE16(0)
            central.appendLE16(0)
            central.appendLE16(0)
            central.appendLE32(crc)
            central.appendLE32(UInt32(entry.data.count))
            central.appendLE32(UInt32(entry.data.count))
            central.appendLE16(UInt16(nameData.count))
            central.appendLE16(0)
            central.appendLE16(0)
            central.appendLE16(0)
            central.appendLE16(0)
            central.appendLE32(0)
            central.appendLE32(offset - UInt32(local.count + entry.data.count))
            central.append(nameData)
        }
        let centralOffset = offset
        output.append(central)
        var eocd = Data()
        eocd.appendLE32(0x0605_4b50)
        eocd.appendLE16(0)
        eocd.appendLE16(0)
        eocd.appendLE16(UInt16(entries.count))
        eocd.appendLE16(UInt16(entries.count))
        eocd.appendLE32(UInt32(central.count))
        eocd.appendLE32(centralOffset)
        eocd.appendLE16(0)
        output.append(eocd)
        return output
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
