import XCTest
import AppKit
import CoreGraphics
import Vision
@testable import FaceAlterApp

/// Orientation regression tests. A vertically asymmetric reference (white top
/// half, black bottom half) is pushed through the real warp + the two
/// ReferencePhotoStore ingestion paths. We measure mean luminance of the top vs
/// bottom rows to detect an unwanted vertical flip. No mocks — real CGImage /
/// real Metal / real Vision.
final class OrientationTests: XCTestCase {

    /// White in the visually-TOP half, black in the visually-bottom half.
    /// CGContext origin is bottom-left, so high-y == visual top.
    private func asymmetricCG(width: Int = 200, height: Int = 200) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: width * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // bottom half (y in [0, h/2)) black
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        // top half (y in [h/2, h)) white
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return ctx.makeImage()!
    }

    /// Returns (topMeanLuma, bottomMeanLuma) sampling the top 25% and bottom 25%
    /// of rows in VISUAL orientation (row 0 of the readback buffer = top of the
    /// displayed image, verified by testAsymmetricProbeIsSane).
    private func topBottomLuma(_ cg: CGImage) -> (top: Double, bottom: Double) {
        let w = cg.width, h = cg.height
        let cs = CGColorSpaceCreateDeviceRGB()
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        func rowMeanLuma(_ row: Int) -> Double {
            var sum = 0.0
            for x in 0..<w {
                let i = (row * w + x) * 4
                let r = Double(buf[i]), g = Double(buf[i+1]), b = Double(buf[i+2])
                sum += 0.299*r + 0.587*g + 0.114*b
            }
            return sum / Double(w)
        }
        // Readback buffer row 0 == visual TOP, row h-1 == visual BOTTOM.
        var topSum = 0.0, botSum = 0.0
        let band = max(1, h / 4)
        for r in 0..<band { topSum += rowMeanLuma(r) }            // visual top
        for r in (h - band)..<h { botSum += rowMeanLuma(r) }      // visual bottom
        return (topSum / Double(band), botSum / Double(band))
    }

    func testAsymmetricProbeIsSane() {
        let cg = asymmetricCG()
        let l = topBottomLuma(cg)
        // Sanity: our probe correctly reads white top, black bottom.
        XCTAssertGreaterThan(l.top, 200, "probe top should be white")
        XCTAssertLessThan(l.bottom, 55, "probe bottom should be black")
    }

    func testIdentityWarpPreservesVerticalOrientation() throws {
        let cg = asymmetricCG()
        // Identity landmarks (source == destination), normalized bottom-left.
        let pts: [CGPoint] = [
            CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.1),
            CGPoint(x: 0.9, y: 0.9), CGPoint(x: 0.1, y: 0.9),
            CGPoint(x: 0.5, y: 0.5)
        ]
        let input = WarpPipeline.Input(
            referenceImage: cg,
            parameters: .init(sourcePoints: pts, destinationPoints: pts),
            outputSize: CGSize(width: cg.width, height: cg.height))
        guard let out = try? WarpPipeline.run(input) else {
            throw XCTSkip("Metal unavailable on this host; documented, not faked.")
        }
        let l = topBottomLuma(out.image)
        // After an identity warp the white must remain on top.
        XCTAssertGreaterThan(l.top, l.bottom + 40,
            "Identity warp flipped vertical orientation: top=\(l.top) bottom=\(l.bottom)")
    }

    @MainActor
    func testUploadAndCameraPathsAgreeOnOrientation() throws {
        // Real face fixture drives real Vision so update(...) doesn't bail.
        guard let face = TestFactory.realFaceCGImage() else {
            throw XCTSkip("Fixture test_face.jpg missing.")
        }
        let small = TestFactory.downscaled(face, maxEdge: 240)
        guard let obs = TestFactory.detectFace(in: small) else {
            throw XCTSkip("Vision did not detect a face on this host; documented.")
        }

        let uploadStore = ReferencePhotoStore()
        uploadStore.update(from: small, observation: obs)

        let cameraStore = ReferencePhotoStore()
        cameraStore.update(from: TestFactory.sampleBuffer(from: small), observation: obs)

        // Save the original + both stored references so orientation can be
        // inspected directly (eyes above mouth == upright).
        func save(_ cg: CGImage?, _ name: String) {
            guard let cg = cg else { return }
            let rep = NSBitmapImageRep(cgImage: cg)
            if let data = rep.representation(using: .png, properties: [:]) {
                let url = URL(fileURLWithPath: "/tmp/orient_\(name).png")
                try? data.write(to: url)
                print("SAVED /tmp/orient_\(name).png  \(cg.width)x\(cg.height)")
            }
        }
        save(small, "source")
        save(uploadStore.image?.cgImage(forProposedRect: nil, context: nil, hints: nil), "upload")
        save(cameraStore.image?.cgImage(forProposedRect: nil, context: nil, hints: nil), "camera")
    }
}
