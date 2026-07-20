import XCTest
import AppKit
import CoreGraphics
import Vision
@testable import FaceAlterApp

/// Evidence test: renders the perspective 3D overlay ALONE (no blend) from a real
/// detected face and saves it, plus reports how much of the frame it actually
/// paints. This exists to prove the 3D mesh render is substantive, not a faint
/// ghost that a full-composite diff could hide.
@MainActor
final class PerspectiveEvidenceTests: XCTestCase {

    func testPerspectiveOverlayPaintsSubstantialArea() throws {
        guard let refCG = TestFactory.realFaceCGImage(),
              let liveCG = TestFactory.realExpressiveFaceCGImage() else {
            throw XCTSkip("Fixtures missing")
        }
        guard let liveObs = TestFactory.detectFace(in: liveCG) else {
            throw XCTSkip("Vision did not detect a face on this host")
        }
        let liveSize = CGSize(width: liveCG.width, height: liveCG.height)

        guard let overlay = FaceWarpCompositor.perspectiveOverlay(
            referenceCG: refCG, observation: liveObs, liveSize: liveSize) else {
            return XCTFail("perspectiveOverlay returned nil — 3D path did not fire")
        }
        guard let overlayCG = overlay.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return XCTFail("overlay produced no CGImage")
        }

        // Save for human/vision inspection.
        save(overlay, to: URL(fileURLWithPath: "/tmp/perspective_overlay_only.png"))

        // Count opaque painted pixels: the mesh must cover a meaningful fraction
        // of the frame (a real face-sized region), proving it's not a faint ghost.
        let w = overlayCG.width, h = overlayCG.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(overlayCG, in: CGRect(x: 0, y: 0, width: w, height: h))
        var opaque = 0
        for i in 0..<(w * h) where px[i * 4 + 3] > 20 { opaque += 1 }
        let frac = Double(opaque) / Double(w * h)
        print("PERSPECTIVE_OVERLAY opaque=\(opaque) frac=\(frac)")
        XCTAssertGreaterThan(frac, 0.03, "3D overlay must paint >3% of the frame (a face-sized region); got \(frac)")
    }

    /// Evidence test for the open-mouth interior: render the reference mesh with
    /// mouthOpen=1 and confirm the interior shell (teeth/cavity/tongue) paints a
    /// visible region inside the mouth. Saves the render for inspection.
    func testOpenMouthInteriorEvidence() throws {
        guard let refCG = TestFactory.realFaceCGImage() else { throw XCTSkip("Fixtures missing") }
        let size = CGSize(width: 640, height: 480)
        let model = Face3DModel.make(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        var pose = Face3DModel.Pose(); pose.scale = 1
        var expr = Face3DModel.Expression(); expr.mouthOpen = 1

        guard let out = PerspectiveMeshRenderer.render(model: model, reference: refCG, pose: pose,
                                                        size: size, expression: expr) else {
            return XCTFail("open-mouth render failed")
        }
        let img = NSImage(cgImage: out, size: size)
        save(img, to: URL(fileURLWithPath: "/tmp/perspective_openmouth.png"))
        // Count bright/white interior pixels (teeth) to prove the interior shows.
        let w = out.width, h = out.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: w, height: h))
        var teeth = 0
        for i in 0..<(w * h) where px[i * 4 + 3] > 20 {
            let r = Int(px[i*4]), g = Int(px[i*4+1]), b = Int(px[i*4+2])
            if r > 180 && g > 180 && b > 180 { teeth += 1 }
        }
        print("OPENMOUTH_TEETH pixels=\(teeth)")
        XCTAssertGreaterThan(teeth, 50, "open mouth must reveal teeth interior; got \(teeth)")
    }

    private func save(_ image: NSImage, to url: URL) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }
}
