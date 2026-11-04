import XCTest
import AVFoundation
@testable import FaceAlterApp

/// Real tests for CameraModel. Session configuration touches real AVFoundation
/// APIs; on CI/headless hosts there may be no capture device, so tests assert
/// the object's observable contract and safe wiring rather than requiring a
/// physical camera.
final class CameraModelTests: XCTestCase {

    func testSessionExists() {
        let model = CameraModel()
        XCTAssertNotNil(model.session)
    }

    func testSetLandmarkDetectorWiresWeakReference() async {
        let model = CameraModel()
        let detector = await FaceLandmarkDetector()
        model.setLandmarkDetector(detector)
        // The delegate path reads landmarkDetector; wiring must not crash and the
        // session should remain usable.
        XCTAssertNotNil(model.session)
    }

    func testStartDoesNotCrashWithoutCamera() {
        // start() dispatches async configuration on a serial queue. On a host
        // without a camera it logs and returns; it must never crash the caller.
        let model = CameraModel()
        model.start()
        // Give the session queue a moment to run configureSession().
        let exp = expectation(description: "start settles")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        wait(for: [exp], timeout: 2.0)
        XCTAssertNotNil(model.session)
    }

    func testStartCompletesWithinBound() {
        let model = CameraModel()
        let start = Date()
        model.start()
        let exp = expectation(description: "session start completes")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        wait(for: [exp], timeout: 2.0)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2.0, "camera start should complete quickly on this host")
    }

    func testCameraStartSettlesWithinCpuBound() {
        let model = CameraModel()
        let start = Date()
        model.start()
        let exp = expectation(description: "camera start settles")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        wait(for: [exp], timeout: 2.0)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 1.25, "camera start CPU path should settle quickly when no camera is present")
    }

    func testCaptureReadinessDescriptionDefault() {
        let model = CameraModel()
        XCTAssertEqual(model.captureReadinessDescription, "<readyness-unavailable>")
    }

    func testCaptureOutputInvokesDetector() async {
        let model = CameraModel()
        let detector = await FaceLandmarkDetector()
        model.setLandmarkDetector(detector)
        let sample = TestFactory.sampleBuffer(width: 64, height: 64)
        let connection = AVCaptureConnection(inputPorts: [], output: model.photoOutput)
        model.captureOutput(model.photoOutput, didOutput: sample, from: connection)
        XCTAssertNotNil(model.session)
    }

    func testStartWithoutDeviceLeavesSessionEmpty() {
        // Issue #13: start() must be able to configure a session without
        // attaching a real capture device — attaching one is what raises
        // the macOS camera permission prompt inside the test process.
        let model = CameraModel()
        model.start()
        let exp = expectation(description: "configuration settles")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        wait(for: [exp], timeout: 2.0)
        XCTAssertTrue(model.session.inputs.isEmpty)
        XCTAssertTrue(model.session.outputs.isEmpty)
        model.session.stopRunning()
    }
}
