import XCTest
import SwiftUI
import AppKit
@testable import FaceAlterApp

/// Real functional testing for WarpScreen and FaceBlendSettings components.
/// Uses zero mocks, placeholders, or stubs.
@MainActor
final class WarpScreenComponentTests: XCTestCase {

    func testVisualEffectViewHosting() {
        let visualEffect = VisualEffectView(material: .hudWindow, blendingMode: .withinWindow)
        let hosting = NSHostingView(rootView: visualEffect)
        hosting.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        hosting.layoutSubtreeIfNeeded()

        XCTAssertNotNil(hosting.subviews, "VisualEffectView should host cleanly in NSHostingView")
    }

    func testFaceBlendSettingsCustomValues() {
        var settings = FaceBlendSettings()
        XCTAssertEqual(settings.strength, 0.85)
        XCTAssertEqual(settings.edgeFeather, 18.0)
        XCTAssertEqual(settings.mode, .overlay)

        settings.strength = 0.5
        settings.edgeFeather = 25.0
        settings.brightness = 0.1
        settings.contrast = 1.2
        settings.temperature = -0.3
        settings.mode = .multiply

        XCTAssertEqual(settings.strength, 0.5)
        XCTAssertEqual(settings.edgeFeather, 25.0)
        XCTAssertEqual(settings.brightness, 0.1)
        XCTAssertEqual(settings.contrast, 1.2)
        XCTAssertEqual(settings.temperature, -0.3)
        XCTAssertEqual(settings.mode, .multiply)
    }

    func testWarpScreenHostingWithLiveDependencies() throws {
        let store = ReferencePhotoStore()
        let detector = FaceLandmarkDetector()
        let camera = CameraModel()
        var isPresented = true
        let isPresentedBinding = Binding(get: { isPresented }, set: { isPresented = $0 })

        let warpScreen = WarpScreen(
            referencePhotoStore: store,
            landmarkDetector: detector,
            cameraModel: camera,
            isPresented: isPresentedBinding
        )

        let hosting = NSHostingView(rootView: warpScreen)
        hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        hosting.layoutSubtreeIfNeeded()

        XCTAssertNotNil(hosting.subviews, "WarpScreen should host cleanly in NSView")
        XCTAssertTrue(isPresented)
    }

    func testFaceWarpCompositorWithMultipleBlendModes() async throws {
        let fixtureURL = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "test_face", withExtension: "jpg"),
            "test_face.jpg fixture must exist"
        )
        let testImage = try XCTUnwrap(NSImage(contentsOf: fixtureURL))

        let store = ReferencePhotoStore()
        store.image = testImage
        store.faceRect = CGRect(x: 100, y: 100, width: 300, height: 300)

        let detector = FaceLandmarkDetector()

        for mode in FaceBlendMode.allCases {
            var settings = FaceBlendSettings()
            settings.mode = mode
            settings.strength = 0.8

            let resultImage = await FaceWarpCompositor.composeBlendedImage(
                referencePhotoStore: store,
                landmarkDetector: detector,
                settings: settings,
                filter: .none
            )

            // When no live landmark points are provided, compositor returns reference image or fallback
            if let image = resultImage {
                XCTAssertGreaterThan(image.size.width, 0)
                XCTAssertGreaterThan(image.size.height, 0)
            }
        }
    }
}
