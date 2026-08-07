import XCTest

/// Real XCUITest coverage for the warp screen's controls.
///
/// These assertions previously lived in `ViewComponentTests`, which hosted the
/// SwiftUI view in an `NSHostingView` inside the unit-test process and walked
/// `NSView.subviews` looking for accessibility identifiers. That can never
/// work: SwiftUI publishes accessibility through the `NSAccessibility` element
/// tree, and it only materializes that tree for a view driven by a real running
/// application. Hosting alone reports `AXGroup` with zero children.
///
/// XCUITest drives the actual app process, so the identifiers declared in
/// `WarpScreen.swift` resolve here against the real accessibility hierarchy.
/// XCUIApplication and every element query are `@MainActor` on the macOS 27
/// SDK, so the whole suite is main-actor isolated. Without this, Swift 6.4
/// strict concurrency flags every `app.buttons[...]` access.
@MainActor
final class WarpScreenUITests: XCTestCase {

    private var app: XCUIApplication!

    // The async overrides inherit this class's @MainActor isolation; the
    // synchronous `setUp()`/`tearDown()` overrides are nonisolated, which
    // makes every XCUIApplication call a strict-concurrency violation.
    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false

        // The Warp button is `.disabled(referencePhotoStore.references.isEmpty)`,
        // so the warp screen is unreachable until a real reference exists. A
        // test environment has no camera and cannot drive the NSOpenPanel file
        // picker, so we hand the app the bundled fixture photo through its
        // existing DEBUG `testPhoto` seam. The app then runs the SAME code path
        // as a user upload: NSImage load -> CGImage -> VNDetectFaceLandmarksRequest
        // -> ReferencePhotoStore.update(from:observation:). This is real Vision
        // detection on a real face photo, not a synthetic stand-in.
        let fixture = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "test_face", withExtension: "jpg"),
            "test_face.jpg must be bundled into the UI test target"
        )

        app = XCUIApplication()
        app.launchArguments += ["-testPhoto", fixture.path]
        app.launch()
    }

    override func tearDown() async throws {
        app?.terminate()
        app = nil
        try await super.tearDown()
    }

    /// Navigates from the launch screen into the warp screen. The entry control
    /// is the ContentView button that presents `WarpScreen`.
    private func openWarpScreen() {
        let openWarp = app.buttons["mainWarpButton"]
        XCTAssertTrue(openWarp.waitForExistence(timeout: 10),
                      "Expected the ContentView control that opens the warp screen")

        // Vision detection on the fixture runs asynchronously off the main
        // thread, so the button is briefly still disabled after launch. Wait
        // for it to become enabled rather than asserting immediately.
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: openWarp)
        waitForExpectations(timeout: 30) { error in
            XCTAssertNil(error, "Warp button never became enabled — face detection on the fixture photo did not produce a reference")
        }

        openWarp.click()
    }

    func testWarpScreenExposesDeterministicIdentifiers() {
        openWarpScreen()

        let back = app.buttons["warpScreenBackButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 10),
                      "Expected the warp screen Back button to expose its accessibility identifier")

        XCTAssertTrue(app.buttons["warpScreenUploadReferenceButton"].exists,
                      "Expected the Upload Reference Photo button to expose its accessibility identifier")
        XCTAssertTrue(app.buttons["warpScreenCaptureStillButton"].exists,
                      "Expected the Capture Still Photo button to expose its accessibility identifier")
        XCTAssertTrue(app.buttons["warpScreenRecordVideoButton"].exists,
                      "Expected the Record Video button to expose its accessibility identifier")
    }

    func testWarpScreenExposesAccessibilityLabels() {
        openWarpScreen()

        let back = app.buttons["warpScreenBackButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertEqual(back.label, "Back",
                       "Expected the Back button to carry its accessibility label")

        XCTAssertEqual(app.buttons["warpScreenUploadReferenceButton"].label,
                       "Upload Reference Photo",
                       "Expected the upload button to carry its accessibility label")
    }

    func testBackButtonDismissesWarpScreen() {
        openWarpScreen()

        let back = app.buttons["warpScreenBackButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        // Click via a resolved coordinate rather than `back.click()`. Dismissing
        // the warp screen tears down the element the click is being dispatched
        // against, and XCUITest's post-click snapshot refresh then fails with
        // "No matches found for Descendant with identity binding to AX element".
        // A coordinate tap does not re-resolve the element after the hit.
        back.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

        // Returning to ContentView means the entry control is on screen again
        // and the warp screen's Back button is gone. Query the button freshly:
        // the `back` element's snapshot is invalidated once the view it belongs
        // to is torn down, and re-reading `.exists` on the stale handle raises
        // a snapshot error instead of returning false.
        let openWarp = app.buttons["mainWarpButton"]
        XCTAssertTrue(openWarp.waitForExistence(timeout: 10),
                      "Expected to return to ContentView after pressing Back")
        XCTAssertFalse(app.buttons["warpScreenBackButton"].exists,
                       "Expected the warp screen to be dismissed")
    }

    func testFilterPickerIsReachable() {
        openWarpScreen()

        let picker = app.descendants(matching: .any)["warpScreenFilterPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10),
                      "Expected the filter picker to expose its accessibility identifier")
    }
}
