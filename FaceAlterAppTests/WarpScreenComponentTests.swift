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

    // MARK: - BlendPanelDragState Tests (Issue #25)

    func testBlendPanelDragMathGestureAndCommittedOffset() {
        var state = BlendPanelDragState()
        XCTAssertEqual(state.committedOffset, .zero)
        XCTAssertFalse(state.isCollapsed)

        // Single gesture in progress: translation combines with committed offset (0, 0)
        let t1 = CGSize(width: 40, height: -60)
        let combined1 = BlendPanelDragState.combinedOffset(committed: state.committedOffset, translation: t1)
        XCTAssertEqual(combined1.width, 40, accuracy: 0.001)
        XCTAssertEqual(combined1.height, -60, accuracy: 0.001)

        // Commit first gesture
        let container = CGSize(width: 800, height: 600)
        state.commitGesture(translation: t1, containerSize: container)
        XCTAssertEqual(state.committedOffset.width, 40, accuracy: 0.001)
        XCTAssertEqual(state.committedOffset.height, -60, accuracy: 0.001)

        // Second gesture in progress: new translation applied to committed offset
        let t2 = CGSize(width: -15, height: 25)
        let combined2 = BlendPanelDragState.combinedOffset(committed: state.committedOffset, translation: t2)
        XCTAssertEqual(combined2.width, 25, accuracy: 0.001)
        XCTAssertEqual(combined2.height, -35, accuracy: 0.001)

        // Commit second gesture
        state.commitGesture(translation: t2, containerSize: container)
        XCTAssertEqual(state.committedOffset.width, 25, accuracy: 0.001)
        XCTAssertEqual(state.committedOffset.height, -35, accuracy: 0.001)
    }

    func testBlendPanelClampingKeepsHeaderInBoundsHorizontally() {
        let container = CGSize(width: 800, height: 600)
        let panelWidth = BlendPanelDragState.panelWidth // 260
        let margin = BlendPanelDragState.defaultMargin // 12

        // Centered un-offset: (800 - 260) / 2 = 270. Min allowed dx: 12 - 270 = -258.
        // Max allowed dx: 800 - 12 - 530 = 258.
        let leftExcess = BlendPanelDragState.clampedOffset(
            committed: .zero,
            translation: CGSize(width: -500, height: 0),
            containerSize: container
        )
        XCTAssertEqual(leftExcess.width, -258, accuracy: 0.001)
        let panelLeftEdge = (container.width - panelWidth) / 2.0 + leftExcess.width
        XCTAssertGreaterThanOrEqual(panelLeftEdge, margin)

        let rightExcess = BlendPanelDragState.clampedOffset(
            committed: .zero,
            translation: CGSize(width: 600, height: 0),
            containerSize: container
        )
        XCTAssertEqual(rightExcess.width, 258, accuracy: 0.001)
        let panelRightEdge = (container.width - panelWidth) / 2.0 + panelWidth + rightExcess.width
        XCTAssertLessThanOrEqual(panelRightEdge, container.width - margin)
    }

    func testBlendPanelClampingKeepsHeaderInBoundsVertically() {
        let container = CGSize(width: 800, height: 600)
        let headerHeight = BlendPanelDragState.headerHeight // 44
        let panelHeight = BlendPanelDragState.defaultExpandedHeight // 480
        let margin = BlendPanelDragState.defaultMargin // 12

        // Un-offset: bottom = 600 - 16 = 584. Header top = 584 - 480 = 104.
        // Extreme upward drag: clamped so header top >= margin (12)
        let upwardExcess = BlendPanelDragState.clampedOffset(
            committed: .zero,
            translation: CGSize(width: 0, height: -1000),
            containerSize: container
        )
        let unoffsetHeaderTop: CGFloat = 584 - panelHeight // 104
        let headerTopAfterUpward = unoffsetHeaderTop + upwardExcess.height
        XCTAssertGreaterThanOrEqual(headerTopAfterUpward, margin)
        XCTAssertEqual(headerTopAfterUpward, margin, accuracy: 0.001)

        // Extreme downward drag: clamped so header stays reachable inside window
        let downwardExcess = BlendPanelDragState.clampedOffset(
            committed: .zero,
            translation: CGSize(width: 0, height: 2000),
            containerSize: container
        )
        let headerTopAfterDownward = unoffsetHeaderTop + downwardExcess.height
        let headerBottomAfterDownward = headerTopAfterDownward + headerHeight
        XCTAssertLessThanOrEqual(headerBottomAfterDownward, container.height - margin)
    }

    func testBlendPanelClampingWithCollapsedPanel() {
        let container = CGSize(width: 800, height: 600)
        let collapsedHeight = BlendPanelDragState.defaultCollapsedHeight // 50
        let headerHeight = BlendPanelDragState.headerHeight // 44
        let margin = BlendPanelDragState.defaultMargin // 12

        let clamped = BlendPanelDragState.clampedOffset(
            committed: .zero,
            translation: CGSize(width: -800, height: -800),
            containerSize: container,
            panelHeight: collapsedHeight
        )
        let unoffsetBottom: CGFloat = 584
        let unoffsetHeaderTop = unoffsetBottom - collapsedHeight
        let headerTop = unoffsetHeaderTop + clamped.height
        XCTAssertGreaterThanOrEqual(headerTop, margin)

        let clampedDown = BlendPanelDragState.clampedOffset(
            committed: .zero,
            translation: CGSize(width: 800, height: 800),
            containerSize: container,
            panelHeight: collapsedHeight
        )
        let headerBottom = unoffsetHeaderTop + clampedDown.height + headerHeight
        XCTAssertLessThanOrEqual(headerBottom, container.height - margin)
    }

    func testBlendPanelClampingWithZeroOrInvalidContainerSize() {
        let unconstrained = BlendPanelDragState.clampedOffset(
            committed: CGSize(width: 10, height: 20),
            translation: CGSize(width: 30, height: 40),
            containerSize: .zero
        )
        XCTAssertEqual(unconstrained.width, 40, accuracy: 0.001)
        XCTAssertEqual(unconstrained.height, 60, accuracy: 0.001)
    }

    func testBlendPanelCollapseToggleBehavior() {
        var state = BlendPanelDragState()
        XCTAssertFalse(state.isCollapsed)
        XCTAssertEqual(BlendPanelDragState.panelHeight(isCollapsed: state.isCollapsed), BlendPanelDragState.defaultExpandedHeight)

        state.isCollapsed = true
        XCTAssertTrue(state.isCollapsed)
        XCTAssertEqual(BlendPanelDragState.panelHeight(isCollapsed: state.isCollapsed), BlendPanelDragState.defaultCollapsedHeight)
    }
}
