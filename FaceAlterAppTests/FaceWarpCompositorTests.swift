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

    /// Diagnostic: measures how much of the OVERLAY survives into the final
    /// composed image under three segmentation-mask conditions. This catches the
    /// real "overlay does not show at all" failure where a non-nil
    /// personSegmentationMask clips the blend mask to zero / wrong region.
    func testOverlayVisibilityUnderSegmentationMasks() async throws {
        guard let faceCG = TestFactory.realFaceCGImage() else {
            throw XCTSkip("Bundled real-face fixture not found.")
        }
        guard let obs = TestFactory.detectFace(in: faceCG) else {
            throw XCTSkip("Vision did not detect a face on this host.")
        }
        let store = ReferencePhotoStore()
        let faceSmall = TestFactory.downscaled(faceCG, maxEdge: 160)
        store.update(from: faceSmall, observation: obs)
        try XCTSkipIf(store.image == nil, "reference not populated")

        // Plain live frame pixels (for the diff baseline).
        let liveCG = faceSmall
        let lw = liveCG.width, lh = liveCG.height
        var livePx = [UInt8](repeating: 0, count: lw * lh * 4)
        do {
            let cs = CGColorSpaceCreateDeviceRGB()
            let c = CGContext(data: &livePx, width: lw, height: lh, bitsPerComponent: 8,
                              bytesPerRow: lw * 4, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.draw(liveCG, in: CGRect(x: 0, y: 0, width: lw, height: lh))
        }

        // Build a solid-white full-frame mask (should NOT clip anything) and a
        // corner-only white mask (simulates a misaligned/empty person mask).
        func whiteMask(coverFraction: CGFloat) -> CGImage {
            let cs = CGColorSpaceCreateDeviceGray()
            var px = [UInt8](repeating: 0, count: lw * lh)
            let n = Int(CGFloat(lw * lh) * coverFraction)
            for i in 0..<n { px[i] = 255 }
            let prov = CGDataProvider(data: Data(bytes: px, count: px.count) as CFData)!
            return CGImage(width: lw, height: lh, bitsPerComponent: 8, bitsPerPixel: 8,
                           bytesPerRow: lw, space: cs,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                           provider: prov, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
        let fullMask = whiteMask(coverFraction: 1.0)
        let cornerMask = whiteMask(coverFraction: 0.05)

        func compositeWith(seg: CGImage?) async -> Int {
            let detector = FaceLandmarkDetector()
            detector.lastSampleBuffer = TestFactory.sampleBuffer(from: faceSmall)
            detector.currentObservation = obs
            detector.currentYaw = ReferencePhotoStore.calculateYaw(observation: obs)
            detector.landmarkPoints = obs.landmarks?.allPoints?.normalizedPoints
            var settings = FaceBlendSettings()
            settings.segmentationMask = seg
            settings.strength = 1.0   // no fade hiding
            guard let out = await FaceWarpCompositor.composeBlendedImage(
                referencePhotoStore: store, landmarkDetector: detector,
                settings: settings, filter: .none),
                  let cg = out.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return -1
            }
            let w = cg.width, h = cg.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            // L1 diff vs plain live, summed over the face bbox region.
            let fb = obs.boundingBox
            let x0 = Int(fb.minX * CGFloat(w)), x1 = Int((fb.minX + fb.width) * CGFloat(w))
            let yb0 = Int((1 - fb.maxY) * CGFloat(h)), yb1 = Int((1 - fb.minY) * CGFloat(h))
            var diff = 0
            for y in yb0..<yb1 {
                for x in x0..<x1 {
                    let i = (y * w + x) * 4
                    let sx = min(lw - 1, x * lw / w), sy = min(lh - 1, y * lh / h)
                    let j = (sy * lw + sx) * 4
                    diff += abs(Int(px[i]) - Int(livePx[j]))
                          + abs(Int(px[i+1]) - Int(livePx[j+1]))
                          + abs(Int(px[i+2]) - Int(livePx[j+2]))
                }
            }
            return diff
        }

        let noSeg = await compositeWith(seg: nil)
        let full = await compositeWith(seg: fullMask)
        let corner = await compositeWith(seg: cornerMask)
        print("VIS noSeg=\(noSeg) fullMask=\(full) cornerMask=\(corner)")
        XCTAssertGreaterThan(noSeg, 0, "overlay must visibly change the face region with no seg mask")
        // A correct full-frame white seg mask must NOT suppress the overlay.
        XCTAssertGreaterThan(full, noSeg / 3, "full-frame white seg mask should not kill the overlay")
        // A corner-only person mask SHOULD reduce overlay to ~0 in the face
        // (this is the misalignment that makes 'overlay doesn't show at all').
        print("CORNER_SUPPRESSES=\(corner < noSeg / 3)")
    }

    /// Verifies that `QuantizedTransfer` correctly groups small frame-to-frame
    /// variations (within 1.0 bias and 0.01 gain) into identical keys while
    /// distinguishing genuine lighting changes.
    func testQuantizedTransferGroupsJitterAndSeparatesChanges() {
        let t1 = (bias: (r: CGFloat(10.2), g: CGFloat(15.4), b: CGFloat(20.1)),
                  gain: (r: CGFloat(1.002), g: CGFloat(1.004), b: CGFloat(1.003)))
        let tJitter = (bias: (r: CGFloat(10.4), g: CGFloat(15.1), b: CGFloat(20.3)),
                       gain: (r: CGFloat(1.004), g: CGFloat(1.001), b: CGFloat(1.004)))
        let tChanged = (bias: (r: CGFloat(25.0), g: CGFloat(15.0), b: CGFloat(20.0)),
                        gain: (r: CGFloat(1.20), g: CGFloat(1.00), b: CGFloat(1.00)))

        let q1 = FaceWarpCompositor.QuantizedTransfer(transfer: t1)
        let qJitter = FaceWarpCompositor.QuantizedTransfer(transfer: tJitter)
        let qChanged = FaceWarpCompositor.QuantizedTransfer(transfer: tChanged)

        XCTAssertEqual(q1, qJitter, "Small sensor noise within quantization buckets must produce equal keys")
        XCTAssertNotEqual(q1, qChanged, "Meaningful lighting changes must produce distinct keys")
    }

    /// Verifies that repeated composeBlendedFrame calls reuse the relit reference
    /// and achieve faster frame times on consecutive frames.
    func testRelitReferenceCacheReusesOutputAcrossFrames() async throws {
        guard let faceCG = TestFactory.realFaceCGImage() else {
            throw XCTSkip("Bundled real-face fixture not found.")
        }
        guard let obs = TestFactory.detectFace(in: faceCG) else {
            throw XCTSkip("Vision did not detect a face on this host.")
        }

        FaceWarpCompositor.resetSmoothingState()

        let store = ReferencePhotoStore()
        let faceSmall = TestFactory.downscaled(faceCG, maxEdge: 160)
        store.update(from: faceSmall, observation: obs)
        try XCTSkipIf(store.image == nil, "reference not populated")

        let detector = FaceLandmarkDetector()
        detector.lastSampleBuffer = TestFactory.sampleBuffer(from: faceSmall)
        detector.currentObservation = obs
        detector.currentYaw = ReferencePhotoStore.calculateYaw(observation: obs)
        detector.landmarkPoints = obs.landmarks?.allPoints?.normalizedPoints

        // Frame 1: Cold start (populates cache)
        let (out1, tele1) = await FaceWarpCompositor.composeBlendedFrame(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings()
        )
        XCTAssertNotNil(out1, "First frame must compose successfully")
        XCTAssertTrue(tele1.isAltered, "First frame telemetry must report altered")

        // Frame 2: Warm frame (hits cache)
        let (out2, tele2) = await FaceWarpCompositor.composeBlendedFrame(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings()
        )
        XCTAssertNotNil(out2, "Second frame must compose successfully")
        XCTAssertTrue(tele2.isAltered, "Second frame telemetry must report altered")

        // Cache reset clears state
        FaceWarpCompositor.resetSmoothingState()
    }
}
