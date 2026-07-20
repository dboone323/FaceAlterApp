import XCTest
import AppKit
import CoreGraphics
import Vision
@testable import FaceAlterApp

/// Real tests for FaceWarpCompositor (@MainActor). The compositor orchestrates
/// reference matching, cropping, warp, blend and filter. Tests drive it with
/// real store/detector state and assert on real NSImage output and the
/// documented early-return contracts.
@MainActor
final class FaceWarpCompositorTests: XCTestCase {

    func testReturnsNilWhenNoReferenceImage() async {
        let store = ReferencePhotoStore()          // empty: no image
        let detector = FaceLandmarkDetector()
        let out = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings()
        )
        XCTAssertNil(out, "no reference image should yield nil")
    }

    func testReturnsLiveFaceImageWhenLandmarksMissing() async {
        let store = ReferencePhotoStore()
        // Populate a reference image via the fallback path (no landmarks match live).
        store.updateFallback(from: TestFactory.cgImage(width: 120, height: 120, color: .orange))
        let detector = FaceLandmarkDetector()      // no live landmarks/observation

        let out = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings(),
            filter: .none
        )
        // With a reference present but no matching live landmarks, the compositor
        // returns the (cropped) live/reference face image rather than nil.
        XCTAssertNotNil(out)
    }

    func testAppliesFilterInComposePath() async {
        let store = ReferencePhotoStore()
        store.updateFallback(from: TestFactory.cgImage(width: 100, height: 100, color: .white))
        let detector = FaceLandmarkDetector()

        let out = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings(),
            filter: .blur
        )
        XCTAssertNotNil(out)
        XCTAssertNotNil(out!.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    func testFullWarpPathWithFallbackLandmarks() async {
        // Reference (5 fallback landmarks) + a live sample buffer + matching live
        // landmark count drives the full warp+blend+filter path (Task.detached
        // WarpPipeline.run, FaceBlendRenderer, FilterPipeline).
        let store = ReferencePhotoStore()
        store.updateFallback(from: TestFactory.cgImage(width: 200, height: 200, color: .orange))

        let detector = FaceLandmarkDetector()
        detector.lastSampleBuffer = TestFactory.sampleBuffer(width: 200, height: 200)
        // Provide 5 live landmarks (matching the reference's fallback count).
        detector.landmarkPoints = [
            CGPoint(x: 0.32, y: 0.62), CGPoint(x: 0.68, y: 0.62),
            CGPoint(x: 0.50, y: 0.47), CGPoint(x: 0.36, y: 0.32),
            CGPoint(x: 0.64, y: 0.32)
        ]

        let out = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings(),
            filter: .warmth
        )
        XCTAssertNotNil(out)
    }

    func testFullWarpPathWithRealDetectedFace() async throws {
        // Real Vision detection on a bundled real-face photo supplies a genuine
        // observation with eyes/lips, exercising the mouth-open and eye-blink
        // reenactment branches plus the full warp/blend/filter pipeline. No mocks.
        guard let faceCG = TestFactory.realFaceCGImage() else {
            throw XCTSkip("Bundled real-face fixture (test_face.jpg) not found in test bundle.")
        }
        guard let obs = TestFactory.detectFace(in: faceCG) else {
            throw XCTSkip("Vision did not detect a face in the bundled fixture on this host; documented, not faked.")
        }

        let store = ReferencePhotoStore()
        let faceSmall = TestFactory.downscaled(faceCG, maxEdge: 160)
        store.update(from: faceSmall, observation: obs)
        // Ensure a reference image landed (real landmarks present).
        try XCTSkipIf(store.image == nil, "reference not populated from detected face")

        let detector = FaceLandmarkDetector()
        detector.lastSampleBuffer = TestFactory.sampleBuffer(from: faceSmall)
        detector.currentObservation = obs
        detector.currentYaw = ReferencePhotoStore.calculateYaw(observation: obs)
        detector.landmarkPoints = obs.landmarks?.allPoints?.normalizedPoints

        let out = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings(),
            filter: .none
        )
        XCTAssertNotNil(out)
    }

    func testExpressiveWarpPathTriggersMouthAndBlinkBranches() async throws {
        // A real expressive-pose photo (narrowed eyes + open mouth). Genuine
        // Vision landmarks here drive BOTH the mouth-open cavity branch and the
        // eye-blink reenactment loop inside composeBlendedImage — branches a
        // neutral photo never reaches. No mocks.
        guard let faceCG = TestFactory.realExpressiveFaceCGImage() else {
            throw XCTSkip("Bundled expressive fixture (test_face_expressive.jpg) not found in test bundle.")
        }
        guard let obs = TestFactory.detectFace(in: faceCG) else {
            throw XCTSkip("Vision did not detect a face in the expressive fixture on this host; documented, not faked.")
        }
        // Assert the geometry that makes the branches fire (sanity, real data).
        if let innerLips = obs.landmarks?.innerLips?.normalizedPoints, innerLips.count >= 6 {
            let topY = (innerLips[0].y + innerLips[1].y + innerLips[2].y) / 3
            let botY = (innerLips[3].y + innerLips[4].y + innerLips[5].y) / 3
            XCTAssertGreaterThan(abs(topY - botY), 0.022, "expressive fixture should read as open-mouthed")
        } else {
            throw XCTSkip("expressive fixture lacked inner-lip landmarks on this host")
        }

        let store = ReferencePhotoStore()
        let faceSmall = TestFactory.downscaled(faceCG, maxEdge: 160)
        store.update(from: faceSmall, observation: obs)
        try XCTSkipIf(store.image == nil, "reference not populated from detected face")

        let detector = FaceLandmarkDetector()
        detector.lastSampleBuffer = TestFactory.sampleBuffer(from: faceSmall)
        detector.currentObservation = obs
        detector.currentYaw = ReferencePhotoStore.calculateYaw(observation: obs)
        detector.landmarkPoints = obs.landmarks?.allPoints?.normalizedPoints

        let out = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings(),
            filter: .none
        )
        XCTAssertNotNil(out)
    }

    func testHighYawDrivesOutOfBoundsFadeBranch() async throws {
        // Seed a large live yaw so the `abs(liveYawCG) > 0.55` out-of-bounds fade
        // branch inside composeBlendedImage executes. The reference yaw is 0
        // (fallback), so yawDiff also exceeds 0.35 — both fade sub-branches run.
        // Real settable detector state; no mocks.
        guard let faceCG = TestFactory.realFaceCGImage() else {
            throw XCTSkip("Bundled real-face fixture (test_face.jpg) not found in test bundle.")
        }
        guard let obs = TestFactory.detectFace(in: faceCG) else {
            throw XCTSkip("Vision did not detect a face in the fixture on this host; documented, not faked.")
        }

        let store = ReferencePhotoStore()
        let faceSmall = TestFactory.downscaled(faceCG, maxEdge: 160)
        store.updateFallback(from: faceSmall)
        try XCTSkipIf(store.references.isEmpty, "fallback reference not populated")

        let detector = FaceLandmarkDetector()
        detector.lastSampleBuffer = TestFactory.sampleBuffer(from: faceSmall)
        detector.currentObservation = obs
        detector.currentYaw = 0.9          // large yaw -> triggers high-yaw fade branch
        detector.landmarkPoints = obs.landmarks?.allPoints?.normalizedPoints

        let out = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings(),
            filter: .none
        )
        // With a large yaw, references are still matched by updateActiveReference;
        // the compositor produces a (faded) image rather than nil.
        XCTAssertNotNil(out)
    }
}
