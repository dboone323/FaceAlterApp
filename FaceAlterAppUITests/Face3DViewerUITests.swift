import XCTest

/// Real XCUITest coverage for `Face3DViewerScreen`.
///
/// Like the warp screen, the 3D viewer is gated on a real reference
/// (`main3DModelButton` is `.disabled(referencePhotoStore.references.isEmpty)`),
/// so it is unreachable in a test environment without a camera or file picker.
/// The app's DEBUG `-testPhoto` seam seeds the bundled `test_face.jpg` through
/// the real Vision detection path, exactly as a user upload would, so the
/// viewer opens with a fitted mesh and its export control is enabled.
///
/// XCUITest drives the real app process; `XCUIApplication` and every element
/// query are `@MainActor` on the macOS 27 SDK, so the suite is main-actor
/// isolated (required under Swift 6.4 strict concurrency).
@MainActor
final class Face3DViewerUITests: XCTestCase {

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
        app?.terminate()
        app = nil
        try await super.tearDown()
    }

    /// Navigates from launch into the 3D viewer. Mirrors the warp-screen flow:
    /// the entry button is disabled until Vision detection on the fixture
    /// produces a reference, so wait for it to enable before clicking.
    private func open3DViewer() {
        let open3D = app.buttons["main3DModelButton"]
        XCTAssertTrue(open3D.waitForExistence(timeout: 10),
                      "Expected the ContentView control that opens the 3D viewer")

        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: open3D)
        waitForExpectations(timeout: 30) { error in
            XCTAssertNil(error, "3D Model button never enabled — fixture detection did not produce a reference")
        }
        open3D.click()
    }

    func test3DViewerExposesViewerAndExportControls() {
        open3DViewer()

        // The Close and Export controls are plain SwiftUI buttons and always
        // surface in the accessibility tree. Their presence proves the viewer
        // body rendered (which runs fittedModel()/makeScene()).
        let close = app.buttons["Close 3D Viewer"]
        XCTAssertTrue(close.waitForExistence(timeout: 10),
                      "Expected the 3D viewer Close control to be present")

        let export = app.buttons["Export 3D Model"]
        XCTAssertTrue(export.waitForExistence(timeout: 10),
                      "Expected the Export 3D Model control to be present")
        XCTAssertTrue(export.isEnabled,
                      "Export must be enabled once a reference image exists")
    }

    func test3DViewerBackReturnsToContentView() {
        open3DViewer()

        let close = app.buttons["Close 3D Viewer"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        // Coordinate tap: dismissing the viewer tears down the element the click
        // targets, and a post-click snapshot refresh on the stale handle fails.
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

        let open3D = app.buttons["main3DModelButton"]
        XCTAssertTrue(open3D.waitForExistence(timeout: 10),
                      "Expected to return to ContentView after closing the viewer")
        XCTAssertFalse(app.buttons["Close 3D Viewer"].exists,
                       "Expected the viewer to be dismissed")
    }
}
