import XCTest

/// Real XCUITest coverage for `Face3DViewerScreen`.
///
/// Drives the real running app with zero mocks, placeholders, or stubs.
/// The fixture photo is injected via `-testPhoto` so the viewer opens
/// with a genuinely fitted 3D mesh and active export controls.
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
        if let app = app {
            if testRun?.hasSucceeded == false {
                UITestActivity.attachScreenshot(of: app.windows.firstMatch, named: "Face3DViewer_Failure_Screenshot")
                UITestActivity.attachHierarchy(of: app, named: "Face3DViewer_Failure_Hierarchy")
            }
            app.terminate()
        }
        app = nil
        try await super.tearDown()
    }

    /// Navigates from launch into the 3D viewer.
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
        UITestActivity.step("Verify 3D viewer title and controls") { _ in
            open3DViewer()

            let title = app.staticTexts["3D Face Model"]
            XCTAssertTrue(title.waitForExistence(timeout: 10),
                          "Expected the 3D viewer header title")

            let close = app.buttons["face3DViewerCloseButton"]
            XCTAssertTrue(close.waitForExistence(timeout: 10),
                          "Expected the 3D viewer Close control to be present")

            let export = app.buttons["face3DViewerExportButton"]
            XCTAssertTrue(export.waitForExistence(timeout: 10),
                          "Expected the Export 3D Model control to be present")
            XCTAssertTrue(export.isEnabled,
                          "Export must be enabled once a reference image exists")
        }
    }

    func test3DViewerBackReturnsToContentView() {
        UITestActivity.step("Close 3D viewer and return to ContentView") { _ in
            open3DViewer()

            let close = app.buttons["face3DViewerCloseButton"]
            XCTAssertTrue(close.waitForExistence(timeout: 10))
            if close.isHittable {
                close.click()
            } else {
                close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            }

            let open3D = app.buttons["main3DModelButton"]
            XCTAssertTrue(open3D.waitForExistence(timeout: 10),
                          "Expected to return to ContentView after closing the viewer")
            XCTAssertFalse(app.buttons["face3DViewerCloseButton"].exists,
                           "Expected the viewer to be dismissed")
        }
    }
}
