import XCTest

/// Real XCUITest coverage for `ContentView` (the primary application screen).
///
/// Drives the real running app with zero mocks, placeholders, or stubs.
/// Injects `test_face.jpg` via the `-testPhoto` launch argument so that
/// the real Vision detection pipeline produces genuine reference photos,
/// enabling all reference-gated controls (Warp, 3D Model, photo strip).
@MainActor
final class ContentViewUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false

        let fixture = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "test_face", withExtension: "jpg"),
            "test_face.jpg must be bundled into the UI test target"
        )

        app = XCUIApplication()
        app.launchArguments += ["-testPhoto", fixture.path]
        app.launch()
    }

    override func tearDown() async throws {
        if let app = app {
            if testRun?.hasSucceeded == false {
                UITestActivity.attachScreenshot(of: app.windows.firstMatch, named: "ContentView_Failure_Screenshot")
                UITestActivity.attachHierarchy(of: app, named: "ContentView_Failure_Hierarchy")
            }
            app.terminate()
        }
        app = nil
        try await super.tearDown()
    }

    /// Waits for Vision framework detection on the launch fixture to finish
    /// and enable the Warp and 3D Model buttons.
    private func waitForReferenceDetection(timeout: TimeInterval = 30) {
        let warpButton = app.buttons[UIElementID.Main.warpButton]
        XCTAssertTrue(warpButton.waitForExistence(timeout: 10), "mainWarpButton must exist")
        let enabledPredicate = NSPredicate(format: "isEnabled == true")
        expectation(for: enabledPredicate, evaluatedWith: warpButton)
        waitForExpectations(timeout: timeout) { error in
            XCTAssertNil(error, "Warp button failed to become enabled within \(timeout)s — Vision detection stalled")
        }
    }

    func testMainCameraViewAndControlsPresence() {
        UITestActivity.step("Verify primary controls and window on ContentView") { _ in
            let window = app.windows.firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 10), "Main window must be present")

            let stylePicker = app.descendants(matching: .any)[UIElementID.Main.stylePicker]
            XCTAssertTrue(stylePicker.waitForExistence(timeout: 5), "Style picker must exist")

            let chooseButton = app.buttons[UIElementID.Main.choosePhotoButton]
            XCTAssertTrue(chooseButton.waitForExistence(timeout: 5), "Choose Photo button must exist")

            let recordButton = app.buttons[UIElementID.Main.recordVideoButton]
            XCTAssertTrue(recordButton.waitForExistence(timeout: 5), "Record Video button must exist")
        }
    }

    func testPresetStripPresenceAndSelection() {
        UITestActivity.step("Inspect Face Presets shelf and select Alien preset") { _ in
            waitForReferenceDetection()

            let presetStrip = app.descendants(matching: .any)[UIElementID.Main.presetStrip]
            XCTAssertTrue(presetStrip.waitForExistence(timeout: 10), "Face Presets shelf must exist on ContentView")

            let alienCard = app.descendants(matching: .any)["presetCard_Alien"]
            if alienCard.waitForExistence(timeout: 5) {
                alienCard.click()

                let warpButton = app.buttons[UIElementID.Main.warpButton]
                XCTAssertTrue(warpButton.waitForExistence(timeout: 5))
                XCTAssertTrue(warpButton.isEnabled, "Warp button must be enabled when a preset is selected")
            }
        }
    }

    func testStylePickerInteractionAndApply() {
        UITestActivity.step("Cycle style picker and verify filter application") { _ in
            let stylePicker = app.descendants(matching: .any)[UIElementID.Main.stylePicker]
            XCTAssertTrue(stylePicker.waitForExistence(timeout: 10), "Style picker must exist")

            let sepiaOption = app.buttons["Sepia"]
            if sepiaOption.waitForExistence(timeout: 3) {
                sepiaOption.click()

                let applyButton = app.buttons[UIElementID.Main.applyStyleButton]
                XCTAssertTrue(applyButton.waitForExistence(timeout: 5), "Apply style button must exist")
                XCTAssertTrue(applyButton.isEnabled, "Apply style button must be enabled when non-None style is picked")
                applyButton.click()
            }

            let noneOption = app.buttons["None"]
            if noneOption.waitForExistence(timeout: 3) {
                noneOption.click()
                let applyButton = app.buttons[UIElementID.Main.applyStyleButton]
                XCTAssertFalse(applyButton.isEnabled, "Apply style button should be disabled when None is selected")
            }
        }
    }

    func testReferencePhotoStripAndNavigationButtonsEnable() {
        UITestActivity.step("Wait for fixture face detection to complete") { _ in
            waitForReferenceDetection()
        }

        UITestActivity.step("Assert reference photo strip and navigation controls are active") { _ in
            let refStrip = app.scrollViews[UIElementID.Main.referencePhotoScrollView]
            XCTAssertTrue(refStrip.waitForExistence(timeout: 5), "Reference photo strip must be visible")

            let warpButton = app.buttons[UIElementID.Main.warpButton]
            XCTAssertTrue(warpButton.isEnabled, "Warp button must be enabled once reference photo exists")

            let model3DButton = app.buttons[UIElementID.Main.model3DButton]
            XCTAssertTrue(model3DButton.isEnabled, "3D Model button must be enabled once reference photo exists")
        }
    }

    func testNavigateToWarpScreenAndReturn() {
        UITestActivity.step("Open Warp Screen from ContentView") { _ in
            waitForReferenceDetection()
            let warpButton = app.buttons[UIElementID.Main.warpButton]
            warpButton.click()

            let backButton = app.buttons[UIElementID.Warp.backButton]
            XCTAssertTrue(backButton.waitForExistence(timeout: 10), "WarpScreen must be presented with back button")
        }

        UITestActivity.step("Dismiss Warp Screen and verify return to ContentView") { _ in
            let backButton = app.buttons[UIElementID.Warp.backButton]
            XCTAssertTrue(backButton.waitForExistence(timeout: 10), "Back button must exist")
            if backButton.isHittable {
                backButton.click()
            } else {
                backButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            }

            let warpButton = app.buttons[UIElementID.Main.warpButton]
            XCTAssertTrue(warpButton.waitForExistence(timeout: 10), "Must return to ContentView")
            XCTAssertFalse(app.buttons[UIElementID.Warp.backButton].exists, "Warp screen must be dismissed")
        }
    }

    func testNavigateTo3DViewerAndReturn() {
        UITestActivity.step("Open 3D Model Viewer from ContentView") { _ in
            waitForReferenceDetection()
            let model3DButton = app.buttons[UIElementID.Main.model3DButton]
            model3DButton.click()

            let closeButton = app.buttons[UIElementID.Viewer3D.closeButton]
            XCTAssertTrue(closeButton.waitForExistence(timeout: 10), "3D Viewer must be presented with close button")
        }

        UITestActivity.step("Dismiss 3D Viewer and verify return to ContentView") { _ in
            let closeButton = app.buttons[UIElementID.Viewer3D.closeButton]
            closeButton.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

            let model3DButton = app.buttons[UIElementID.Main.model3DButton]
            XCTAssertTrue(model3DButton.waitForExistence(timeout: 10), "Must return to ContentView")
            XCTAssertFalse(app.buttons[UIElementID.Viewer3D.closeButton].exists, "3D Viewer must be dismissed")
        }
    }

    func testVideoRecordingButtonToggle() {
        UITestActivity.step("Toggle video recording on and off") { _ in
            let recordButton = app.buttons[UIElementID.Main.recordVideoButton]
            XCTAssertTrue(recordButton.waitForExistence(timeout: 10), "Record Video button must exist")

            recordButton.click()

            let stopPredicate = NSPredicate(format: "label CONTAINS[c] 'Stop'")
            let stopExpectation = expectation(for: stopPredicate, evaluatedWith: recordButton)
            XCTAssertEqual(XCTWaiter.wait(for: [stopExpectation], timeout: 5), .completed, "Button should transition to Stop Recording")

            recordButton.click()

            let startPredicate = NSPredicate(format: "label CONTAINS[c] 'Start'")
            let startExpectation = expectation(for: startPredicate, evaluatedWith: recordButton)
            XCTAssertEqual(XCTWaiter.wait(for: [startExpectation], timeout: 5), .completed, "Button should return to Start Video Recording")
        }
    }
}
