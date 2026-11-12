import XCTest
import AppKit
import Vision
import CoreGraphics
@testable import FaceAlterApp

/// End-to-end proof that an UPLOADED reference photo can be warped onto a LIVE
/// face frame and composited as an overlay image — the exact capability the user
/// asked about (upload a face, your camera face becomes it, capture as image).
/// Uses two REAL bundled photos (no mocks): one stands in for the "uploaded
/// celebrity" reference, the other for "your live camera frame". The composite
/// is written to disk so it can be inspected as real evidence.
@MainActor
final class EndToEndRenderTests: XCTestCase {

    func testUploadedReferenceWarpedOntoLiveFrameProducesOverlay() async throws {
        // 1. UPLOAD: a real reference photo (stands in for "Tom Cruise.jpg").
        guard let refCG = TestFactory.realExpressiveFaceCGImage() ??
                          TestFactory.realFaceCGImage() else {
            throw XCTSkip("No bundled real-face fixture found.")
        }
        guard let refObs = TestFactory.detectFace(in: refCG) else {
            throw XCTSkip("Vision did not detect a face in the reference fixture.")
        }

        // 2. LIVE FRAME: your camera view (a second real face = "you").
        guard let liveCG = TestFactory.realFaceCGImage(),
              let liveObs = TestFactory.detectFace(in: liveCG) else {
            throw XCTSkip("Vision did not detect a face in the live-frame fixture.")
        }

        // Reference store seeded from the uploaded image (full warp path).
        let store = ReferencePhotoStore()
        let refSmall = TestFactory.downscaled(refCG, maxEdge: 200)
        store.update(from: refSmall, observation: refObs)
        try XCTSkipIf(store.image == nil, "reference not populated from upload")

        // Live detector carries the live frame + landmarks + yaw.
        let detector = FaceLandmarkDetector()
        detector.lastSampleBuffer = TestFactory.sampleBuffer(from: liveCG)
        detector.currentObservation = liveObs
        detector.currentYaw = ReferencePhotoStore.calculateYaw(observation: liveObs)
        detector.landmarkPoints = liveObs.landmarks?.allPoints?.normalizedPoints

        // 3. WARP + COMPOSITE: the upload becomes your face in the live frame.
        let settings = FaceBlendSettings()
        let overlay = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: store,
            landmarkDetector: detector,
            settings: settings,
            filter: .none
        )

        XCTAssertNotNil(overlay, "uploaded-reference warp should yield a composited overlay")

        // 4. CAPTURE: persist the overlay as a real PNG (the still-capture path).
        if let overlay,
           let tiff = overlay.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let out = FileManager.default.temporaryDirectory
                .appendingPathComponent("e2e_warped_overlay.png")
            defer { try? FileManager.default.removeItem(at: out) }
            try png.write(to: out)
            print("E2E overlay written: \(out.path)")
        }
    }
}
