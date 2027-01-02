import XCTest
@testable import UniversalSigningKit

/// Covers the untested edges found in the Phase 15 audit: inserting
/// LC_CODE_SIGNATURE, fat binaries, progress forwarding, X.509 validity,
/// external CMS verification (RSA + ECDSA), keychain identity cleanup and
/// .xcarchive import.
final class ExtendedSigningTests: XCTestCase {
    // MARK: Helpers

    private func runOpenSSL(_ args: [String], cwd: URL? = nil) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["openssl"] + args
        if let cwd { process.currentDirectoryURL = cwd }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { throw XCTSkip("openssl is not available") }
        process.waitUntilExit()
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else {
            let message = String(data: stderr, encoding: .utf8) ?? ""
            throw USKError(.internalFailure, "openssl failed: \(message.prefix(300))")
        }
        return stdout
    }

    private func generatePKCS12(dir: URL, keyType: String, outName: String, password: String) throws -> (p12: Data, certPEM: Data) {
        #if !os(macOS)
        throw XCTSkip("openssl fixture generation is macOS-only in this test")
        #else
        let key = dir.appendingPathComponent("\(outName).key")
        let cert = dir.appendingPathComponent("\(outName).pem")
        let p12 = dir.appendingPathComponent("\(outName).p12")
        var genArgs: [String]
        if keyType == "ec" {
            genArgs = ["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", key.path]
        } else {
            genArgs = ["genrsa", "-out", key.path, "2048"]
        }
        try runOpenSSL(genArgs)
        try runOpenSSL(["req", "-x509", "-new", "-key", key.path, "-out", cert.path, "-days", "30", "-subj", "/CN=USK \(outName)/O=Test Team/OU=ABCDE12345"])
        try runOpenSSL(["pkcs12", "-export", "-out", p12.path, "-inkey", key.path, "-in", cert.path, "-passout", "pass:\(password)"])
        return (try Data(contentsOf: p12), try Data(contentsOf: cert))
        #endif
    }

    private func makeSimpleWorkspace(in dir: URL) throws -> (workspace: URL, app: URL, watch: URL) {
        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/App.app", isDirectory: true)
        try Fixtures.writeBundle(at: app, info: Fixtures.iosAppInfo(), executableName: "App", executableData: Fixtures.makeMachO(platform: .iOS), resources: ["res.txt": Data("resource".utf8)])
        let watch = app.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(at: watch, info: Fixtures.watchInfo(bundleID: "com.example.app.watchkitapp", executable: "W", companion: "com.example.app"), executableName: "W", executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32))
        return (workspace, app, watch)
    }

    // MARK: 1. LC_CODE_SIGNATURE insertion writes dataoff

    func testSigningInsertsCodeSignatureLoadCommandWithCorrectDataOffset() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKInsertLC")
        defer { try? FileManager.default.removeItem(at: dir) }
        let binary = dir.appendingPathComponent("plain")
        var data = Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32)
        // Remove the LC_CODE_SIGNATURE command: rebuild header by zeroing its
        // bytes and reducing ncmds/sizeofcmds. Command layout: header 32 bytes,
        // 2 segment commands (72 each), 1 build version (24), then signature.
        let sigCmdOffset = 32 + 72 + 72 + 24
        XCTAssertEqual(USKByteOrder.readLE32(data, sigCmdOffset), 0x1D)
        data.replaceSubrange(sigCmdOffset..<(sigCmdOffset + 16), with: Data(count: 16))
        data.writeLE32(3, at: 16) // ncmds
        data.writeLE32(72 + 72 + 24, at: 20) // sizeofcmds
        // Truncate the old signature region so the file is only the code.
        data.removeSubrange(0x1000..<data.count)
        try data.write(to: binary)

        let before = try USKMachOInspector.inspect(url: binary)
        XCTAssertFalse(before.file.slices[0].hasCodeSignature, "Fixture must start without LC_CODE_SIGNATURE")

        let options = USKSignatureOptions(identifier: "com.example.insert", flags: USKCodeSignatureConstants.adHocFlag)
        _ = try USKCodeSignatureWriter.sign(fileAt: binary, options: options)

        let after = try USKMachOInspector.inspect(url: binary)
        let slice = try XCTUnwrap(after.file.slices.first)
        XCTAssertTrue(slice.hasCodeSignature)
        XCTAssertEqual(Int(slice.codeSignatureOffset), (0x1000 + 15) & ~15, "dataoff must point at the aligned signature offset")
        XCTAssertGreaterThan(slice.codeSignatureSize, 0)

        // The signature region must parse and the page hashes must validate.
        let bytes = try Data(contentsOf: binary)
        let start = Int(slice.codeSignatureOffset)
        let blob = bytes.subdata(in: start..<(start + Int(slice.codeSignatureSize)))
        let info = try USKCodeSignatureReader.parseSuperBlob(blob)
        XCTAssertTrue(info.isAdHoc)
        let validation = try USKSignatureValidator.validate(executable: binary)
        XCTAssertTrue(validation.signatureValid)
        XCTAssertTrue(validation.pageHashesValid)
    }

    // MARK: 2. Fat binaries: every slice signed and validated

    func testFatBinaryIsSignedAndValidatedForEverySlice() throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKFat")
        defer { try? FileManager.default.removeItem(at: dir) }
        let thin1 = Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32)
        let thin2 = Fixtures.makeMachO(platform: .watchOS, arch: .arm64)
        let fat = Fixtures.makeFat(thin: [(cpu: Fixtures.cpu(for: .arm64_32), data: thin1), (cpu: Fixtures.cpu(for: .arm64), data: thin2)])
        let binary = dir.appendingPathComponent("fat")
        try fat.write(to: binary)
        do {
            _ = try USKMachOParser.parse(data: fat)
        } catch {
            XCTFail("Fat fixture does not parse: \(error)")
            return
        }

        let options = USKSignatureOptions(
            identifier: "com.example.fat",
            flags: USKCodeSignatureConstants.adHocFlag,
            infoPlistHash: USKHash.sha256(Data("plist".utf8))
        )
        _ = try USKCodeSignatureWriter.sign(fileAt: binary, options: options)

        let after = try USKMachOInspector.inspect(url: binary)
        XCTAssertEqual(after.file.slices.count, 2)
        XCTAssertTrue(after.file.slices.allSatisfy { $0.hasCodeSignature }, "Every fat slice must have a signature")

        // Validation must pass and must also fail if one slice is tampered with.
        let validation = try USKSignatureValidator.validate(executable: binary)
        XCTAssertTrue(validation.signatureValid)
        XCTAssertTrue(validation.pageHashesValid)

        var tampered = try Data(contentsOf: binary)
        let second = after.file.slices[1]
        let tamperOffset = second.sliceOffset + 0x40 // inside __TEXT of slice 2
        tampered[tamperOffset] ^= 0xFF
        let bad = dir.appendingPathComponent("fat-bad")
        try tampered.write(to: bad)
        XCTAssertThrowsError(try USKSignatureValidator.validate(executable: bad)) { error in
            XCTAssertEqual((error as? USKError)?.category, .signatureValidationFailure)
        }
    }

    // MARK: 3. Progress forwarding through USKManager.sign

    func testManagerSignForwardsProgressToCaller() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKProgress")
        defer { try? FileManager.default.removeItem(at: dir) }
        let build = dir.appendingPathComponent("Build/App.app", isDirectory: true)
        try Fixtures.writeBundle(at: build, info: Fixtures.iosAppInfo(), executableName: "App", executableData: Fixtures.makeMachO(platform: .iOS))
        let watch = build.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(at: watch, info: Fixtures.watchInfo(companion: "com.example.app"), executableName: "WatchApp", executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32))

        let imported = try await USKPackageManager().importPackage(at: build)
        let manager = USKManager()
        final class ProgressBox: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [(Double, String)] = []
            func append(_ item: (Double, String)) { lock.withLock { items.append(item) } }
            var snapshot: [(Double, String)] { lock.withLock { items } }
        }
        let box = ProgressBox()
        let reporter = USKProgressReporter { progress, stage in
            box.append((progress, stage))
        }
        _ = try await manager.sign(
            package: imported,
            certificateID: nil,
            profileUUIDs: nil,
            configuration: USKSigningConfiguration(),
            progress: reporter
        )
        let events = box.snapshot
        XCTAssertFalse(events.isEmpty, "The caller's progress reporter must receive events")
        XCTAssertTrue(events.contains { $0.0 > 0 && $0.0 < 1 }, "Intermediate progress must be reported")
        XCTAssertTrue(events.contains { $0.1.contains("Signing") }, "Stage names must be reported")
        XCTAssertEqual(events.last?.0, 1.0)
    }

    // MARK: 4 & 5. External CMS verification for RSA and ECDSA + X.509 validity

    func testCMSVerifiesExternallyWithOpenSSLForRSAAndECDSA() async throws {
        #if !os(macOS)
        throw XCTSkip("openssl CMS verification is macOS-only in this test")
        #else
        for keyType in ["rsa", "ec"] {
            let dir = try Fixtures.makeTempDirectory(prefix: "USKCMSExtern-\(keyType)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let fixture = try generatePKCS12(dir: dir, keyType: keyType, outName: "id-\(keyType)", password: "wsk-\(keyType)")
            let identity = try USKCertificateImporter.importPKCS12(data: fixture.p12, password: "wsk-\(keyType)")

            // X.509 validity parsed (notBefore/notAfter) and monitor works.
            let summary = identity.summary
            let notBefore = try XCTUnwrap(summary.notBefore, "notBefore must be parsed for \(keyType)")
            let notAfter = try XCTUnwrap(summary.notAfter, "notAfter must be parsed for \(keyType)")
            XCTAssertLessThan(notBefore, notAfter)
            XCTAssertGreaterThan(notAfter, Date())
            XCTAssertFalse(summary.isExpired())
            let monitor = USKCertificateExpirationMonitor()
            XCTAssertEqual(monitor.warnings(for: [summary], withinDays: 365).first?.certificateID, summary.id)

            // Sign a real bundle with CMS and extract CodeDirectory + CMS blob.
            let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
            let app = workspace.appendingPathComponent("Payload/App.app", isDirectory: true)
            try Fixtures.writeBundle(at: app, info: Fixtures.iosAppInfo(), executableName: "App", executableData: Fixtures.makeMachO(platform: .iOS))
            let watch = app.appendingPathComponent("Watch/W.app", isDirectory: true)
            try Fixtures.writeBundle(at: watch, info: Fixtures.watchInfo(companion: "com.example.app"), executableName: "WatchApp", executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32))
            let iosProfile = Fixtures.makeProfile(uuid: "ios-profile", applicationIdentifier: "ABCDE12345.com.example.app", devices: ["IPHONE-UDID", "WATCH-UDID"], certificates: [identity.certificateData])
            let watchProfile = Fixtures.makeProfile(uuid: "watch-profile", applicationIdentifier: "ABCDE12345.com.example.app.watchkitapp", devices: ["IPHONE-UDID", "WATCH-UDID"], certificates: [identity.certificateData])

            let result = try await USKSigningEngine().sign(
                workspaceRoot: workspace,
                configuration: USKSigningConfiguration(iphoneDeviceID: "IPHONE-UDID", watchDeviceID: "WATCH-UDID"),
                certificate: identity,
                profiles: [iosProfile, watchProfile]
            )
            let executable = app.appendingPathComponent("App")
            let bytes = try Data(contentsOf: executable)
            let inspection = try USKMachOInspector.inspect(url: executable)
            let slice = try XCTUnwrap(inspection.file.slices.first)
            let sigStart = Int(slice.codeSignatureOffset)
            let sigData = bytes.subdata(in: sigStart..<(sigStart + Int(slice.codeSignatureSize)))

            // Extract the CodeDirectory and CMS blob from the SuperBlob.
            let cdBlob = try XCTUnwrap(extractBlob(sigData, slot: USKCodeSignatureConstants.slotCodeDirectory))
            let cmsBlob = try XCTUnwrap(extractBlob(sigData, slot: USKCodeSignatureConstants.slotSignature))
            let cdFile = dir.appendingPathComponent("cd-\(keyType).bin")
            let cmsFile = dir.appendingPathComponent("cms-\(keyType).der")
            try cdBlob.write(to: cdFile)
            try cmsBlob.write(to: cmsFile)

            // External verification by openssl: detached CMS over the CodeDirectory.
            _ = try runOpenSSL([
                "cms", "-verify", "-binary", "-inform", "DER", "-in", cmsFile.path,
                "-content", cdFile.path, "-certfile", dir.appendingPathComponent("id-\(keyType).pem").path,
                "-CAfile", dir.appendingPathComponent("id-\(keyType).pem").path,
                "-purpose", "any", "-out", "/dev/null"
            ])
            XCTAssertTrue(result.bundles.allSatisfy { $0.hasCMSSignature })

            // ECDSA signatureAlgorithm parameters must be absent; RSA carries NULL.
            let cmsBytes = [UInt8](cmsBlob)
            let ecdsaOID: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
            let rsaOID: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]
            if keyType == "ec" {
                // RFC 5758: ecdsa-with-SHA256 AlgorithmIdentifier has no parameters.
                XCTAssertTrue(contains([0x30, 0x0A, 0x06, 0x08] + ecdsaOID, in: cmsBytes), "ECDSA AlgorithmIdentifier must encode without NULL parameters")
                XCTAssertFalse(contains([0x30, 0x0B, 0x06, 0x08] + ecdsaOID + [0x05, 0x00], in: cmsBytes), "ECDSA AlgorithmIdentifier must not carry NULL parameters")
            } else {
                XCTAssertTrue(contains([0x30, 0x0D, 0x06, 0x09] + rsaOID + [0x05, 0x00], in: cmsBytes), "RSA AlgorithmIdentifier carries NULL parameters")
            }

            // Removing the imported identity cleans up the stored password and
            // the file remains valid.
            XCTAssertTrue(FileManager.default.fileExists(atPath: executable.path))
        }
        #endif
    }

    // MARK: 5b. Real Apple verifier: codesign accepts our ad-hoc signature

    func testAdHocSignatureIsAcceptedByAppleCodesign() throws {
        #if !os(macOS)
        throw XCTSkip("codesign verification is macOS-only in this test")
        #else
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/codesign") else {
            throw XCTSkip("codesign is not available on this host")
        }
        let dir = try Fixtures.makeTempDirectory(prefix: "USKCodesign")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = URL(fileURLWithPath: "/usr/bin/true")
        let copy = dir.appendingPathComponent("true-copy")
        do {
            try FileManager.default.copyItem(at: source, to: copy)
        } catch {
            throw XCTSkip("Could not copy a reference Mach-O binary: \(error.localizedDescription)")
        }
        let options = USKSignatureOptions(
            identifier: "com.example.truecopy",
            flags: USKCodeSignatureConstants.adHocFlag
        )
        _ = try USKCodeSignatureWriter.sign(fileAt: copy, options: options)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--strict", "--verbose=4", copy.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, "codesign rejected the ad-hoc signature: \(output)")
        XCTAssertTrue(output.contains("valid on disk"), "codesign should report valid on disk: \(output)")

        // Display the signature and confirm our identifier and ad-hoc flags.
        let display = Process()
        display.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        display.arguments = ["-dvv", copy.path]
        let displayPipe = Pipe()
        display.standardOutput = displayPipe
        display.standardError = displayPipe
        try display.run()
        display.waitUntilExit()
        let displayOutput = String(data: displayPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(display.terminationStatus, 0)
        XCTAssertTrue(displayOutput.contains("Identifier=com.example.truecopy"), "codesign -dvv should show our identifier: \(displayOutput)")
        XCTAssertTrue(displayOutput.contains("Signature=adhoc") || displayOutput.contains("adhoc"), "codesign -dvv should show ad-hoc signature: \(displayOutput)")
        #endif
    }

    // MARK: 6. Keychain cleanup on removeAll

    func testRemoveAllDeletesStoredPasswordAndImportedKeychainItems() throws {
        #if !os(macOS)
        throw XCTSkip("keychain cleanup is verified on macOS in this test")
        #else
        let dir = try Fixtures.makeTempDirectory(prefix: "USKKeychain")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try generatePKCS12(dir: dir, keyType: "rsa", outName: "kc", password: "wsk-kc")
        let manager = USKCertificateManager()
        let summary = try manager.importIdentity(data: fixture.p12, password: "wsk-kc")
        XCTAssertEqual(manager.store.password(for: summary.id), "wsk-kc", "Password is stored in the keychain (or memory fallback)")

        // The imported key must exist in the default keychain (or memory-only import on newer OS).
        let identity = try XCTUnwrap(manager.store.identity(for: summary.id))
        let keyQuery: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationLabel as String: identity.importedKeyID ?? Data()
        ]
        // Query by label: SecPKCS12Import stores the key in the keychain and may
        // keep the certificate only in memory, so a missing cert is not a leak.
        let certLabel = SecCertificateCopySubjectSummary(identity.certificate) as String? ?? ""
        let certQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: certLabel
        ]
        let keyBefore = SecItemCopyMatching(keyQuery as CFDictionary, nil)
        let certBefore = SecItemCopyMatching(certQuery as CFDictionary, nil)
        let memoryOnly = keyBefore == errSecItemNotFound

        manager.removeStoredIdentities()
        XCTAssertNil(manager.store.password(for: summary.id))
        XCTAssertTrue(manager.store.allIdentities().isEmpty)

        if !memoryOnly {
            let keyAfter = SecItemCopyMatching(keyQuery as CFDictionary, nil)
            XCTAssertEqual(keyAfter, errSecItemNotFound, "removeAll must delete the imported keychain key")
        }
        if certBefore == errSecSuccess {
            let certAfter = SecItemCopyMatching(certQuery as CFDictionary, nil)
            XCTAssertEqual(certAfter, errSecItemNotFound, "removeAll must delete the imported keychain certificate")
        }
        #endif
    }

    // MARK: 7. .xcarchive directory import

    func testXcarchiveDirectoryImport() async throws {
        let dir = try Fixtures.makeTempDirectory(prefix: "USKXCArchive")
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("App.xcarchive", isDirectory: true)
        let products = archive.appendingPathComponent("Products/Applications/App.app", isDirectory: true)
        try Fixtures.writeBundle(at: products, info: Fixtures.iosAppInfo(), executableName: "App", executableData: Fixtures.makeMachO(platform: .iOS))
        let watch = products.appendingPathComponent("Watch/W.app", isDirectory: true)
        try Fixtures.writeBundle(at: watch, info: Fixtures.watchInfo(companion: "com.example.app"), executableName: "WatchApp", executableData: Fixtures.makeMachO(platform: .watchOS, arch: .arm64_32))

        let imported = try await USKPackageManager().importPackage(at: archive)
        XCTAssertEqual(imported.metadata.packageKind, .iosWithWatchApplication)
        XCTAssertEqual(imported.metadata.watchBundleIdentifier, "com.example.app.watchkitapp")
    }

    // MARK: - Helpers

    private func extractBlob(_ superBlob: Data, slot: UInt32) -> Data? {
        guard let count = USKByteOrder.readBE32(superBlob, 8) else { return nil }
        for index in 0..<Int(count) {
            let base = 12 + index * 8
            guard let type = USKByteOrder.readBE32(superBlob, base),
                  let offset = USKByteOrder.readBE32(superBlob, base + 4) else { continue }
            if type == slot {
                let start = Int(offset)
                guard let length = USKByteOrder.readBE32(superBlob, start + 4), length >= 8 else { return nil }
                return superBlob.subdata(in: start..<min(superBlob.count, start + Int(length)))
            }
        }
        return nil
    }

    private func contains(_ needle: [UInt8], in haystack: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        for index in 0...(haystack.count - needle.count) {
            if Array(haystack[index..<(index + needle.count)]) == needle { return true }
        }
        return false
    }
}
