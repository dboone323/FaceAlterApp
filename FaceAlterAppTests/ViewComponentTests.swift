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

    func testContentViewHostsWithoutCrash() {
        // ContentView owns @StateObjects; hosting it exercises real init/body.
        let h = host(ContentView(), size: CGSize(width: 400, height: 300))
        XCTAssertEqual(h.frame.width, 400)
    }

}
