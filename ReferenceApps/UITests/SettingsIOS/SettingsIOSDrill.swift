import XCTest

/// Drives the real iOS Settings app for the pairing tutorial recording.
final class SettingsIOSDrill: XCTestCase {
    private let platform = "ios"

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
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.launch()
        pause(3)
        waitForRecordingStart()
        pause(2)

        // General > VPN & Device Management (trust a developer).
        if settings.staticTexts["General"].waitForExistence(timeout: 5) {
            settings.staticTexts["General"].tap()
            pause(3)
            for _ in 0..<5 { settings.swipeUp(); pause(1) }
            pause(2)
            settings.navigationBars.buttons.element(boundBy: 0).tap()
            pause(2)
        }

        // Privacy & Security > Developer Mode.
        for _ in 0..<4 { settings.swipeUp(); pause(1) }
        let privacy = settings.staticTexts["Privacy & Security"].firstMatch
        if privacy.waitForExistence(timeout: 3) {
            if !privacy.isHittable { settings.swipeUp(); pause(1) }
            privacy.tap()
            pause(3)
            for _ in 0..<2 { settings.swipeUp(); pause(1) }
            pause(3)
        }
        pause(3)
    }
}
