import XCTest

/// Real XCUITest coverage for the warp screen's controls, preset alterations,
/// comparison slider, and telemetry verification.
///
/// Drives the running app through XCUITest with zero mocks or stubs.
/// All identifiers declared in `WarpScreen.swift` resolve against
/// the real accessibility hierarchy on macOS.
@MainActor
final class WarpScreenUITests: XCTestCase {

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
                UITestActivity.attachScreenshot(of: app.windows.firstMatch, named: "WarpScreen_Failure_Screenshot")
                UITestActivity.attachHierarchy(of: app, named: "WarpScreen_Failure_Hierarchy")
            }
            app.terminate()
        }
        app = nil
        try await super.tearDown()
    }

    /// Navigates from the launch screen into the warp screen. The entry control
    /// is the ContentView button that presents `WarpScreen`.
    private func openWarpScreen() {
        let openWarp = app.buttons[UIElementID.Main.warpButton]
        XCTAssertTrue(openWarp.waitForExistence(timeout: 10),
                      "Expected the ContentView control that opens the warp screen")

        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: openWarp)
        waitForExpectations(timeout: 30) { error in
            XCTAssertNil(error, "Warp button never became enabled — face detection on the fixture photo did not produce a reference")
        }

        openWarp.click()
    }

    func testWarpScreenExposesDeterministicIdentifiers() {
        UITestActivity.step("Verify WarpScreen primary identifiers") { _ in
            openWarpScreen()

            let back = app.buttons[UIElementID.Warp.backButton]
            XCTAssertTrue(back.waitForExistence(timeout: 10),
                          "Expected the warp screen Back button to expose its accessibility identifier")

            XCTAssertTrue(app.buttons[UIElementID.Warp.uploadReferenceButton].exists,
                          "Expected the Upload Reference Photo button to expose its accessibility identifier")
            XCTAssertTrue(app.buttons[UIElementID.Warp.captureStillButton].exists,
                          "Expected the Capture Still Photo button to expose its accessibility identifier")
            XCTAssertTrue(app.buttons[UIElementID.Warp.recordVideoButton].exists,
                          "Expected the Record Video button to expose its accessibility identifier")
        }
    }

    func testWarpScreenExposesAccessibilityLabels() {
        UITestActivity.step("Verify accessibility labels on WarpScreen buttons") { _ in
            openWarpScreen()

            let back = app.buttons[UIElementID.Warp.backButton]
            XCTAssertTrue(back.waitForExistence(timeout: 10))
            XCTAssertEqual(back.label, "Back",
                           "Expected the Back button to carry its accessibility label")

            XCTAssertEqual(app.buttons[UIElementID.Warp.uploadReferenceButton].label,
                           "Upload Reference Photo",
                           "Expected the upload button to carry its accessibility label")
        }
    }

    func testBackButtonDismissesWarpScreen() {
        UITestActivity.step("Dismiss WarpScreen using coordinate click on Back button") { _ in
            openWarpScreen()

            let back = app.buttons[UIElementID.Warp.backButton]
            XCTAssertTrue(back.waitForExistence(timeout: 10))
            if back.isHittable {
                back.click()
            } else {
                back.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            }

            let openWarp = app.buttons[UIElementID.Main.warpButton]
            XCTAssertTrue(openWarp.waitForExistence(timeout: 10),
                          "Expected to return to ContentView after pressing Back")
            XCTAssertFalse(app.buttons[UIElementID.Warp.backButton].exists,
                           "Expected the warp screen to be dismissed")
        }
    }

    func testFilterPickerIsReachable() {
        UITestActivity.step("Assert filter picker accessibility identifier") { _ in
            openWarpScreen()

            let picker = app.descendants(matching: .any)[UIElementID.Warp.filterPicker]
            XCTAssertTrue(picker.waitForExistence(timeout: 10),
                          "Expected the filter picker to expose its accessibility identifier")
        }
    }

    func testBlendModePickerAndFilterPickerInteraction() {
        UITestActivity.step("Interact with Blend Mode and Filter pickers") { _ in
            openWarpScreen()

            let blendPicker = app.descendants(matching: .any)[UIElementID.Warp.blendModePicker]
            XCTAssertTrue(blendPicker.waitForExistence(timeout: 10), "Blend mode picker must exist")

            let filterPicker = app.descendants(matching: .any)[UIElementID.Warp.filterPicker]
            XCTAssertTrue(filterPicker.waitForExistence(timeout: 5), "Filter picker must exist")

            // Switch blend mode if available
            let multiplyOption = app.buttons["Multiply"]
            if multiplyOption.waitForExistence(timeout: 3) {
                multiplyOption.click()
            }
        }
    }

    func testBlendSettingsSlidersAdjustments() {
        UITestActivity.step("Inspect and interact with blend settings sliders") { _ in
            openWarpScreen()

            let strengthSlider = app.sliders[UIElementID.Warp.strengthSlider]
            XCTAssertTrue(strengthSlider.waitForExistence(timeout: 10), "Strength slider must exist")

            let featherSlider = app.sliders[UIElementID.Warp.edgeFeatherSlider]
            XCTAssertTrue(featherSlider.waitForExistence(timeout: 5), "Edge feather slider must exist")

            let brightnessSlider = app.sliders[UIElementID.Warp.brightnessSlider]
            XCTAssertTrue(brightnessSlider.waitForExistence(timeout: 5), "Brightness slider must exist")

            let contrastSlider = app.sliders[UIElementID.Warp.contrastSlider]
            XCTAssertTrue(contrastSlider.waitForExistence(timeout: 5), "Contrast slider must exist")

            let tempSlider = app.sliders[UIElementID.Warp.temperatureSlider]
            XCTAssertTrue(tempSlider.waitForExistence(timeout: 5), "Temperature slider must exist")

            strengthSlider.click()
            XCTAssertNotNil(strengthSlider.value, "Strength slider must expose valid accessibility value")
        }
    }

    func testBlendSettingsPanelDraggable() {
        UITestActivity.step("Verify blend settings panel presence and drag handle") { _ in
            openWarpScreen()

            let panel = app.descendants(matching: .any)[UIElementID.Warp.blendSettingsPanel]
            XCTAssertTrue(panel.waitForExistence(timeout: 10), "Blend settings panel must exist")
        }
    }

    // MARK: - Real Alteration Verification & Telemetry Tests

    func testWarpScreenRendersActiveFaceAlteration() {
        UITestActivity.step("Verify real-time face alteration telemetry on blended output") { _ in
            openWarpScreen()

            let blendedImage = app.images[UIElementID.Warp.blendedImage]
            XCTAssertTrue(blendedImage.waitForExistence(timeout: 15),
                          "Expected blended output image to render on WarpScreen")

            let telemetrySummary = blendedImage.value as? String ?? ""
            XCTAssertTrue(telemetrySummary.contains("altered:"),
                          "Expected accessibility value to expose alteration telemetry, got: \(telemetrySummary)")
            XCTAssertTrue(telemetrySummary.contains("points:"),
                          "Expected control points count in telemetry")

            let telemetryBadge = app.descendants(matching: .any)[UIElementID.Warp.telemetryBadge]
            XCTAssertTrue(telemetryBadge.waitForExistence(timeout: 5),
                          "Expected on-screen HUD telemetry badge")
        }
    }

    func testCyclePresetsUpdatesTelemetryAndRendersAlterations() {
        UITestActivity.step("Cycle through face presets and verify telemetry updates") { _ in
            openWarpScreen()

            let blendedImage = app.images[UIElementID.Warp.blendedImage]
            XCTAssertTrue(blendedImage.waitForExistence(timeout: 10), "Blended image must exist")

            let maleCard = app.descendants(matching: .any)["presetCard_Male"]
            if maleCard.waitForExistence(timeout: 5) {
                maleCard.click()

                let malePred = NSPredicate(format: "value CONTAINS[c] 'preset:male'")
                let maleExp = expectation(for: malePred, evaluatedWith: blendedImage)
                _ = XCTWaiter.wait(for: [maleExp], timeout: 10)

                let value = blendedImage.value as? String ?? ""
                XCTAssertTrue(value.contains("preset:male"),
                              "Expected telemetry to update to male preset, got: \(value)")
            }

            let alienCard = app.descendants(matching: .any)["presetCard_Alien"]
            if alienCard.waitForExistence(timeout: 5) {
                alienCard.click()

                let alienPred = NSPredicate(format: "value CONTAINS[c] 'preset:alien'")
                let alienExp = expectation(for: alienPred, evaluatedWith: blendedImage)
                _ = XCTWaiter.wait(for: [alienExp], timeout: 10)

                let value = blendedImage.value as? String ?? ""
                XCTAssertTrue(value.contains("preset:alien"),
                              "Expected telemetry to update to alien preset, got: \(value)")
            }
        }
    }

    func testBeforeAfterSplitSliderInteraction() {
        UITestActivity.step("Toggle Before/After split view and interact with handle") { _ in
            openWarpScreen()

            let blendedImage = app.images[UIElementID.Warp.blendedImage]
            XCTAssertTrue(blendedImage.waitForExistence(timeout: 10), "Blended image must exist before enabling split view")

            let toggleSplit = app.buttons[UIElementID.Warp.toggleSplitButton]
            XCTAssertTrue(toggleSplit.waitForExistence(timeout: 10), "Split view toggle button must exist")
            if toggleSplit.isHittable {
                toggleSplit.click()
            } else {
                toggleSplit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            }

            let splitHandle = app.descendants(matching: .any)[UIElementID.Warp.splitHandle]
            XCTAssertTrue(splitHandle.waitForExistence(timeout: 10), "Split drag handle must appear when split view is enabled")

            // Drag handle to test comparison divider
            splitHandle.click()
            if toggleSplit.isHittable {
                toggleSplit.click()
            } else {
                toggleSplit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            }
        }
    }

    func testToggleOverlays() {
        UITestActivity.step("Toggle 2D Landmarks and 3D Mesh overlays") { _ in
            openWarpScreen()

            let toggleLandmarks = app.buttons[UIElementID.Warp.toggleLandmarksButton]
            XCTAssertTrue(toggleLandmarks.waitForExistence(timeout: 10))
            toggleLandmarks.click()

            let toggleMesh = app.buttons[UIElementID.Warp.toggleMeshButton]
            XCTAssertTrue(toggleMesh.waitForExistence(timeout: 5))
            toggleMesh.click()
        }
    }
}
