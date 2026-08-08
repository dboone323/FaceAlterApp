import XCTest
import AVFoundation
import CoreMedia
import Vision
@testable import FaceAlterApp

/// Real tests for FaceTrackingSession (@MainActor). The session owns a
/// `VNTrackObjectRequest` re-seeded by `VNDetectFaceLandmarksRequest` whenever
/// confidence drops — a pure Vision state machine with NO camera or ARKit
/// dependency at runtime (it takes a CMSampleBuffer, like the detector). Driven
/// here with genuine sample buffers: a real face fixture so detection locks,
/// and a solid-color frame so tracking falls back to a no-face state.
@MainActor
final class FaceTrackingSessionTests: XCTestCase {

    /// Poll until `predicate` is true or the timeout elapses. The session
    /// publishes results back to the main actor via `Task { @MainActor }`, so
    /// we must yield for those Tasks to land. The closure is NOT @Sendable:
    /// this @MainActor test class reads main-actor-isolated session state, and
    /// a @Sendable closure is forbidden from touching it under strict
    /// concurrency.
    private func awaitPublished(_ predicate: () -> Bool,
                                timeout: TimeInterval = 2,
                                file: StaticString = #filePath, line: UInt = #line) async {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Published state did not settle within \(timeout)s",
                file: file, line: line)
    }

    // MARK: - Detection / lock

    /// A real face fixture fed through `ingest` must be detected and locked:
    /// a tracked observation is published with landmark points.
    func testRealFaceFrameLocksTracking() async throws {
        let session = FaceTrackingSession()
        let face = try XCTUnwrap(TestFactory.realFaceCGImage())
        let buffer = TestFactory.sampleBuffer(from: face)

        session.ingest(sampleBuffer: buffer)
        // Poll for the published observation itself — `trackingConfidence` is
        // updated synchronously inside process, but `trackedObservation` lands
        // one Task hop later, so asserting on it requires waiting for it.
        await awaitPublished { session.trackedObservation != nil }

        XCTAssertGreaterThan(session.trackingConfidence, 0.5,
                              "A real face frame should lock tracking")
        XCTAssertNotNil(session.trackedObservation,
                         "A detected face should publish an observation")
        // The tracked observation carries landmarks, which the session maps to
        // absolute points relative to the bounding box.
        XCTAssertNotNil(session.landmarkPoints)
        XCTAssertFalse(session.landmarkPoints?.isEmpty ?? true,
                        "Landmarks should be projected to absolute points")
    }

    // MARK: - Tracking continuity

    /// Two consecutive real-face frames should keep the same high confidence
    /// (the second advances the lightweight tracker rather than re-detecting).
    func testConsecutiveFaceFramesKeepTracking() async throws {
        let session = FaceTrackingSession()
        let face = try XCTUnwrap(TestFactory.realFaceCGImage())
        let buffer = TestFactory.sampleBuffer(from: face)

        session.ingest(sampleBuffer: buffer)
        await awaitPublished { session.trackedObservation != nil }
        let locked = session.trackingConfidence
        XCTAssertGreaterThan(locked, 0.5)

        session.ingest(sampleBuffer: buffer)
        await awaitPublished { session.trackedObservation != nil }

        XCTAssertGreaterThan(session.trackingConfidence, 0.5,
                              "Continuous tracking should remain locked")
    }

    // MARK: - No-face / reset

    /// A solid-color frame contains no face, so detection yields nothing and
    /// confidence stays at 0 (tracker is nil / not locked).
    func testSolidFrameDoesNotLock() async {
        let session = FaceTrackingSession()
        let solid = TestFactory.sampleBuffer(width: 64, height: 64)

        session.ingest(sampleBuffer: solid)
        // Give the async publish a chance, then assert it never locked.
        try? await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(session.trackingConfidence, 0,
                       "A featureless frame must not produce a locked track")
        XCTAssertNil(session.trackedObservation)
    }

    /// After a locked frame, `reset()` must clear all published state.
    func testResetClearsState() async throws {
        let session = FaceTrackingSession()
        let face = try XCTUnwrap(TestFactory.realFaceCGImage())
        let buffer = TestFactory.sampleBuffer(from: face)

        session.ingest(sampleBuffer: buffer)
        await awaitPublished { session.trackedObservation != nil }
        XCTAssertGreaterThan(session.trackingConfidence, 0.5)

        session.reset()
        await awaitPublished { session.trackedObservation == nil }

        XCTAssertNil(session.trackedObservation)
        XCTAssertNil(session.landmarkPoints)
        XCTAssertEqual(session.trackingConfidence, 0)
    }
}
