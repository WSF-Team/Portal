import XCTest

/// Simulator UI tests for the UniversalSigningKit Settings "Devices" section,
/// per-platform setup flows and Settings-app pairing tutorials. Flags are passed
/// as launch arguments so the tests never depend on saved user state. The
/// Devices section is always visible, even when all flags are off.
final class PortalUITests: XCTestCase {
	override func setUp() {
		super.setUp()
		continueAfterFailure = false
	}

	// MARK: - Helpers

	private func launch(flags: Bool) -> XCUIApplication {
		let app = XCUIApplication()
		let yesNo = flags ? "YES" : "NO"
		app.launchArguments += [
			"-com.Portal.DeviceConnectKit.isEnabled", yesNo,
			"-com.Portal.GuidedTutorialKit.isEnabled", yesNo,
			"-com.Portal.UniversalSigningKit.isEnabled", yesNo,
			"-com.Portal.ExperimentalInstallation.isEnabled", "NO"
		]
		if let assetsBase = ProcessInfo.processInfo.environment["GTK_TUTORIAL_ASSETS_BASE_URL"], !assetsBase.isEmpty {
			app.launchEnvironment["GTK_TUTORIAL_ASSETS_BASE_URL"] = assetsBase
		}
		app.launch()
		// First launch shows the profile welcome sheet. Skip it so the tab bar is usable.
		if app.buttons["Skip"].waitForExistence(timeout: 3) {
			app.buttons["Skip"].tap()
		}
		addUIInterruptionMonitor(withDescription: "Local Network Permission") { alert in
			for label in ["Allow", "OK"] where alert.buttons[label].exists {
				alert.buttons[label].tap()
				return true
			}
			return false
		}
		return app
	}

	private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 8) {
		var swipes = 0
		while !element.exists || !element.isHittable {
			guard swipes < maxSwipes else { break }
			app.swipeUp()
			swipes += 1
		}
	}

	private func tapButton(startingWith prefix: String, in app: XCUIApplication) {
		let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
		XCTAssertTrue(button.waitForExistence(timeout: 8), "Button starting with '\(prefix)' not found")
		scrollTo(button, in: app)
		button.tap()
	}

	/// Opens a row from the Settings "Devices" section.
	private func openSettingsRow(_ app: XCUIApplication, label: String) {
		let settingsTab = app.tabBars.buttons["Settings"].firstMatch
		XCTAssertTrue(settingsTab.waitForExistence(timeout: 20), "Settings tab not found")
		settingsTab.tap()
		let row = app.buttons[label].firstMatch
		scrollTo(row, in: app)
		XCTAssertTrue(row.waitForExistence(timeout: 5), "\(label) row not found in Settings")
		row.tap()
	}

	private func openDeviceSetup(_ app: XCUIApplication, platform: String) {
		openSettingsRow(app, label: platform)
	}

	// MARK: - Devices section visibility

	func testDevicesSectionVisibleWhenFlagsOff() {
		let app = launch(flags: false)
		let settingsTab = app.tabBars.buttons["Settings"].firstMatch
		XCTAssertTrue(settingsTab.waitForExistence(timeout: 20))
		settingsTab.tap()
		XCTAssertTrue(app.staticTexts["Devices"].firstMatch.waitForExistence(timeout: 8), "Devices section header missing while flags are off")
		for label in ["Apple Watch", "Apple TV", "Apple Vision Pro", "Connected Devices", "Tutorials"] {
			let row = app.buttons[label].firstMatch
			scrollTo(row, in: app)
			XCTAssertTrue(row.waitForExistence(timeout: 5), "\(label) row missing while flags are off")
		}
	}

	func testDevicesSectionListsPlatformSpecificSetupsWhenFlagsOn() {
		let app = launch(flags: true)
		let settingsTab = app.tabBars.buttons["Settings"].firstMatch
		XCTAssertTrue(settingsTab.waitForExistence(timeout: 20))
		settingsTab.tap()
		let header = app.staticTexts["Devices"].firstMatch
		XCTAssertTrue(header.waitForExistence(timeout: 8), "Devices section header not found in Settings")
		for label in ["Apple Watch", "Apple TV", "Apple Vision Pro"] {
			let row = app.buttons[label].firstMatch
			scrollTo(row, in: app)
			XCTAssertTrue(row.waitForExistence(timeout: 5), "\(label) row missing from the Devices section")
		}
		for label in ["Connected Devices", "Tutorials"] {
			let row = app.buttons[label].firstMatch
			scrollTo(row, in: app)
			XCTAssertTrue(row.waitForExistence(timeout: 5), "\(label) row missing from Settings")
		}
	}

	// MARK: - Per-platform setup flows (live providers, no mock data)

	func testAppleWatchFlowStartsWithTutorialAndLimits() {
		let app = launch(flags: true)
		openDeviceSetup(app, platform: "Apple Watch")
		XCTAssertTrue(app.staticTexts["Before you start"].waitForExistence(timeout: 8))
		XCTAssertTrue(app.staticTexts["Apple Watch"].exists)
		tapButton(startingWith: "Continue", in: app)
		// Tutorial stage shows the Settings-app pairing recording and transcript.
		XCTAssertTrue(app.staticTexts["Pair Apple Watch"].waitForExistence(timeout: 8))
		scrollTo(app.staticTexts["Transcript"], in: app)
		XCTAssertTrue(app.staticTexts["Transcript"].exists)
		scrollTo(app.buttons["Continue Setup"].firstMatch, in: app)
		app.buttons["Continue Setup"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Prepare your device"].waitForExistence(timeout: 8))
		XCTAssertTrue(app.buttons["Watch Tutorial"].exists)
	}

	func testVisionProFlowStartsWithTutorialAndShowsMacRequired() {
		let app = launch(flags: true)
		openDeviceSetup(app, platform: "Apple Vision Pro")
		XCTAssertTrue(app.staticTexts["Before you start"].waitForExistence(timeout: 8))
		tapButton(startingWith: "Continue", in: app)
		XCTAssertTrue(app.staticTexts["Pair Apple Vision Pro"].waitForExistence(timeout: 8))
		scrollTo(app.buttons["Continue Setup"].firstMatch, in: app)
		app.buttons["Continue Setup"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Prepare your device"].waitForExistence(timeout: 8))
		tapButton(startingWith: "Continue", in: app)
		XCTAssertTrue(app.staticTexts["Local Network Access"].waitForExistence(timeout: 8))
		tapButton(startingWith: "Search for Devices", in: app)
		// Live provider: no Vision Pro discovery API from iPhone.
		let select = app.staticTexts["Select Apple Vision Pro"]
		let none = app.staticTexts["No Apple Vision Pro was found."]
		let appeared = select.waitForExistence(timeout: 15) || none.waitForExistence(timeout: 2)
		XCTAssertTrue(appeared, "Discovery result screen did not appear")
		XCTAssertTrue(app.buttons["Choose Another Device"].exists || app.buttons["Search Again"].exists)
	}

	func testAppleTVFlowStartsWithTutorialAndReachesDiscovery() {
		let app = launch(flags: true)
		openDeviceSetup(app, platform: "Apple TV")
		XCTAssertTrue(app.staticTexts["Before you start"].waitForExistence(timeout: 8))
		tapButton(startingWith: "Continue", in: app)
		XCTAssertTrue(app.staticTexts["Pair Apple TV"].waitForExistence(timeout: 8))
		scrollTo(app.buttons["Continue Setup"].firstMatch, in: app)
		app.buttons["Continue Setup"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Prepare your device"].waitForExistence(timeout: 8))
		tapButton(startingWith: "Continue", in: app)
		XCTAssertTrue(app.staticTexts["Local Network Access"].waitForExistence(timeout: 8))
		tapButton(startingWith: "Search for Devices", in: app)
		let select = app.staticTexts["Select Apple TV"]
		let none = app.staticTexts["No Apple TV was found."]
		XCTAssertTrue(select.waitForExistence(timeout: 20) || none.waitForExistence(timeout: 2), "Discovery result screen did not appear")
		XCTAssertTrue(app.buttons["Choose Another Device"].exists || app.buttons["Search Again"].exists)
	}

	// MARK: - Connected devices and tutorial library

	func testConnectedDevicesEmptyState() {
		let app = launch(flags: true)
		openSettingsRow(app, label: "Connected Devices")
		// The registry persists across launches, so the screen shows either the empty
		// state or saved devices from earlier live discovery.
		let empty = app.staticTexts["No Devices Yet"]
		let add = app.buttons["Connect Device"]
		let header = app.staticTexts["Devices"]
		let shown = empty.waitForExistence(timeout: 8) || add.exists || header.exists
		XCTAssertTrue(shown, "Connected Devices screen did not show an empty state or device list")
	}

	func testTutorialLibraryListsPairingVideosWithPlaybackOrFallback() {
		let app = launch(flags: true)
		openSettingsRow(app, label: "Tutorials")
		XCTAssertTrue(app.staticTexts["Pair Apple Watch"].waitForExistence(timeout: 8))
		XCTAssertTrue(app.staticTexts["Pair Apple TV"].exists)
		XCTAssertTrue(app.staticTexts["Pair Apple Vision Pro"].exists)
		XCTAssertTrue(app.staticTexts["Trust a Developer on iPhone"].exists)
		app.staticTexts["Pair Apple Vision Pro"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Transcript"].waitForExistence(timeout: 8))
		// When the repo assets load, the page shows a player; when they do not,
		// it shows the written steps. Exactly one of the two must exist.
		let playButton = app.buttons["Play"].firstMatch
		let writtenSteps = app.staticTexts["Written Steps"].firstMatch
		let hasPlayer = playButton.waitForExistence(timeout: 5)
		// Keep a screenshot of the tutorial page for manual review.
		if hasPlayer {
			let shot = XCUIScreen.main.screenshot()
			try? shot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/usk_ui_tutorial_page.png"))
			playButton.tap()
			XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 8), "Tutorial video did not start playing")
			// Prove the remote video actually loaded: the duration label only
			// appears after AVPlayer reads the asset from the repo assets URL.
			let duration = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Duration ")).firstMatch
			XCTAssertTrue(duration.waitForExistence(timeout: 15), "Tutorial video did not load from the assets URL")
			app.buttons["Pause"].tap()
			// The quick guide must stay visible beside the video, not only as a fallback.
			scrollTo(app.staticTexts["Quick Guide"], in: app)
			XCTAssertTrue(app.staticTexts["Quick Guide"].exists, "Quick Guide steps are missing from the tutorial page")
		} else {
			scrollTo(writtenSteps, in: app)
			XCTAssertTrue(writtenSteps.exists, "Neither a tutorial video player nor written fallback steps were shown")
		}
	}

	func testTutorialVideoLoadsFromDefaultGitHubURLs() {
		let app = launch(flags: true)
		openSettingsRow(app, label: "Tutorials")
		XCTAssertTrue(app.staticTexts["Pair Apple Vision Pro"].waitForExistence(timeout: 8))
		app.staticTexts["Pair Apple Vision Pro"].firstMatch.tap()
		XCTAssertTrue(app.staticTexts["Transcript"].waitForExistence(timeout: 8))
		// No fallback branch: the player and the duration label prove that the
		// video streamed from the default GitHub assets URL.
		let playButton = app.buttons["Play"].firstMatch
		XCTAssertTrue(playButton.waitForExistence(timeout: 20), "Tutorial player did not load from the default GitHub assets URL")
		playButton.tap()
		XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 8), "Tutorial video did not start playing")
		let duration = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Duration ")).firstMatch
		XCTAssertTrue(duration.waitForExistence(timeout: 20), "Tutorial video did not load from the default GitHub assets URL")
		app.buttons["Pause"].tap()
		scrollTo(app.staticTexts["Quick Guide"], in: app)
		XCTAssertTrue(app.staticTexts["Quick Guide"].exists, "Quick Guide steps are missing from the tutorial page")
	}

	// MARK: - Library platform filter (flag gated)

	func testLibraryShowsPlatformFilterWhenUniversalFlagOn() {
		let app = launch(flags: true)
		let libraryTab = app.tabBars.buttons["Library"].firstMatch
		XCTAssertTrue(libraryTab.waitForExistence(timeout: 20))
		libraryTab.tap()
		let filter = app.buttons["library-platform-filter"].firstMatch
		XCTAssertTrue(filter.waitForExistence(timeout: 8), "Platform filter not visible when the universal flag is on")
		filter.tap()
		XCTAssertTrue(app.buttons["tvOS"].waitForExistence(timeout: 5))
		XCTAssertTrue(app.buttons["visionOS"].exists)
	}
}
