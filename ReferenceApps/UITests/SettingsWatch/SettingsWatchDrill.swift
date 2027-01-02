import XCTest

/// Drives the real watchOS Settings app for the Apple Watch pairing tutorial
/// recording. Navigation is best-effort: the recording always shows the real
/// Settings app even when a row is absent on the simulator.
final class SettingsWatchDrill: XCTestCase {
    private let platform = "watch"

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
        let settings = XCUIApplication(bundleIdentifier: "com.apple.NanoSettings")
        settings.launch()
        pause(4)
        waitForRecordingStart()
        pause(2)

        // Scroll the Settings list to Privacy & Security.
        var foundPrivacy = false
        for _ in 0..<8 {
            if settings.staticTexts["Privacy & Security"].exists {
                foundPrivacy = true
                break
            }
            settings.swipeUp()
            pause(1)
        }
        if foundPrivacy {
            settings.staticTexts["Privacy & Security"].firstMatch.tap()
            pause(4)
            // Show the rows on the Privacy & Security page, including Developer Mode when present.
            settings.swipeUp()
            pause(2)
            settings.swipeDown()
            pause(2)
        } else {
            // Fall back to opening General if the label was not found.
            for _ in 0..<8 {
                if settings.staticTexts["General"].exists { break }
                settings.swipeDown()
                pause(1)
            }
            if settings.staticTexts["General"].exists {
                settings.staticTexts["General"].firstMatch.tap()
                pause(4)
                settings.swipeUp()
                pause(2)
            }
        }
        pause(2)
        pause(3)
    }
}
