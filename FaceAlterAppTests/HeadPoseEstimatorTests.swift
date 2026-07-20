import XCTest
import Vision
import CoreGraphics
@testable import FaceAlterApp

/// Real unit tests for the 3D pose estimation. Each case feeds hand-built
/// landmark point sets (normalised, Vision's bottom-left / y-up convention) to
/// the pure estimator and asserts the yaw/roll *sign* and rough magnitude the
/// geometry implies. No mocks — the math is exercised directly.
final class HeadPoseEstimatorTests: XCTestCase {

    private typealias Pts = [CGPoint]

    /// Frontal face: eyes level, nose centred between eyes -> yaw~0, roll~0.
    func testFrontalFaceIsNearZeroYawAndRoll() {
        let leftEye: Pts  = [CGPoint(x: 0.38, y: 0.6), CGPoint(x: 0.42, y: 0.6)]
        let rightEye: Pts = [CGPoint(x: 0.58, y: 0.6), CGPoint(x: 0.62, y: 0.6)]
        let nose: Pts     = [CGPoint(x: 0.5, y: 0.5)]            // centred between eyes
        let outerLips: Pts = [CGPoint(x: 0.4, y: 0.35), CGPoint(x: 0.5, y: 0.32),
                              CGPoint(x: 0.6, y: 0.35), CGPoint(x: 0.5, y: 0.38),
                              CGPoint(x: 0.4, y: 0.35), CGPoint(x: 0.6, y: 0.35)]
        let pose = HeadPoseEstimator.estimate(leftEye: leftEye, rightEye: rightEye,
                                              nose: nose, outerLips: outerLips)
        XCTAssertNotNil(pose)
        XCTAssertLessThan(abs(pose!.yaw), 0.15, "frontal nose should give ~0 yaw")
        XCTAssertLessThan(abs(pose!.roll), 0.05, "level eyes should give ~0 roll")
    }

    /// Head turned right: nose shifted right of eye midpoint -> positive yaw.
    func testHeadTurnedRightGivesPositiveYaw() {
        let leftEye: Pts  = [CGPoint(x: 0.38, y: 0.6), CGPoint(x: 0.42, y: 0.6)]
        let rightEye: Pts = [CGPoint(x: 0.58, y: 0.6), CGPoint(x: 0.62, y: 0.6)]
        let nose: Pts     = [CGPoint(x: 0.62, y: 0.5)]           // shifted right of eye mid (0.5)
        let outerLips: Pts = [CGPoint(x: 0.55, y: 0.35), CGPoint(x: 0.65, y: 0.32),
                              CGPoint(x: 0.72, y: 0.35), CGPoint(x: 0.6, y: 0.38),
                              CGPoint(x: 0.5, y: 0.35), CGPoint(x: 0.72, y: 0.35)]
        let pose = HeadPoseEstimator.estimate(leftEye: leftEye, rightEye: rightEye,
                                              nose: nose, outerLips: outerLips)
        XCTAssertNotNil(pose)
        XCTAssertGreaterThan(pose!.yaw, 0.1, "nose right of eye-mid should give positive yaw")
    }

    /// Head turned left: nose shifted left of eye midpoint -> negative yaw.
    func testHeadTurnedLeftGivesNegativeYaw() {
        let leftEye: Pts  = [CGPoint(x: 0.38, y: 0.6), CGPoint(x: 0.42, y: 0.6)]
        let rightEye: Pts = [CGPoint(x: 0.58, y: 0.6), CGPoint(x: 0.62, y: 0.6)]
        let nose: Pts     = [CGPoint(x: 0.38, y: 0.5)]           // shifted left of eye mid (0.5)
        let outerLips: Pts = [CGPoint(x: 0.28, y: 0.35), CGPoint(x: 0.35, y: 0.32),
                              CGPoint(x: 0.45, y: 0.35), CGPoint(x: 0.4, y: 0.38),
                              CGPoint(x: 0.3, y: 0.35), CGPoint(x: 0.45, y: 0.35)]
        let pose = HeadPoseEstimator.estimate(leftEye: leftEye, rightEye: rightEye,
                                              nose: nose, outerLips: outerLips)
        XCTAssertNotNil(pose)
        XCTAssertLessThan(pose!.yaw, -0.1, "nose left of eye-mid should give negative yaw")
    }

    /// Tilted head: right eye higher than left -> positive roll (clockwise).
    func testTiltedHeadGivesPositiveRoll() {
        let leftEye: Pts  = [CGPoint(x: 0.38, y: 0.55), CGPoint(x: 0.42, y: 0.55)]
        let rightEye: Pts = [CGPoint(x: 0.58, y: 0.68), CGPoint(x: 0.62, y: 0.68)] // higher (y-up)
        let nose: Pts     = [CGPoint(x: 0.5, y: 0.5)]
        let outerLips: Pts = [CGPoint(x: 0.4, y: 0.35), CGPoint(x: 0.5, y: 0.32),
                              CGPoint(x: 0.6, y: 0.35), CGPoint(x: 0.5, y: 0.38),
                              CGPoint(x: 0.4, y: 0.35), CGPoint(x: 0.6, y: 0.35)]
        let pose = HeadPoseEstimator.estimate(leftEye: leftEye, rightEye: rightEye,
                                              nose: nose, outerLips: outerLips)
        XCTAssertNotNil(pose)
        XCTAssertGreaterThan(pose!.roll, 0.05, "right eye higher should give positive roll")
    }

    /// Missing landmarks must yield nil, never a garbage pose.
    func testMissingLandmarksYieldsNil() {
        let pose = HeadPoseEstimator.estimate(leftEye: [], rightEye: [], nose: [], outerLips: [])
        XCTAssertNil(pose)
    }

    // MARK: - PoseTransformer (pure rotation math)

    /// Rotate must be identity for zero angles (delta = 0).
    func testRotateIdentityAtZeroDelta() {
        let pts = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: -0.3, y: 0.05)]
        let out = PoseTransformer.rotate(points: pts, yaw: 0, pitch: 0, roll: 0)
        XCTAssertEqual(out.count, pts.count)
        for (a, b) in zip(pts, out) {
            XCTAssertEqual(a.x, b.x, accuracy: 1e-9)
            XCTAssertEqual(a.y, b.y, accuracy: 1e-9)
        }
    }

    /// Rotating (0, 0.5) by +45° roll -> (-0.3536, 0.3536).
    func testRotateByRollMovesPoint() {
        let out = PoseTransformer.rotate(points: [CGPoint(x: 0.0, y: 0.5)],
                                         yaw: 0, pitch: 0, roll: .pi / 4)
        XCTAssertEqual(out[0].x, -0.3536, accuracy: 1e-3)
        XCTAssertEqual(out[0].y, 0.3536, accuracy: 1e-3)
    }

    /// Yaw rotation should produce weak-perspective foreshortening: the result
    /// differs from a rigid rotation (proving the 2.5D cue is applied) while
    /// staying in a sane range.
    func testRotateYawAppliesForeshortening() {
        let inPt = CGPoint(x: 0.3, y: 0.0)
        let out = PoseTransformer.rotate(points: [inPt], yaw: .pi / 6, pitch: 0, roll: 0)
        // Rigid R_y(30°) of (0.3,0,0) gives x = 0.3*cos30 = 0.2598. The 2.5D
        // foreshortening changes it (here it grows slightly), so assert it is
        // not equal to the rigid value and remains positive/close.
        XCTAssertNotEqual(out[0].x, 0.2598, accuracy: 1e-4)
        XCTAssertGreaterThan(out[0].x, 0.2)
        XCTAssertLessThan(out[0].x, 0.35)
    }
}
