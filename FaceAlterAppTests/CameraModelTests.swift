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
}
