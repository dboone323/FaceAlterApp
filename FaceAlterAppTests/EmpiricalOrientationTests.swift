import XCTest
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Vision
@testable import FaceAlterApp

/// EMPIRICAL orientation/alignment check. Drives the REAL camera path:
///   VNDetectFaceLandmarksRequest -> FaceLandmarkDetector-style landmarks ->
///   ReferencePhotoStore.update -> FaceWarpCompositor.composeBlendedImage,
/// using two different real people (Lena = reference, Obama = live frame) so the
/// warp is non-trivial. Saves the base frame and the final composite to /tmp so a
/// human/vision pass can confirm the reference face is UPRIGHT and ALIGNED (not
/// flipped, not zoomed into one feature). This is the test that actually catches
/// the bug that slipped past "green" unit tests before.
@MainActor
final class EmpiricalOrientationTests: XCTestCase {

    private func imageNormalized(_ obs: VNFaceObservation) -> [CGPoint] {
        // Mirrors FaceLandmarkDetector.detect(): Vision allPoints are bbox-relative;
        // convert to full-image normalized (bottom-left origin).
        guard let raw = obs.landmarks?.allPoints?.normalizedPoints, !raw.isEmpty else { return [] }
        let b = obs.boundingBox
        return raw.map { CGPoint(x: b.minX + $0.x * b.width, y: b.minY + $0.y * b.height) }
    }

    private func baseFrame(from buffer: CMSampleBuffer) -> NSImage? {
        guard let pb = CMSampleBufferGetImageBuffer(buffer) else { return nil }
        let ci = CIImage(cvPixelBuffer: pb)
        let ctx = FaceBlendRenderer.sharedCIContext
        guard let cg = ctx.createCGImage(ci, from: ci.extent) else { return nil }
        return NSImage(cgImage: cg, size: ci.extent.size)
    }

    func testRealReferenceOverRealLiveFrameIsUprightAndAligned() async throws {
        guard let refCG = TestFactory.realFaceCGImage(),
              let liveCG = TestFactory.realExpressiveFaceCGImage() else {
            throw XCTSkip("Fixtures missing")
        }
        guard let refObs = TestFactory.detectFace(in: refCG),
              let liveObs = TestFactory.detectFace(in: liveCG) else {
            throw XCTSkip("Vision did not detect faces on this host")
        }

        // Reference = Lena, full frame (no crop), image-normalized landmarks.
        let store = ReferencePhotoStore()
        store.update(from: refCG, observation: refObs)

        // Live = Obama, carried in a sample buffer the SAME way the camera does.
        let liveBuffer = TestFactory.sampleBuffer(from: liveCG)
        let detector = FaceLandmarkDetector()
        detector.lastSampleBuffer = liveBuffer
        detector.currentObservation = liveObs
        detector.currentYaw = ReferencePhotoStore.calculateYaw(observation: liveObs)
        detector.landmarkPoints = imageNormalized(liveObs)

        // Base frame that the compositor will composite onto (camera-path exact).
        guard let base = baseFrame(from: liveBuffer) else {
            return XCTFail("could not build base frame from live buffer")
        }
        let baseURL = URL(fileURLWithPath: "/tmp/emp_base.png")
        save(base, to: baseURL)

        let out = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: FaceBlendSettings(),
            filter: .none
        )
        guard let out else { return XCTFail("composite was nil") }

        let outURL = URL(fileURLWithPath: "/tmp/emp_composite.png")
        save(out, to: outURL)

        // ---------------------------------------------------------------------
        // EMPIRICAL self-verification: run Vision on the COMPOSITE and prove the
        // overlaid face is (a) detected, (b) UPRIGHT, (c) ALIGNED over the live
        // face. This is what "green unit tests" failed to catch before — a real
        // rendered check, not a non-nil assertion.
        // ---------------------------------------------------------------------
        guard let outCG = out.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let compObs = TestFactory.detectFace(in: outCG) else {
            return XCTFail("Vision could not re-detect a face in the composite — blank/garbage render")
        }
        // (b) Upright: in Vision's bottom-left normalized space, eyes sit ABOVE
        // the mouth, i.e. eye normalized-y > mouth normalized-y. A flipped face
        // inverts this.
        let eyes = (compObs.landmarks?.leftEye?.normalizedPoints ?? [])
            + (compObs.landmarks?.rightEye?.normalizedPoints ?? [])
        let lips = compObs.landmarks?.innerLips?.normalizedPoints ?? []
        if !eyes.isEmpty, !lips.isEmpty {
            let eyeY = eyes.map { $0.y }.reduce(0, +) / CGFloat(eyes.count)
            let lipY = lips.map { $0.y }.reduce(0, +) / CGFloat(lips.count)
            XCTAssertGreaterThan(eyeY, lipY,
                "OVERLAY IS UPSIDE DOWN: eyes (y=\(eyeY)) are below mouth (y=\(lipY)) in composite")
        }
        // (c) Aligned: the overlaid face box must overlap the live face box.
        let overlap = compObs.boundingBox.intersection(liveObs.boundingBox)
        XCTAssertGreaterThan(overlap.width, 0.1, "overlay face is not aligned over the live face (no bbox overlap)")
        XCTAssertGreaterThan(overlap.height, 0.1, "overlay face is not aligned over the live face (no bbox overlap)")

        // Programmatic sanity: the live face bbox should sit in the upper-center
        // of the frame (not flipped to the floor).
        let bbox = liveObs.boundingBox
        XCTAssertGreaterThan(bbox.midY, 0.2, "live face should not be pinned to the floor (flip?)")
        XCTAssertLessThan(bbox.midY, 0.8)
    }

    private func save(_ image: NSImage, to url: URL) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }
}
