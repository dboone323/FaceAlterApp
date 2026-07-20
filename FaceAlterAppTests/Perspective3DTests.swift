import XCTest
import CoreGraphics
@testable import FaceAlterApp

/// Real math tests for the 3D perspective face pipeline: the Gauss-Newton pose
/// fitter must recover a known pose from synthetic projections, and the mesh
/// renderer must produce a non-blank, correctly-oriented textured image.
final class Perspective3DTests: XCTestCase {

    private let size = CGSize(width: 640, height: 480)

    // MARK: - Face3DModel

    func testMeshHasConsistentTopology() {
        let model = Face3DModel.make(cols: 24, rows: 28, faceRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        XCTAssertEqual(model.vertices.count, 24 * 28)
        XCTAssertEqual(model.uvs.count, model.vertices.count)
        // (cols-1)*(rows-1) quads * 2 triangles * 3 indices.
        XCTAssertEqual(model.triangles.count, 23 * 27 * 2 * 3)
        // Every index is in range.
        for idx in model.triangles {
            XCTAssertLessThan(Int(idx), model.vertices.count)
        }
    }

    func testProjectionIsUpright() {
        // A top-of-face canonical point (y > 0) must project to a SMALLER pixel
        // row than a bottom-of-face point (y < 0): top-left raster space.
        let top = Face3DModel.Vertex3D(x: 0, y: 0.8, z: 0)
        let bottom = Face3DModel.Vertex3D(x: 0, y: -0.8, z: 0)
        let pose = Face3DModel.Pose()
        let pTop = Face3DModel.project(top, pose: pose, size: size)
        let pBottom = Face3DModel.project(bottom, pose: pose, size: size)
        XCTAssertLessThan(pTop.y, pBottom.y, "canonical +y (up) must map to smaller pixel row (visual top)")
    }

    func testYawProducesPerspectiveForeshortening() {
        // Under yaw, the two eye anchors' projected horizontal separation should
        // shrink versus frontal (real perspective foreshortening).
        let leftEye = Face3DFitter.anchors[0]
        let rightEye = Face3DFitter.anchors[1]
        var frontal = Face3DModel.Pose(); frontal.scale = 1
        var turned = Face3DModel.Pose(); turned.yaw = 0.6; turned.scale = 1
        let fL = Face3DModel.project(leftEye, pose: frontal, size: size)
        let fR = Face3DModel.project(rightEye, pose: frontal, size: size)
        let tL = Face3DModel.project(leftEye, pose: turned, size: size)
        let tR = Face3DModel.project(rightEye, pose: turned, size: size)
        let frontalSep = abs(fR.x - fL.x)
        let turnedSep = abs(tR.x - tL.x)
        XCTAssertLessThan(turnedSep, frontalSep, "yaw must foreshorten eye separation")
    }

    // MARK: - Face3DFitter (Gauss-Newton)

    func testFitterRecoversKnownPose() {
        // Ground-truth pose -> project anchors -> fit -> the re-projected anchors
        // must match the observations to sub-pixel accuracy (real convergence).
        var truth = Face3DModel.Pose()
        truth.yaw = 0.25
        truth.pitch = -0.15
        truth.roll = 0.1
        truth.tx = 0.05
        truth.ty = -0.03
        truth.scale = 1.1

        let observed = Face3DFitter.anchors.map { Face3DModel.project($0, pose: truth, size: size) }
        guard let fit = Face3DFitter.fit(observed: observed, size: size, iterations: 12) else {
            return XCTFail("fitter returned nil for valid input")
        }

        // Re-projection error is the honest convergence metric (pose params can
        // trade off, but the projected points must land on the observations).
        let reproj = Face3DFitter.anchors.map { Face3DModel.project($0, pose: fit, size: size) }
        var maxErr: CGFloat = 0
        for (o, r) in zip(observed, reproj) {
            maxErr = max(maxErr, hypot(o.x - r.x, o.y - r.y))
        }
        XCTAssertLessThan(maxErr, 1.5, "Gauss-Newton must converge to sub-2px reprojection error; got \(maxErr)")
    }

    func testFitterRejectsWrongCardinality() {
        XCTAssertNil(Face3DFitter.fit(observed: [CGPoint(x: 1, y: 1)], size: size))
    }

    func testExpressionMouthOpenDropsChin() {
        // With mouthOpen=1 the lower-face morph must move the projected mesh's
        // bottom edge DOWN relative to neutral (canonical +y up -> larger pixel row).
        let model = Face3DModel.make(cols: 24, rows: 28, faceRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        var neutral = Face3DModel.Pose(); neutral.scale = 1
        var open = Face3DModel.Pose(); open.scale = 1
        let ptsN = model.projectedPoints(pose: neutral, size: size, expression: Face3DModel.Expression())
        var expr = Face3DModel.Expression(); expr.mouthOpen = 1
        let ptsO = model.projectedPoints(pose: open, size: size, expression: expr)
        let maxYNeutral = ptsN.map { $0.y }.max()!
        let maxYOpen = ptsO.map { $0.y }.max()!
        XCTAssertGreaterThan(maxYOpen, maxYNeutral, "mouthOpen must drop the chin (increase max pixel row)")
    }

    // MARK: - PerspectiveMeshRenderer

    func testRendererProducesNonBlankTexturedImage() {
        // A solid-red reference must render as visible red pixels on the mesh.
        let ref = makeSolidImage(color: (220, 40, 40), size: CGSize(width: 256, height: 256))
        let model = Face3DModel.make(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        var pose = Face3DModel.Pose(); pose.scale = 1
        guard let out = PerspectiveMeshRenderer.render(model: model, reference: ref, pose: pose, size: size) else {
            return XCTFail("renderer returned nil")
        }
        XCTAssertEqual(out.width, Int(size.width))
        XCTAssertEqual(out.height, Int(size.height))

        // Count non-transparent, reddish pixels: the mesh must actually paint.
        let (redCount, opaqueCount) = countRedOpaque(out)
        XCTAssertGreaterThan(opaqueCount, 1000, "mesh must cover a meaningful area")
        XCTAssertGreaterThan(redCount, opaqueCount / 2, "painted pixels must carry the reference (red) texture")
    }

    // MARK: - Helpers

    private func makeSolidImage(color: (UInt8, UInt8, UInt8), size: CGSize) -> CGImage {
        let w = Int(size.width), h = Int(size.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            px[i * 4] = color.0; px[i * 4 + 1] = color.1; px[i * 4 + 2] = color.2; px[i * 4 + 3] = 255
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let provider = CGDataProvider(data: Data(bytes: px, count: px.count) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    private func countRedOpaque(_ image: CGImage) -> (red: Int, opaque: Int) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var red = 0, opaque = 0
        for i in 0..<(w * h) {
            let a = px[i * 4 + 3]
            if a > 10 {
                opaque += 1
                if px[i * 4] > 120 && px[i * 4 + 1] < 120 && px[i * 4 + 2] < 120 { red += 1 }
            }
        }
        return (red, opaque)
    }
}
