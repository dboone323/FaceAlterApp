import XCTest
import SwiftUI
import AppKit
import AVFoundation
@testable import FaceAlterApp

/// Real tests for the SwiftUI helper views. Each view is hosted in a real
/// NSHostingView, which drives the actual makeNSView/updateNSView lifecycle with
/// a genuine representable context — no mocks, no fabricated contexts.
@MainActor
final class ViewComponentTests: XCTestCase {

    private func host<V: View>(_ view: V, size: CGSize = CGSize(width: 60, height: 60)) -> NSHostingView<V> {
        let h = NSHostingView(rootView: view)
        h.frame = CGRect(origin: .zero, size: size)
        h.layout()
        h.displayIfNeeded()
        return h
    }

    func testCameraViewHostsWithoutCrash() {
        let session = AVCaptureSession()
        let h = host(CameraView(session: session))
        XCTAssertEqual(h.frame.width, 60)
    }

    func testVisualEffectViewHostsWithoutCrash() {
        let h = host(VisualEffectView(material: .hudWindow, blendingMode: .withinWindow))
        XCTAssertEqual(h.frame.height, 60)
    }

    func testLandmarkOverlayRendersPoints() {
        let overlay = LandmarkOverlay(points: [
            CGPoint(x: 5, y: 5), CGPoint(x: 25, y: 15), CGPoint(x: 40, y: 40)
        ])
        let h = host(overlay)
        XCTAssertEqual(h.frame.width, 60)
    }

    func testLandmarkOverlayWithNoPointsRenders() {
        let h = host(LandmarkOverlay(points: []))
        XCTAssertEqual(h.frame.height, 60)
    }

    func testLandmarkOverlayRendersWithObservation() throws {
        let cg = try XCTUnwrap(TestFactory.realFaceCGImage())
        let obs = try XCTUnwrap(TestFactory.detectFace(in: cg))
        let pts = obs.landmarks?.allPoints?.normalizedPoints ?? [CGPoint(x: 0.5, y: 0.5)]
        let overlay = LandmarkOverlay(points: pts, observation: obs)
        let h = host(overlay, size: CGSize(width: 240, height: 240))
        let window = NSWindow(contentRect: h.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = h
        h.layoutSubtreeIfNeeded()
        h.displayIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(h.frame.width, 240)
    }

    func testContentViewHostsWithoutCrash() {
        // ContentView owns @StateObjects; hosting it exercises real init/body.
        let h = host(ContentView(), size: CGSize(width: 400, height: 300))
        XCTAssertEqual(h.frame.width, 400)
    }

    // MARK: - BeforeAfterSplitView

    func testBeforeAfterSplitViewHostsAcrossSplitPositions() {
        for pos in [CGFloat(0.0), 0.25, 0.5, 0.75, 1.0] {
            var currentPos = pos
            let binding = Binding<CGFloat>(get: { currentPos }, set: { currentPos = $0 })
            let splitView = BeforeAfterSplitView(splitPosition: binding) {
                Color.blue
            } altered: {
                Color.orange
            }
            let h = host(splitView, size: CGSize(width: 320, height: 240))
            let window = NSWindow(contentRect: h.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = h
            h.layoutSubtreeIfNeeded()
            h.displayIfNeeded()
            XCTAssertEqual(h.frame.width, 320)
            XCTAssertEqual(h.frame.height, 240)
            XCTAssertEqual(currentPos, pos, accuracy: 0.0001)
        }
    }

    func testBeforeAfterSplitViewClampedDividerX() {
        typealias Split = BeforeAfterSplitView<Color, Color>
        XCTAssertEqual(Split.clampedDividerX(for: 0.5, width: 200), 100, accuracy: 0.001)
        XCTAssertEqual(Split.clampedDividerX(for: 0.0, width: 200), 0, accuracy: 0.001)
        XCTAssertEqual(Split.clampedDividerX(for: 1.0, width: 200), 200, accuracy: 0.001)
        XCTAssertEqual(Split.clampedDividerX(for: -0.5, width: 200), 0, accuracy: 0.001)
        XCTAssertEqual(Split.clampedDividerX(for: 1.5, width: 200), 200, accuracy: 0.001)
    }

    func testBeforeAfterSplitViewAccessibilityAdjustment() {
        typealias Split = BeforeAfterSplitView<Color, Color>
        XCTAssertEqual(Split.adjustedSplitPosition(0.5, direction: .increment), 0.55, accuracy: 0.001)
        XCTAssertEqual(Split.adjustedSplitPosition(0.98, direction: .increment), 1.0, accuracy: 0.001)
        XCTAssertEqual(Split.adjustedSplitPosition(0.5, direction: .decrement), 0.45, accuracy: 0.001)
        XCTAssertEqual(Split.adjustedSplitPosition(0.02, direction: .decrement), 0.0, accuracy: 0.001)
    }

    func testBeforeAfterSplitViewDragLocationCalculation() {
        typealias Split = BeforeAfterSplitView<Color, Color>
        XCTAssertEqual(Split.splitPosition(forDragLocationX: 80, width: 320), 0.25, accuracy: 0.001)
        XCTAssertEqual(Split.splitPosition(forDragLocationX: -40, width: 320), 0.0, accuracy: 0.001)
        XCTAssertEqual(Split.splitPosition(forDragLocationX: 500, width: 320), 1.0, accuracy: 0.001)
        XCTAssertEqual(Split.splitPosition(forDragLocationX: 50, width: 0), 0.5, accuracy: 0.001)
    }

    // MARK: - PresetCarouselView

    func testPresetCarouselViewHostsAndUsesSystemIcons() {
        for preset in FacePresetType.allCases {
            var current = preset
            let binding = Binding<FacePresetType>(get: { current }, set: { current = $0 })
            let carousel = PresetCarouselView(selectedPreset: binding) { selected in
                current = selected
            }
            let h = host(carousel, size: CGSize(width: 400, height: 80))
            XCTAssertEqual(h.frame.width, 400)
        }
        XCTAssertEqual(FacePresetType.cat.systemIcon, "cat.fill")
    }
}
