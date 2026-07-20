import XCTest
import os.log
import Vision
import CoreMedia
@testable import FaceAlterApp

/// Real tests for the logging infrastructure and Sendable bridge wrappers.
final class AppLoggerTests: XCTestCase {

    func testLoggerCategoriesExist() {
        // Each category logger must be a usable os.Logger. Emitting is side-effect
        // free from the test's perspective but exercises the real code paths.
        AppLogger.camera.debug("camera test")
        AppLogger.warping.debug("warping test")
        AppLogger.recording.debug("recording test")
        AppLogger.photoProcessing.debug("photo test")
        AppLogger.ui.debug("ui test")
        AppLogger.general.debug("general test")
        XCTAssertFalse(AppLogger.subsystem.isEmpty)
    }

    func testLogErrorHelpers() {
        AppLogger.logError(AppLogger.general, category: "unit", message: "no error object")
        AppLogger.logError(AppLogger.general, category: "unit", message: "with error",
                           error: NSError(domain: "test", code: 1))
    }

    func testLogWarningAndDebugHelpers() {
        AppLogger.logWarning(AppLogger.general, message: "a warning")
        AppLogger.logDebug(AppLogger.general, message: "a debug line")
    }
}

final class SendableWrapperTests: XCTestCase {

    func testSendableFaceObservationHoldsObservation() {
        let obs = VNFaceObservation(boundingBox: CGRect(x: 0, y: 0, width: 1, height: 1))
        let wrapped = SendableFaceObservation(observation: obs)
        XCTAssertEqual(wrapped.observation.boundingBox, obs.boundingBox)
    }

    func testSendableSampleBufferHoldsBuffer() {
        let buffer = TestFactory.sampleBuffer(width: 32, height: 32)
        let wrapped = SendableSampleBuffer(buffer: buffer)
        XCTAssertTrue(CMSampleBufferIsValid(wrapped.buffer))
    }
}
