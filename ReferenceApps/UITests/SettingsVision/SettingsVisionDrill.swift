import XCTest

/// Drives the real visionOS Settings app for the Apple Vision Pro pairing
/// tutorial recording. Navigation is best-effort and always shows Settings.
final class SettingsVisionDrill: XCTestCase {
    private let platform = "vision"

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
        pause(8)
        waitForRecordingStart()
        pause(2)

        // General is selected on launch. Open VPN & Device Management.
        let vpn = settings.staticTexts["VPN & Device Management"].firstMatch
        if vpn.waitForExistence(timeout: 3) {
            if vpn.isHittable {
                vpn.tap()
                pause(5)
            }
            if settings.staticTexts["General"].exists {
                settings.staticTexts["General"].firstMatch.tap()
                pause(3)
            }
        }

        // Search the sidebar for Developer Mode.
        let search = settings.textFields["Search"].firstMatch
        if search.waitForExistence(timeout: 2), search.isHittable {
            search.tap()
            pause(1)
            search.typeText("Developer Mode")
            pause(4)
            let result = settings.staticTexts["Developer Mode"].firstMatch
            if result.waitForExistence(timeout: 2), result.isHittable {
                result.tap()
                pause(5)
            }
        }
        pause(2)
        pause(3)
    }
}
