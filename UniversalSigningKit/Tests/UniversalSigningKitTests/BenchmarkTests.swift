import XCTest
@testable import UniversalSigningKit

/// Measured performance numbers for the shared engine. Every number printed
/// here is measured on this host at test time; nothing is hard-coded.
final class BenchmarkTests: XCTestCase {

    private struct Stats {
        let count: Int
        let avgMs: Double
        let minMs: Double
        let maxMs: Double
    }

    private static func stats(_ samples: [Double]) -> Stats {
        let sorted = samples.sorted()
        let avg = samples.reduce(0, +) / Double(max(samples.count, 1))
        return Stats(count: samples.count, avgMs: avg, minMs: sorted.first ?? 0, maxMs: sorted.last ?? 0)
    }

    private func report(_ line: String) {
        print(line)
        if let path = ProcessInfo.processInfo.environment["USK_BENCH_OUTPUT"] {
            let url = URL(fileURLWithPath: path)
            let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            try? (existing + line + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func makeIOSWorkspace(_ dir: URL) throws -> URL {
        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let app = workspace.appendingPathComponent("Payload/App.app", isDirectory: true)
        try Fixtures.writeBundle(
            at: app,
            info: Fixtures.iosAppInfo(),
            executableName: "App",
            executableData: Fixtures.makeMachO(platform: .iOS, arch: .arm64),
            resources: ["data.txt": Data("benchmark resource".utf8)]
        )
        return workspace
    }

    func testMeasuredBenchmarks() async throws {
        // Classification of a small iOS app bundle.
        let dir = try Fixtures.makeTempDirectory(prefix: "USKBench")
        defer { try? FileManager.default.removeItem(at: dir) }
        let workspace = try makeIOSWorkspace(dir)

        var classifySamples: [Double] = []
        var lastKind: USKPackageKind?
        for _ in 0..<20 {
            let clock = ContinuousClock()
            let elapsed = try clock.measure {
                lastKind = try USKBundleInspector.inspectPackage(at: workspace).packageKind
            }
            classifySamples.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
        }
        XCTAssertEqual(lastKind, .iosApplication)
        let classify = Self.stats(classifySamples)
        report(String(format: "BENCH: classify avg=%.2fms min=%.2fms max=%.2fms n=%d", classify.avgMs, classify.minMs, classify.maxMs, classify.count))

        // Profile matching against 51 profiles (one exact match, 50 decoys).
        var profiles: [USKProvisioningProfile] = []
        for index in 0..<50 {
            profiles.append(Fixtures.makeProfile(
                uuid: "decoy-\(index)",
                applicationIdentifier: "ABCDE12345.com.decoy.app\(index)"
            ))
        }
        let exact = Fixtures.makeProfile(uuid: "exact", applicationIdentifier: "ABCDE12345.com.example.app")
        profiles.append(exact)
        let certificate = USKCertificateDescriptor(certificateData: Data("CERT".utf8), teamIdentifier: "ABCDE12345")
        var matchSamples: [Double] = []
        for _ in 0..<200 {
            let clock = ContinuousClock()
            let elapsed = try clock.measure {
                let match = try USKProfileMatchingEngine.match(
                    bundleIdentifier: "com.example.app",
                    platform: .iOS,
                    certificate: certificate,
                    profiles: profiles,
                    requiredDeviceIDs: ["DEVICE-IPHONE"]
                )
                XCTAssertEqual(match.profile.uuid, "exact")
            }
            matchSamples.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
        }
        let match = Self.stats(matchSamples)
        report(String(format: "BENCH: profile-match avg=%.3fms min=%.3fms max=%.3fms n=%d profiles=%d", match.avgMs, match.minMs, match.maxMs, match.count, profiles.count))

        // Ad-hoc signing of the small iOS app bundle (no certificate/profile).
        let engine = USKSigningEngine()
        var signSamples: [Double] = []
        for iteration in 0..<5 {
            let iterDir = try Fixtures.makeTempDirectory(prefix: "USKBenchSign\(iteration)")
            defer { try? FileManager.default.removeItem(at: iterDir) }
            let iterWorkspace = try makeIOSWorkspace(iterDir)
            let clock = ContinuousClock()
            let elapsed = try await clock.measure {
                _ = try await engine.sign(
                    workspaceRoot: iterWorkspace,
                    configuration: USKSigningConfiguration(preserveOriginalMetadata: true),
                    certificate: nil,
                    profiles: []
                )
            }
            signSamples.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
        }
        let sign = Self.stats(signSamples)
        report(String(format: "BENCH: adhoc-sign avg=%.2fms min=%.2fms max=%.2fms n=%d", sign.avgMs, sign.minMs, sign.maxMs, sign.count))
    }
}
