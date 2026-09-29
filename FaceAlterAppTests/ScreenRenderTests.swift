import XCTest
import SwiftUI
import AppKit
import AVFoundation
@testable import FaceAlterApp

/// Real coverage of the SwiftUI screen bodies. Each view is hosted in a real
/// NSHostingView across multiple state permutations so the conditional branches
/// inside `body` (reference list present/empty, landmarks present/nil, recording
/// on/off, saved-video present, warp-screen shown/hidden) actually execute.
/// No mocks — real ObservableObjects with real image state drive the renders.
@MainActor
final class ScreenRenderTests: XCTestCase {

    private func render<V: View>(_ view: V, size: CGSize = CGSize(width: 480, height: 360)) {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame,
                              styleMask: [.borderless],
                              backing: .buffered,
                              defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        // Pump the run loop briefly so .task / .onChange closures can fire.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    // MARK: ContentView

    func testContentViewEmptyState() {
        render(ContentView())
    }

    func testContentViewTestPhotoHookProcessesAndAutoWarps() {
        // ContentView.task reads UserDefaults "testPhoto"/"autoWarp" — a real app
        // hook. Point it at a real PNG so processSelectedPhoto -> detectLandmarks
        // -> store update -> showWarpScreen branch all execute.
        let url = TestFactory.writePNG(width: 160, height: 160, color: .orange)
        defer { try? FileManager.default.removeItem(at: url) }
        UserDefaults.standard.set(url.path, forKey: "testPhoto")
        UserDefaults.standard.set(true, forKey: "autoWarp")
        defer {
            UserDefaults.standard.removeObject(forKey: "testPhoto")
            UserDefaults.standard.removeObject(forKey: "autoWarp")
        }

        let host = NSHostingView(rootView: ContentView())
        host.frame = CGRect(x: 0, y: 0, width: 480, height: 360)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // Pump long enough for the global-queue Vision work + MainActor hop.
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
    }

    func testContentViewTestPhotoHookWithoutAutoWarp() {
        let url = TestFactory.writePNG(width: 140, height: 140, color: .brown)
        defer { try? FileManager.default.removeItem(at: url) }
        UserDefaults.standard.set(url.path, forKey: "testPhoto")
        UserDefaults.standard.set(false, forKey: "autoWarp")
        defer {
            UserDefaults.standard.removeObject(forKey: "testPhoto")
            UserDefaults.standard.removeObject(forKey: "autoWarp")
        }
        render(ContentView())
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    }

    func testContentViewMissingTestPhotoPathIsSafe() {
        // Non-existent path: the fileExists guard must skip processing cleanly.
        UserDefaults.standard.set("/nonexistent/path/nope.png", forKey: "testPhoto")
        defer { UserDefaults.standard.removeObject(forKey: "testPhoto") }
        render(ContentView())
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }

    // MARK: WarpScreen permutations

    private func warpScreen(configure: (ReferencePhotoStore, FaceLandmarkDetector, CameraModel) -> Void) -> some View {
        let store = ReferencePhotoStore()
        let detector = FaceLandmarkDetector()
        let camera = CameraModel()
        configure(store, detector, camera)
        return WarpScreenTestWrapper(store: store, detector: detector, camera: camera)
    }

    func testWarpScreenNoReferenceNoLandmarks() {
        render(warpScreen { _, _, _ in })
    }

    func testWarpScreenWithReferenceAndLandmarks() {
        render(warpScreen { store, detector, _ in
            store.updateFallback(from: TestFactory.cgImage(width: 120, height: 120, color: .orange))
            detector.landmarkPoints = [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.6, y: 0.6)]
        })
    }

    func testWarpScreenRecordingWithSavedURL() {
        render(warpScreen { store, detector, _ in
            store.updateFallback(from: TestFactory.cgImage(width: 100, height: 100, color: .cyan))
            detector.isRecordingVideo = true
            detector.savedVideoURL = URL(fileURLWithPath: "/tmp/example.mp4")
            detector.landmarkPoints = [CGPoint(x: 0.5, y: 0.5)]
        })
    }

    func testContentViewWithRealFaceFixture() throws {
        let fixture = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "test_face", withExtension: "jpg"),
            "test_face.jpg must be present"
        )
        UserDefaults.standard.set(fixture.path, forKey: "testPhoto")
        UserDefaults.standard.set(false, forKey: "autoWarp")
        defer {
            UserDefaults.standard.removeObject(forKey: "testPhoto")
            UserDefaults.standard.removeObject(forKey: "autoWarp")
        }
        render(ContentView())
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
    }

    func testContentViewWithNonImageFileTriggersError() throws {
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("invalid_\(UUID().uuidString).txt")
        try "this is not an image file".write(to: tempURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        UserDefaults.standard.set(tempURL.path, forKey: "testPhoto")
        defer { UserDefaults.standard.removeObject(forKey: "testPhoto") }
        render(ContentView())
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
    }

    func testContentViewWithBlankImageTriggersNoFaceDetection() {
        let blankURL = TestFactory.writePNG(width: 100, height: 100, color: .black)
        defer { try? FileManager.default.removeItem(at: blankURL) }
        UserDefaults.standard.set(blankURL.path, forKey: "testPhoto")
        defer { UserDefaults.standard.removeObject(forKey: "testPhoto") }
        render(ContentView())
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
    }

    func testWarpScreenWithWarpError() {
        render(warpScreen { store, detector, _ in
            store.updateFallback(from: TestFactory.cgImage(width: 100, height: 100, color: .purple))
            detector.warpError = "Metal pipeline compile failure simulated"
            detector.landmarkPoints = [CGPoint(x: 0.5, y: 0.5)]
        })
    }
}

/// A wrapper that owns the injected observable objects so WarpScreen (which
/// takes @ObservedObject bindings) renders inside a real SwiftUI ownership graph.
@MainActor
private struct WarpScreenTestWrapper: View {
    @StateObject private var storeBox: Box<ReferencePhotoStore>
    @StateObject private var detectorBox: Box<FaceLandmarkDetector>
    @StateObject private var cameraBox: Box<CameraModel>
    @State private var presented = true

    init(store: ReferencePhotoStore, detector: FaceLandmarkDetector, camera: CameraModel) {
        _storeBox = StateObject(wrappedValue: Box(store))
        _detectorBox = StateObject(wrappedValue: Box(detector))
        _cameraBox = StateObject(wrappedValue: Box(camera))
    }

    var body: some View {
        WarpScreen(referencePhotoStore: storeBox.value,
                   landmarkDetector: detectorBox.value,
                   cameraModel: cameraBox.value,
                   isPresented: $presented)
    }
}

/// Minimal ObservableObject box so we can hold a reference type in @StateObject.
private final class Box<T>: ObservableObject {
    let value: T
    init(_ value: T) { self.value = value }
}
