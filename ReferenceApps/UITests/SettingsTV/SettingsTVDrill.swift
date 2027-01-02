import XCTest

/// Drives the real tvOS Settings app with the remote focus engine for the
/// Apple TV pairing tutorial recording.
final class SettingsTVDrill: XCTestCase {
    private let platform = "tv"

    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private func waitForRecordingStart() {
        let ready = "/tmp/usk_drill_\(platform)_ready"
        let go = "/tmp/usk_drill_\(platform)_go"
        try? "ready".write(toFile: ready, atomically: true, encoding: .utf8)
        let deadline = Date().addingTimeInterval(45)
        while !FileManager.default.fileExists(atPath: go) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    func testSettingsTour() {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.TVSettings")
        settings.launch()
        pause(4)
        waitForRecordingStart()

        let remote = XCUIRemote.shared
        // General > Remotes and Devices (6th row): show the pairing screen entry point.
        for _ in 0..<5 { remote.press(.down); pause(1) }
        pause(2)
        remote.press(.select)
        pause(5)
        remote.press(.menu)
        pause(2)

        // Developer row at the bottom of Settings.
        for _ in 0..<5 { remote.press(.down); pause(1) }
        pause(2)
        remote.press(.select)
        pause(5)
        pause(2)
        pause(3)
    }
}
