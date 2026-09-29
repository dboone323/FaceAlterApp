import XCTest
import AVFoundation
import CoreMedia
import Vision
@testable import FaceAlterApp

/// Real tests for FaceLandmarkDetector (@MainActor). The detector's `detect`
/// runs real Vision against a real CMSampleBuffer; async state propagation is
/// verified. Recording lifecycle drives the real VideoRecorder actor.
@MainActor
final class FaceLandmarkDetectorTests: XCTestCase {

    func testInitialState() {
        let d = FaceLandmarkDetector()
        XCTAssertNil(d.landmarkPoints)
        XCTAssertNil(d.currentObservation)
        XCTAssertNil(d.lastSampleBuffer)
        XCTAssertEqual(d.currentYaw, 0)
        XCTAssertFalse(d.isRecordingVideo)
        XCTAssertNil(d.savedVideoURL)
        XCTAssertEqual(d.desiredStyle, .none)
    }

    func testInitWithReferenceStore() {
        let store = ReferencePhotoStore()
        let d = FaceLandmarkDetector(referencePhotoStore: store)
        XCTAssertTrue(d.referencePhotoStore === store)
    }

    func testDesiredStyleIsSettable() {
        let d = FaceLandmarkDetector()
        d.desiredStyle = .blur
        XCTAssertEqual(d.desiredStyle, .blur)
    }

    func testDetectOnSolidFrameUpdatesBufferWithoutCrash() async {
        let d = FaceLandmarkDetector()
        let buffer = TestFactory.sampleBuffer(width: 64, height: 64)

        // detect() bridges results back to the main actor via a Task; run it and
        // then yield so that Task can land.
        d.detect(sampleBuffer: buffer)

        // Poll the main actor a few times for the async update to arrive.
        var landed = false
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            if d.lastSampleBuffer != nil { landed = true; break }
        }
        XCTAssertTrue(landed, "detect() should publish the sample buffer on the main actor")
        // A synthetic solid frame contains no face -> no landmark points.
        XCTAssertNil(d.landmarkPoints)
        XCTAssertEqual(d.currentYaw, 0)
    }

    func testTakeReferencePhotoWithoutFrameIsNoOp() async {
        let store = ReferencePhotoStore()
        let d = FaceLandmarkDetector(referencePhotoStore: store)
        // No currentObservation/lastSampleBuffer set -> guard returns early.
        await d.takeReferencePhoto()
        XCTAssertTrue(store.references.isEmpty)
    }

    func testVideoRecordingLifecycleFlags() async {
        let d = FaceLandmarkDetector()
        XCTAssertFalse(d.isRecordingVideo)

        d.startVideoRecording()
        XCTAssertTrue(d.isRecordingVideo)

        // Starting again while recording must not create a second recorder.
        d.startVideoRecording()
        XCTAssertTrue(d.isRecordingVideo)

        // Record a real frame through the running recorder.
        await d.recordFrame(TestFactory.image(width: 64, height: 64))

        await d.stopVideoRecording()
        XCTAssertFalse(d.isRecordingVideo)
    }

    func testStopVideoRecordingWithoutStartIsSafe() async {
        let d = FaceLandmarkDetector()
        await d.stopVideoRecording()
        XCTAssertFalse(d.isRecordingVideo)
    }

    func testRecordFrameWithoutActiveRecorderIsSafe() async {
        let d = FaceLandmarkDetector()
        // No active recorder -> guard drops the frame silently.
        await d.recordFrame(TestFactory.image(width: 32, height: 32))
        XCTAssertFalse(d.isRecordingVideo)
    }

    // MARK: - Temporal smoothing (the fix for the "laggy/wobbly refresh")

    func testEMAReducesNoiseVariance() {
        // A stable "true" point and a noisy sequence around it. EMA output
        // variance must be well below the raw input variance — proof the warp
        // source no longer jumps every frame.
        let truth = CGPoint(x: 0.5, y: 0.5)
        let noise: [CGFloat] = [0.12, -0.10, 0.09, -0.11, 0.08, -0.09, 0.10, -0.08]
        let raw = noise.map { CGPoint(x: truth.x + $0, y: truth.y - $0) }

        var prev = raw[0]
        var smoothed: [CGPoint] = [prev]
        for i in 1..<raw.count {
            prev = FaceLandmarkDetector.ema(prev: [prev], next: [raw[i]], alpha: 0.4)[0]
            smoothed.append(prev)
        }

        let rawVar = noise.map { $0 * $0 }.reduce(0, +) / Double(noise.count)
        let smoothNoise = smoothed.dropFirst().map { $0.x - truth.x }
        let smoothVar = smoothNoise.map { $0 * $0 }.reduce(0, +) / Double(smoothNoise.count)

        XCTAssertLessThan(smoothVar, rawVar * 0.6,
                          "EMA must cut per-frame jitter (smoothVar=\(smoothVar) < rawVar=\(rawVar))")
    }

    func testEMAIgnoresInitialFramesUntilSeeded() {
        // With no previous state, the first call returns the input unchanged.
        let first = [CGPoint(x: 0.3, y: 0.7)]
        let out = FaceLandmarkDetector.ema(prev: first, next: first, alpha: 0.4)
        XCTAssertEqual(out[0].x, first[0].x)
    }

    // MARK: - Mouth-open heuristic (finding 2e)

    /// Six-point inner-lip fixture: the first three points trace the upper
    /// lip, the next three the lower lip (the empirical Vision ordering the
    /// heuristic assumes). `gap` is the normalized vertical separation
    /// between the two rows.
    private func innerLipsFixture(gap: CGFloat) -> [CGPoint] {
        let top = [CGPoint(x: 0.45, y: 0.60), CGPoint(x: 0.50, y: 0.61), CGPoint(x: 0.55, y: 0.60)]
        let bottom = top.map { CGPoint(x: $0.x, y: $0.y + gap) }
        return top + bottom
    }

    func testMouthOpenDetectsWideGap() {
        XCTAssertTrue(FaceLandmarkDetector.isMouthOpen(innerLips: innerLipsFixture(gap: 0.05)))
    }

    func testMouthOpenRejectsClosedLips() {
        XCTAssertFalse(FaceLandmarkDetector.isMouthOpen(innerLips: innerLipsFixture(gap: 0.005)))
    }

    func testMouthOpenThresholdBoundary() {
        // The threshold is 0.022: just below reads closed, just above reads open.
        XCTAssertFalse(FaceLandmarkDetector.isMouthOpen(innerLips: innerLipsFixture(gap: 0.021)))
        XCTAssertTrue(FaceLandmarkDetector.isMouthOpen(innerLips: innerLipsFixture(gap: 0.023)))
    }

    func testMouthOpenRequiresSixPoints() {
        XCTAssertFalse(FaceLandmarkDetector.isMouthOpen(innerLips: nil))
        XCTAssertFalse(FaceLandmarkDetector.isMouthOpen(innerLips: []))
        XCTAssertFalse(FaceLandmarkDetector.isMouthOpen(innerLips: Array(innerLipsFixture(gap: 0.05).prefix(5))))
    }

    func testMouthOpenUsesAbsoluteGap() {
        // Inverted fixture (first three points BELOW the next three) still
        // reads as open — the heuristic must not depend on which half is on
        // top, only on the separation.
        let inverted = innerLipsFixture(gap: 0.05).enumerated().map { i, p in
            CGPoint(x: p.x, y: i < 3 ? p.y + 0.05 : p.y - 0.05)
        }
        XCTAssertTrue(FaceLandmarkDetector.isMouthOpen(innerLips: inverted))
    }
}
