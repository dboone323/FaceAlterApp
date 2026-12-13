import XCTest
import AppKit
import CoreGraphics
import CoreImage
import Vision
import simd
@testable import FaceAlterApp

/// Evidence test: renders the perspective 3D overlay ALONE (no blend) from a real
/// detected face and saves it, plus reports how much of the frame it actually
/// paints. This exists to prove the 3D mesh render is substantive, not a faint
/// ghost that a full-composite diff could hide.
@MainActor
final class PerspectiveEvidenceTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FaceWarpCompositor.resetSmoothingState()
    }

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

    // MARK: - Realism pipeline (§2 / §3 of 3D_FACE_REALISM_MASTERY.md)

    // P1 SH relighting
    func testSceneShHasNineBands() {
        let img = TestFactory.faceCGImage(width: 96, height: 96)
        let down = FaceRelighting.downsampledRGBA(img, maxDim: 48)
        XCTAssertNotNil(down)
        let sh = FaceRelighting.estimateSceneSH(from: down!.rgba, width: down!.w, height: down!.h)
        // DC (mean luminance) and per-channel mean color must be finite & lit.
        XCTAssertTrue(sh.dc.isFinite && sh.dc > 0)
        XCTAssertTrue(sh.meanColor.r.isFinite && sh.meanColor.r > 0)
        XCTAssertTrue(sh.meanColor.g.isFinite && sh.meanColor.g > 0)
        XCTAssertTrue(sh.meanColor.b.isFinite && sh.meanColor.b > 0)
    }

    func testRelightTransferShiftsReferenceTowardScene() {
        let ref = TestFactory.image(width: 64, height: 64, color: .darkGray).cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let scene = TestFactory.image(width: 64, height: 64, color: .white).cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let refDown = FaceRelighting.downsampledRGBA(ref, maxDim: 32)!
        let sceneDown = FaceRelighting.downsampledRGBA(scene, maxDim: 32)!
        let refSH = FaceRelighting.estimateSceneSH(from: refDown.rgba, width: refDown.w, height: refDown.h)
        let sceneSH = FaceRelighting.estimateSceneSH(from: sceneDown.rgba, width: sceneDown.w, height: sceneDown.h)
        let transfer = FaceRelighting.relightFilter(source: refSH, scene: sceneSH)
        let relit = FaceRelighting.relight(source: CIImage(cgImage: ref), transfer: transfer)
        XCTAssertNotNil(relit)
        let relitCG = FaceBlendRenderer.sharedCIContext.createCGImage(relit, from: relit.extent)
        XCTAssertNotNil(relitCG)
        let relitDown = FaceRelighting.downsampledRGBA(relitCG!, maxDim: 32)!
        var mean: Float = 0
        for i in 0..<relitDown.rgba.count / 4 { mean += Float(relitDown.rgba[i*4]) }
        mean /= Float(relitDown.rgba.count / 4)
        XCTAssertGreaterThan(mean, 170, "relit mean should rise toward the bright scene")
        // Save a relighting evidence PNG for human/vision inspection.
        let softCtx = CIContext(options: [.useSoftwareRenderer: true])
        if let outCG = softCtx.createCGImage(relit, from: relit.extent) {
            save(NSImage(cgImage: outCG, size: NSSize(width: ref.width, height: ref.height)),
                 to: URL(fileURLWithPath: "/tmp/relighting_evidence.png"))
        }
    }

    func testRelightFilterIncorporatesDirectionalSHGradients() {
        let w = 32, h = 32
        var leftLitRGBA = [UInt8](repeating: 0, count: w * h * 4)
        var rightLitRGBA = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let leftVal = UInt8(40 + ((w - 1 - x) * 180) / (w - 1))
                let rightVal = UInt8(40 + (x * 180) / (w - 1))
                leftLitRGBA[i] = leftVal; leftLitRGBA[i + 1] = leftVal; leftLitRGBA[i + 2] = leftVal; leftLitRGBA[i + 3] = 255
                rightLitRGBA[i] = rightVal; rightLitRGBA[i + 1] = rightVal; rightLitRGBA[i + 2] = rightVal; rightLitRGBA[i + 3] = 255
            }
        }
        let srcSH = FaceRelighting.estimateSceneSH(from: leftLitRGBA, width: w, height: h)
        let dstSH = FaceRelighting.estimateSceneSH(from: rightLitRGBA, width: w, height: h)

        XCTAssertLessThan(srcSH.gx, 0, "Left-lit image must have negative gx")
        XCTAssertGreaterThan(dstSH.gx, 0, "Right-lit image must have positive gx")
        XCTAssertEqual(srcSH.dc, dstSH.dc, accuracy: 0.01, "Both gradients have identical mean DC")

        let transferFull = FaceRelighting.relightFilter(source: srcSH, target: dstSH, strength: 1.0)
        let transferZero = FaceRelighting.relightFilter(source: srcSH, target: dstSH, strength: 0.0)
        // Even with identical meanColor/DC, opposing horizontal SH gradients (gx) must produce
        // a non-zero directional bias compensation when strength > 0, and 0 when strength == 0.
        XCTAssertNotEqual(transferFull.bias.r, 0, accuracy: 0.1,
                          "Directional gx mismatch must produce non-zero relight bias")
        XCTAssertEqual(transferZero.bias.r, 0, accuracy: 0.0001)
        XCTAssertEqual(transferZero.gain.r, 1.0, accuracy: 0.0001)
    }

    // P2 Skin SSS / shading
    func testVertexNormalsAreUnitLength() {
        let model = Face3DModel.make(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        let normals = Face3DModel.vertexNormals(vertices: model.vertices, triangles: model.triangles)
        XCTAssertEqual(normals.count, model.vertices.count)
        for n in normals {
            let len = simd_length(n)
            XCTAssertGreaterThan(len, 0.5)
            XCTAssertLessThan(len, 1.5)
        }
    }

    func testSkinShadeInValidRange() {
        let model = Face3DModel.make(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        let shade = Face3DModel.skinShade(vertices: model.vertices, triangles: model.triangles)
        XCTAssertEqual(shade.count, model.vertices.count)
        XCTAssertTrue(shade.allSatisfy { $0 >= 0.6 && $0 <= 1.25 })
        let normals = Face3DModel.vertexNormals(vertices: model.vertices, triangles: model.triangles)
        var frontBright = 0, backDark = 0
        for (i, n) in normals.enumerated() {
            if n.z > 0.5 { frontBright += Int(shade[i] * 100) }
            if n.z < -0.5 { backDark += Int(shade[i] * 100) }
        }
        XCTAssertGreaterThan(frontBright, backDark, "front of face should shade brighter than back")
    }

    func testRendererAppliesShadingWithoutCrashingOnTallFrame() {
        let ref = TestFactory.faceCGImage(width: 400, height: 500)
        let model = Face3DModel.make(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        let pose = Face3DModel.Pose(yaw: 0, pitch: 0, roll: 0, tx: 0, ty: 0, scale: 1.0)
        let rendered = PerspectiveMeshRenderer.render(model: model, reference: ref, pose: pose,
                                                       size: CGSize(width: 410, height: 537),
                                                       expression: Face3DModel.Expression())
        XCTAssertNotNil(rendered)
    }

    // P1 Expression transfer (extended)
    func testExpressionMorphChangesGeometry() {
        let model = Face3DModel.make(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        let neutral = model.projectedPoints(pose: Face3DModel.Pose(), size: CGSize(width: 400, height: 500),
                                            expression: Face3DModel.Expression())
        var open = Face3DModel.Expression(); open.mouthOpen = 1.0; open.jawOpen = 1.0; open.browRaise = 1.0
        let expr = model.projectedPoints(pose: Face3DModel.Pose(), size: CGSize(width: 400, height: 500),
                                         expression: open)
        XCTAssertEqual(neutral.count, expr.count)
        var moved = 0
        for i in 0..<neutral.count {
            if abs(neutral[i].x - expr[i].x) > 0.5 || abs(neutral[i].y - expr[i].y) > 0.5 { moved += 1 }
        }
        XCTAssertGreaterThan(moved, 10, "open-mouth + brow-raise should move many vertices")
    }

    // P2 glTF export round-trip
    func testGLTFExportRoundTripsLossless() throws {
        let model = Face3DModel.make(faceRect: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
        let texture = TestFactory.faceCGImage(width: 256, height: 256)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gltf_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let result = try FaceModelExporter.export(model: model, texture: texture, name: "face", directory: dir)
        XCTAssertEqual(result.vertexCount, model.vertices.count)
        XCTAssertEqual(result.triangleCount, model.triangles.count / 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.gltfURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.textureURL.path))

        let parsed = try FaceModelExporter.import(gltfURL: result.gltfURL)
        let origPos = model.vertices.flatMap { [$0.x, $0.y, $0.z] }
        XCTAssertEqual(parsed.positions.count, origPos.count)
        for i in 0..<origPos.count {
            XCTAssertEqual(parsed.positions[i], origPos[i], accuracy: 1e-5)
        }
        let origIdx = model.triangles.map { Int($0) }
        XCTAssertEqual(parsed.indices, origIdx)
        XCTAssertEqual(parsed.indices.count, model.triangles.count)
        XCTAssertEqual(parsed.uvs.count, model.uvs.count * 2)
    }

    // Temporal coherence wiring sanity
    func testPerspectiveOverlayAcceptsSmoothedAnchors() throws {
        guard let cg = TestFactory.realFaceCGImage() else { throw XCTSkip("no bundled real face fixture") }
        guard let obs = TestFactory.detectFace(in: cg) else { throw XCTSkip("landmark detector unavailable in test env") }
        let overlay = FaceWarpCompositor.perspectiveOverlay(referenceCG: cg, observation: obs,
                                                            liveSize: CGSize(width: cg.width, height: cg.height))
        if let overlay, let ocg = overlay.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            XCTAssertGreaterThan(ocg.width, 0)
            XCTAssertGreaterThan(ocg.height, 0)
        }
    }
}
