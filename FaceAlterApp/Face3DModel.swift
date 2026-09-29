import CoreGraphics
import Foundation
import AppKit
import simd

/// Minimal but real 3D-morphable-style face model for RGB-only face filters.
///
/// Snap/ARKit get a true 3D mesh from a fitted 3DMM. On a plain macOS webcam we
/// have no depth, so we build a *canonical* frontal mesh (a dense vertex grid
/// with a convex z-bulge to fake facial roundness) in a normalized space, give
/// every vertex a UV coordinate into the *reference face texture*, and then drive
/// it with a 6-DoF pose (from `Face3DFitter`) through a real **perspective**
/// camera. This replaces the 2D TPS warp for the overlay: the same texture now
/// turns/nods/tilts with correct foreshortening instead of shearing in the plane.
struct Face3DModel {

    // MARK: - Math types

    /// 3D point in the model's canonical (frontal, centered, y-up) space.
    struct Vertex3D {
        var x: Float
        var y: Float
        var z: Float
    }

    /// 6-DoF rigid pose: rotation (yaw/pitch/roll, radians) about the face
    /// centroid + translation in normalized image units (x,y) + uniform scale.
    struct Pose {
        var yaw: Float = 0      // turn left/right
        var pitch: Float = 0    // nod up/down
        var roll: Float = 0     // tilt head
        var tx: Float = 0       // translation x (normalized)
        var ty: Float = 0       // translation y (normalized)
        var scale: Float = 1    // uniform scale
    }

    /// Per-frame facial expression, normalized in [-1,1] (or [0,1] for open/close).
    /// Derived from live landmark ratios; drives the mesh morph so the overlay
    /// mouth/eyes move with the user instead of being frozen.
    struct Expression {
        var mouthOpen: Float = 0   // 0 = closed, 1 = wide open
        var eyeClose: Float = 0    // 0 = open, 1 = shut
        var smile: Float = 0       // -1 = frown, +1 = smile
        var browRaise: Float = 0   // 0 = neutral, 1 = raised (surprise/question)
        var jawOpen: Float = 0     // 0 = closed, 1 = dropped jaw (drives lower-face drop)
    }

    // MARK: - Canonical mesh

    /// Vertices in canonical space. x,y in roughly [-1,1]; z is a convex bulge
    /// (paraboloid) so the projected face has real curvature/foreshortening.
    let vertices: [Vertex3D]
    /// UV coords per vertex, normalized [0,1] mapping into the *reference* image
    /// face region (origin top-left for Core Graphics sampling).
    let uvs: [CGPoint]
    /// Triangle indices (3 per triangle).
    let triangles: [UInt16]

    private init(vertices: [Vertex3D], uvs: [CGPoint], triangles: [UInt16]) {
        self.vertices = vertices
        self.uvs = uvs
        self.triangles = triangles
    }

    /// Builds a `cols x rows` frontal mesh spanning the unit face, with a convex
    /// z-bulge and UVs that map the grid into the reference face rectangle.
    /// - Parameters:
    ///   - cols, rows: grid resolution (more = smoother silhouette).
    ///   - faceRect: reference face rectangle in normalized image space (bottom-left
    ///     origin, matching Vision landmarks) used to lay out the UVs.
    static func make(cols: Int = 24, rows: Int = 28, faceRect: CGRect) -> Face3DModel {
        var verts: [Vertex3D] = []
        var uv: [CGPoint] = []
        for r in 0..<rows {
            for c in 0..<cols {
                let u = Float(c) / Float(cols - 1)
                let v = Float(r) / Float(rows - 1)
                // Canonical x,y in [-1,1]; y-up.
                let x = u * 2 - 1
                let y = (1 - v) * 2 - 1
                // Anatomical depth profile (canonical, +z toward camera). Rather
                // than a single paraboloid balloon, compose real facial structure
                // so perspective foreshortening reads like an actual face:
                //   - overall convex head roundness (base),
                //   - a raised nose ridge along the vertical midline,
                //   - recessed eye sockets,
                //   - full cheeks flanking the nose,
                //   - a receding brow above and a tapering chin/jaw below.
                let z = anatomicalDepth(x: x, y: y)
                verts.append(Vertex3D(x: x, y: y, z: z))

                // UV: map grid (u,v) into the reference face rectangle. Convert to
                // top-left for Core Graphics by flipping v.
                let uvx = faceRect.minX + CGFloat(u) * faceRect.width
                let uvy = faceRect.minY + CGFloat(1 - v) * faceRect.height
                uv.append(CGPoint(x: uvx, y: uvy))
            }
        }

        var tris: [UInt16] = []
        let stride = UInt16(cols)
        for r in 0..<(rows - 1) {
            for c in 0..<(cols - 1) {
                let i = UInt16(r) * stride + UInt16(c)
                let j = i + 1
                let k = i + stride
                let l = k + 1
                tris.append(contentsOf: [i, k, j, j, k, l])
            }
        }
        return Face3DModel(vertices: verts, uvs: uv, triangles: tris)
    }

    /// Anatomical canonical depth (+z toward camera) composed from real facial
    /// structure so perspective foreshortening looks like a face turning, not a
    /// balloon. Inputs x,y in [-1,1], y-up. Returns z in roughly [0, 0.6].
    private static func anatomicalDepth(x: Float, y: Float) -> Float {
        // 1. Base head roundness (paraboloid): strong at center, 0 at the rim.
        let r2 = x * x + y * y
        let base = 0.32 * (1 - min(1, r2))

        // 2. Nose ridge: a raised vertical band along the midline, peaking mid-face.
        let noseBand = expf(-powf((x / 0.16), 2))            // narrow band at x≈0
        let noseHeight = expf(-powf(((y - 0.05) / 0.45), 2))  // along mid-face vertically
        let nose = 0.22 * noseBand * noseHeight

        // 3. Recessed eye sockets: two soft dips at (±0.35, +0.32).
        let eyeL = expf(-(powf((x + 0.35) / 0.22, 2) + powf((y - 0.34) / 0.16, 2)))
        let eyeR = expf(-(powf((x - 0.35) / 0.22, 2) + powf((y - 0.34) / 0.16, 2)))
        let sockets = -0.12 * (eyeL + eyeR)

        // 4. Cheek fullness: flanking the nose, around (±0.5, -0.05).
        let cheekL = expf(-(powf((x + 0.5) / 0.3, 2) + powf((y + 0.05) / 0.3, 2)))
        let cheekR = expf(-(powf((x - 0.5) / 0.3, 2) + powf((y + 0.05) / 0.3, 2)))
        let cheeks = 0.10 * (cheekL + cheekR)

        // 5. Receding brow (dip) above the eyes and a gentle chin bump below.
        let brow = -0.06 * expf(-(powf(x / 0.6, 2) + powf((y - 0.62) / 0.12, 2)))
        let chin = 0.05 * expf(-(powf(x / 0.35, 2) + powf((y + 0.78) / 0.18, 2)))

        // 6. Jaw taper: pull the lower-outside corners back so the silhouette
        // narrows toward the chin instead of staying a full oval.
        let jaw = -0.10 * max(0.0, -y) * expf(-powf(x / 0.8, 2))

        return max(0, base + nose + sockets + cheeks + brow + chin + jaw)
    }

    // MARK: - Perspective projection

    /// Projects the (pose-transformed) canonical mesh into image pixel space
    /// using a pinhole camera. Returns one `(x,y)` pixel point per vertex.
    ///
    /// Camera: fixed focal length `f` (in normalized half-height units), located
    /// at distance `dist` on +Z looking toward origin. After applying the rigid
    /// pose to each vertex, we divide by the rotated depth — this is the real
    /// source of perspective foreshortening (near features enlarge, far shrink)
    /// that a 2D TPS warp cannot reproduce.
    /// - Parameters:
    ///   - pose: rigid 6-DoF pose.
    ///   - size: output image size in pixels.
    ///   - f: focal length in normalized half-height units (e.g. 1.5 ≈ 50mm equiv).
    ///   - dist: camera distance (normalized units).
    func projectedPoints(pose: Pose, size: CGSize, f: Float = 1.5, dist: Float = 3.0,
                          expression: Expression = Expression()) -> [CGPoint] {
        let cs = cos(pose.yaw), sn = sin(pose.yaw)
        let cp = cos(pose.pitch), sp = sin(pose.pitch)
        let cr = cos(pose.roll), sr = sin(pose.roll)
        let s = max(0.05, pose.scale)

        let w = Float(size.width)
        let h = Float(size.height)

        return vertices.map { v in
            // 0. Expression morph (in canonical space, before rigid pose).
            let mv = morph(vertex: v, expression: expression)
            // 1. Apply per-vertex scale (identity shape placeholder; extended later).
            let x = mv.x * s
            let y = mv.y * s
            let z = mv.z * s

            // 2. Rotate yaw (about Y), pitch (about X), roll (about Z).
            // yaw
            let x1 = cs * x + sn * z
            let z1 = -sn * x + cs * z
            // pitch
            let y1 = cp * y - sp * z1
            let z2 = sp * y + cp * z1
            // roll
            let x2 = cr * x1 - sr * y1
            let y2 = sr * x1 + cr * y1

            // 3. Translate + push to camera distance.
            let Xc = x2 + pose.tx
            let Yc = y2 + pose.ty
            let Zc = z2 + dist

            // 4. Pinhole perspective divide. Note the y term is negated so the
            // output lands in TOP-LEFT raster space (canonical +y = up maps to a
            // smaller pixel row), matching WarpPipeline's upright output. The x
            // and y axes are scaled by their OWN pixel extents (0.5*w, 0.5*h) so
            // the mesh keeps the frame's aspect ratio instead of being sheared
            // toward the upper-left on non-square frames.
            let px = (f * Xc / Zc) * 0.5 * w + 0.5 * w
            let py = 0.5 * h - (f * Yc / Zc) * 0.5 * h
            return CGPoint(x: CGFloat(px), y: CGFloat(py))
        }
    }

    /// Expression morph in canonical space. Moves the lower face for mouth open
    /// and smile, and the eye row for eye closure. Cheap, deterministic, and
    /// driven entirely by `Expression` (which the compositor fills from live
    /// landmark ratios). Edit-only deformation — no extra vertices needed.
    private func morph(vertex v: Vertex3D, expression e: Expression) -> Vertex3D {
        var x = v.x, y = v.y, z = v.z
        let mouthBand = expf(-powf((y + 0.45) / 0.22, 2))   // lower-face region
        let lowerFace = expf(-powf((y + 0.1) / 0.5, 2))       // jaw/chin/lower cheek
        let eyeBand = expf(-powf((y - 0.34) / 0.16, 2))       // eye-row region
        let browBand = expf(-powf((y - 0.62) / 0.18, 2))      // brow region

        // Mouth open: drop the lower lip / chin, bulge the mouth region forward,
        // AND recede the front-face mouth region BEHIND the interior shell so the
        // open mouth reveals teeth/cavity/tongue instead of a solid lip cover.
        let open = max(0, e.mouthOpen)
        y -= 0.18 * open * mouthBand
        z += 0.10 * open * mouthBand
        z -= 0.55 * open * mouthBand   // recede behind interior shell (reveal it)

        // Jaw drop: separate coefficient that lowers the whole lower face (chin
        // + jaw) so the mouth opening reads as a real dropped jaw, not just a
        // lip stretch. Combines with mouthOpen for a convincing "open" expression.
        let jaw = max(0, e.jawOpen)
        y -= 0.12 * jaw * lowerFace

        // Smile: pull the mouth corners up and out (cheeks rise).
        let sm = max(0, e.smile)
        y += 0.10 * sm * expf(-(powf((x - 0.45) / 0.3, 2) + powf((y + 0.45) / 0.2, 2)))
        y += 0.10 * sm * expf(-(powf((x + 0.45) / 0.3, 2) + powf((y + 0.45) / 0.2, 2)))
        y += 0.05 * sm * lowerFace

        // Frown: push the mouth corners down.
        let frown = max(0, -e.smile)
        y -= 0.08 * frown * mouthBand

        // Eye close: raise the lower lid (compress the eye band vertically).
        let close = max(0, e.eyeClose)
        y += 0.06 * close * eyeBand

        // Brow raise: lift the brow region upward (surprise / questioning look).
        let brow = max(0, e.browRaise)
        y += 0.10 * brow * browBand

        return Vertex3D(x: x, y: y, z: z)
    }

    /// Projects a single canonical 3D point through the same pinhole camera as
    /// `projectedPoints`, so the fitter can minimize anchor reprojection error.
    static func project(_ v: Vertex3D, pose: Pose, size: CGSize, f: Float = 1.5, dist: Float = 3.0) -> CGPoint {
        let cs = cos(pose.yaw), sn = sin(pose.yaw)
        let cp = cos(pose.pitch), sp = sin(pose.pitch)
        let cr = cos(pose.roll), sr = sin(pose.roll)
        let s = max(0.05, pose.scale)
        let w = Float(size.width)
        let h = Float(size.height)

        let x = v.x * s, y = v.y * s, z = v.z * s
        let x1 = cs * x + sn * z
        let z1 = -sn * x + cs * z
        let y1 = cp * y - sp * z1
        let z2 = sp * y + cp * z1
        let x2 = cr * x1 - sr * y1
        let y2 = sr * x1 + cr * y1
        let Xc = x2 + pose.tx
        let Yc = y2 + pose.ty
        let Zc = z2 + dist
        let px = (f * Xc / Zc) * 0.5 * w + 0.5 * w
        let py = 0.5 * h - (f * Yc / Zc) * 0.5 * h
        return CGPoint(x: CGFloat(px), y: CGFloat(py))
    }

    // MARK: - Normals + skin shading (subsurface / specular approximation)

    /// Computes per-vertex normals (in canonical space) by averaging the face
    /// normals of all triangles incident to each vertex. `simd` keeps this cheap
    /// for the ~672-vertex mesh.
    static func vertexNormals(vertices: [Vertex3D], triangles: [UInt16]) -> [simd_float3] {
        var normals = [simd_float3](repeating: .zero, count: vertices.count)
        let to3: (Vertex3D) -> simd_float3 = { simd_float3($0.x, $0.y, $0.z) }
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let ia = Int(triangles[t]), ib = Int(triangles[t + 1]), ic = Int(triangles[t + 2])
            let a = to3(vertices[ia]), b = to3(vertices[ib]), c = to3(vertices[ic])
            let fn = simd_cross(b - a, c - a)
            let len = simd_length(fn)
            let n = len > 1e-8 ? fn / len : simd_float3(0, 0, 1)
            normals[ia] += n; normals[ib] += n; normals[ic] += n
        }
        for i in 0..<normals.count {
            let l = simd_length(normals[i])
            normals[i] = l > 1e-8 ? normals[i] / l : simd_float3(0, 0, 1)
        }
        return normals
    }

    /// Per-vertex skin shade factor in [~0.6, ~1.25]: a soft "wrap" diffuse
    /// (approximates subsurface scattering — light wraps around the curvature)
    /// plus a tight specular lobe for a faint skin sheen. `lightDir` is the
    /// canonical-space key light (toward camera + slightly up-left). Pure and
    /// deterministic so the renderer can interpolate it per-pixel.
    static func skinShade(vertices: [Vertex3D], triangles: [UInt16],
                          lightDir: simd_float3 = simd_normalize(simd_float3(-0.35, 0.5, 0.8))) -> [Float] {
        let normals = vertexNormals(vertices: vertices, triangles: triangles)
        return normals.map { n in
            let ndl = max(0.0, simd_dot(n, lightDir))           // diffuse term
            let wrap = (ndl * 0.5 + 0.5)                          // wrap-around (SSS-like)
            let diffuse = 0.55 + 0.45 * Float(wrap)               // ambient floor + wrap
            // Specular: reflect light about normal, peek at the camera (+z).
            let r = simd_reflect(-lightDir, n)
            let spec = pow(max(0.0, r.z), 24) * 0.18             // tight skin sheen
            return min(1.25, max(0.6, diffuse + Float(spec)))
        }
    }

    // MARK: - Mouth interior shell (real open-mouth geometry)

    /// A back-wall mesh that sits *behind* the lips so an open mouth reveals an
    /// actual interior (upper teeth, cavity, tongue) instead of a flattened lower
    /// lip. Built procedurally; its texture is `interiorTexture` (not the face).
    struct MouthInterior {
        let vertices: [Vertex3D]
        let uvs: [CGPoint]            // normalized [0,1] into the interior texture
        let triangles: [UInt16]
        /// Procedural interior texture: white upper-teeth band, dark cavity, pink
        /// tongue lower. UV v=0 top (teeth) .. v=1 bottom (tongue).
        let texture: CGImage

        /// Builds the interior shell for a given mouth-open amount. The shell bows
        /// backward (negative z) and widens downward with `open`, so opening the
        /// mouth enlarges the visible cavity.
        static func make(open: Float) -> MouthInterior {
            let cols = 18, rows = 12
            var verts: [Vertex3D] = []
            var uv: [CGPoint] = []
            let open = max(0, min(1, open))
            for r in 0..<rows {
                for c in 0..<cols {
                    let u = Float(c) / Float(cols - 1)
                    let v = Float(r) / Float(rows - 1)
                    let x = (u * 2 - 1) * Float(0.20)        // mouth width (tight)
                    let yTop = Float(-0.34)                    // lip line
                    let yBot = Float(-0.34) - Float(0.16) * (Float(0.4) + Float(0.6) * open)  // small drop
                    let y = yTop + (yBot - yTop) * v
                    // Bow the back wall backward (away from camera) and slightly
                    // forward at the rim so it reads as an interior cavity.
                    let back = -0.22 - 0.10 * open
                    let z = back + 0.04 * Float(sin(Double(Float.pi) * Double(v)))   // curve
                    verts.append(Vertex3D(x: x, y: y, z: z))
                    uv.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
                }
            }
            var tris: [UInt16] = []
            let stride = UInt16(cols)
            for r in 0..<(rows - 1) {
                for c in 0..<(cols - 1) {
                    let i = UInt16(r) * stride + UInt16(c)
                    let j = i + 1, k = i + stride, l = k + 1
                    tris.append(contentsOf: [i, k, j, j, k, l])
                }
            }
            return MouthInterior(vertices: verts, uvs: uv, triangles: tris, texture: cachedInteriorTexture)
        }

        /// Procedural interior texture mapping a realistic open mouth: a thin
        /// upper-teeth row at the very top, upper gum, a mostly DARK oral cavity,
        /// and a pink tongue at the bottom. UV v=0 top (teeth) .. v=1 bottom (tongue).
        ///
        /// The content is fully deterministic (fixed 64x48, no parameters), so it
        /// is built once and cached instead of being rebuilt on every
        /// `make(open:)` call. If CoreGraphics ever refuses the fixed parameters
        /// (practically unreachable), it degrades to a 1x1 white image rather
        /// than trapping, keeping the mouth shell renderable.
        private nonisolated(unsafe) static let cachedInteriorTexture: CGImage = {
            let w = 64, h = 48
            var px = [UInt8](repeating: 0, count: w * h * 4)
            for y in 0..<h {
                let v = Float(y) / Float(h - 1)
                for x in 0..<w {
                    var (r, g, b): (UInt8, UInt8, UInt8)
                    if v < 0.28 {
                        // Upper teeth: white with vertical gaps (mimic incisors).
                        let gap = (x % 7 < 1) ? 0.55 : 1.0
                        let shade = UInt8(235 * gap)
                        r = shade; g = shade; b = UInt8(225 * gap)
                    } else if v < 0.36 {
                        // Upper gum: pinkish.
                        r = 205; g = 130; b = 140
                    } else if v < 0.62 {
                        // Oral cavity: medium dark-red interior (visible depth,
                        // not a black void) so the open mouth reads naturally.
                        let shade = Float(95 + 25 * abs(Float(x) / Float(w - 1) - 0.5))
                        r = UInt8(shade); g = UInt8(shade * 0.42); b = UInt8(shade * 0.48)
                    } else {
                        // Tongue: pink with a center ridge (lighter middle).
                        let cx = Float(x) / Float(w - 1) - 0.5
                        let ridge = 1.0 - 0.35 * abs(cx) * 2
                        let base = UInt8(200 * ridge)
                        r = base; g = UInt8(115 * ridge); b = UInt8(125 * ridge)
                    }
                    let i = (y * w + x) * 4
                    px[i] = r; px[i + 1] = g; px[i + 2] = b; px[i + 3] = 255
                }
            }
            let cs = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            if let prov = CGDataProvider(data: Data(bytes: px, count: px.count) as CFData),
               let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                 bytesPerRow: w * 4, space: cs, bitmapInfo: bitmapInfo,
                                 provider: prov, decode: nil, shouldInterpolate: true,
                                 intent: .defaultIntent) {
                return img
            }
            // Graceful degradation (see doc comment): a blank texture instead of a trap.
            let white = Data([UInt8(255), 255, 255, 255]) as CFData
            if let prov = CGDataProvider(data: white),
               let img = CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                                 bytesPerRow: 4, space: cs, bitmapInfo: bitmapInfo,
                                 provider: prov, decode: nil, shouldInterpolate: true,
                                 intent: .defaultIntent) {
                return img
            }
            fatalError("CoreGraphics could not create even a 1x1 image")
        }()
    }

    /// Projects the mouth-interior shell (used by the renderer when open).
    func projectInterior(_ mi: MouthInterior, pose: Pose, size: CGSize,
                         expression: Expression) -> [CGPoint] {
        projectedShell(mi.vertices, pose: pose, size: size, expression: expression)
    }

    /// Generic shell projector (interior or future shells) reusing the same pinhole
    /// math, so the interior and the front face share one camera/painter's pass.
    private func projectedShell(_ vlist: [Vertex3D],
                                pose: Pose, size: CGSize, expression: Expression,
                                f: Float = 1.5, dist: Float = 3.0) -> [CGPoint] {
        let cs = cos(pose.yaw), sn = sin(pose.yaw)
        let cp = cos(pose.pitch), sp = sin(pose.pitch)
        let cr = cos(pose.roll), sr = sin(pose.roll)
        let s = max(0.05, pose.scale)
        let w = Float(size.width), h = Float(size.height)
        return vlist.map { v in
            let mv = morph(vertex: v, expression: expression)
            let x = mv.x * s, y = mv.y * s, z = mv.z * s
            let x1 = cs * x + sn * z
            let z1 = -sn * x + cs * z
            let y1 = cp * y - sp * z1
            let z2 = sp * y + cp * z1
            let x2 = cr * x1 - sr * y1
            let y2 = sr * x1 + cr * y1
            let Xc = x2 + pose.tx
            let Yc = y2 + pose.ty
            let Zc = z2 + dist
            let px = (f * Xc / Zc) * 0.5 * w + 0.5 * w
            let py = 0.5 * h - (f * Yc / Zc) * 0.5 * h
            return CGPoint(x: CGFloat(px), y: CGFloat(py))
        }
    }
}

enum FaceModelExporter {

    struct ExportResult {
        let gltfURL: URL
        let textureURL: URL
        let vertexCount: Int
        let triangleCount: Int
    }

    /// Writes `model` + its reference `texture` as `<name>.gltf` + `<name>.png`
    /// into `directory`. The mesh is stored with POSITION (canonical xyz),
    /// NORMAL (computed), and TEXCOORD_0 (uv) accessors; the texture is embedded
    /// as an external image reference (portable, no base64 bloat).
    static func export(model: Face3DModel, texture: CGImage, name: String,
                       directory: URL) throws -> ExportResult {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let positions = model.vertices.flatMap { [$0.x, $0.y, $0.z] }
        let normals = Face3DModel.vertexNormals(vertices: model.vertices,
                                                 triangles: model.triangles).flatMap { [$0.x, $0.y, $0.z] }
        let uvs = model.uvs.flatMap { [Float($0.x), Float($0.y)] }
        let indices = model.triangles.map { Int($0) }

        // --- glTF JSON assembly (minimal, valid 2.0). ---
        let gltf: [String: Any] = [
            "asset": ["version": "2.0", "generator": "FaceAlterApp FaceModelExporter"],
            "scenes": [["nodes": [0]]],
            "nodes": [["mesh": 0, "name": name]],
            "meshes": [["name": name, "primitives": [[
                "attributes": [
                    "POSITION": 0,
                    "NORMAL": 1,
                    "TEXCOORD_0": 2
                ],
                "indices": 3,
                "material": 0
            ]]]],
            "materials": [[
                "name": "face",
                "pbrMetallicRoughness": [
                    "baseColorTexture": ["index": 0],
                    "metallicFactor": 0.0,
                    "roughnessFactor": 0.85
                ],
                "doubleSided": true
            ]],
            "textures": [[ "source": 0 ]],
            "images": [[ "uri": "\(name).png" ]],
            "samplers": [[ "name": "default" ]],
            "buffers": [[
                "uri": "\(name).bin",
                "byteLength": bufferByteLength(positions: positions, normals: normals, uvs: uvs, indices: indices)
            ]],
            "bufferViews": [
                ["buffer": 0, "byteOffset": 0, "byteLength": positions.count * 4, "target": 34962],
                ["buffer": 0, "byteOffset": positions.count * 4, "byteLength": normals.count * 4, "target": 34962],
                ["buffer": 0, "byteOffset": (positions.count + normals.count) * 4, "byteLength": uvs.count * 4, "target": 34962],
                ["buffer": 0, "byteOffset": (positions.count + normals.count) * 4 + uvs.count * 4, "byteLength": indices.count * 4, "target": 34963]
            ],
            "accessors": [
                accessor(bufferView: 0, count: model.vertices.count, type: "VEC3", componentType: 5126, min: bboxMin(positions), max: bboxMax(positions)),
                accessor(bufferView: 1, count: model.vertices.count, type: "VEC3", componentType: 5126),
                accessor(bufferView: 2, count: model.uvs.count, type: "VEC2", componentType: 5126),
                accessor(bufferView: 3, count: indices.count, type: "SCALAR", componentType: 5125)
            ]
        ]

        let gltfURL = directory.appendingPathComponent("\(name).gltf")
        let textureURL = directory.appendingPathComponent("\(name).png")
        let binURL = directory.appendingPathComponent("\(name).bin")

        let jsonData = try JSONSerialization.data(withJSONObject: gltf, options: [.prettyPrinted])
        try jsonData.write(to: gltfURL)

        // Texture as PNG.
        guard let tctx = CGContext(data: nil, width: texture.width, height: texture.height,
                                   bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ExportError.context
        }
        tctx.draw(texture, in: CGRect(x: 0, y: 0, width: texture.width, height: texture.height))
        guard let outCG = tctx.makeImage(),
              let pngData = NSBitmapImageRep(cgImage: outCG).representation(using: .png, properties: [:]) else {
            throw ExportError.png
        }
        try pngData.write(to: textureURL)

        // Binary buffer: positions, normals, uvs (Float32 LE), indices (UInt32 LE).
        var bin = Data()
        appendFloats(&bin, positions)
        appendFloats(&bin, normals)
        appendFloats(&bin, uvs)
        appendUInt32s(&bin, indices)
        try bin.write(to: binURL)

        return ExportResult(gltfURL: gltfURL, textureURL: textureURL,
                            vertexCount: model.vertices.count,
                            triangleCount: model.triangles.count / 3)
    }

    /// Parses a previously-exported `.gltf` + `.bin` + `.png` triple back into
    /// the canonical `(positions, normals, uvs, indices, textureURL)` so callers
    /// (and the round-trip test) can verify the export is lossless.
    static func `import`(gltfURL: URL) throws -> (positions: [Float], normals: [Float],
                                                   uvs: [Float], indices: [Int], textureURL: URL) {
        let data = try Data(contentsOf: gltfURL)
        guard let gltf = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessors = gltf["accessors"] as? [[String: Any]],
              let bufferViews = gltf["bufferViews"] as? [[String: Any]],
              let buffers = gltf["buffers"] as? [[String: Any]],
              let images = gltf["images"] as? [[String: Any]] else {
            throw ExportError.malformed
        }
        let binName = (buffers[0]["uri"] as? String) ?? "model.bin"
        let binURL = gltfURL.deletingLastPathComponent().appendingPathComponent(binName)
        let bin = try Data(contentsOf: binURL)

        // Resolve each accessor's bufferView through the accessor's own
        // "bufferView" index instead of assuming the bufferViews array order
        // matches the accessor order (valid glTF makes no such guarantee).
        // POSITION = accessor 0, NORMAL = 1, TEXCOORD_0 = 2, indices = 3.
        func bufferView(forAccessor index: Int) -> [String: Any]? {
            guard index < accessors.count,
                  let viewIndex = accessors[index]["bufferView"] as? Int,
                  viewIndex >= 0, viewIndex < bufferViews.count else { return nil }
            return bufferViews[viewIndex]
        }
        guard accessors.count >= 4,
              let posView = bufferView(forAccessor: 0),
              let normView = bufferView(forAccessor: 1),
              let uvView = bufferView(forAccessor: 2),
              let idxView = bufferView(forAccessor: 3) else {
            throw ExportError.malformed
        }
        // glTF accessor "count" is the number of *vertices* (elements), not
        // floats. VEC3 => 3 floats/vertex, VEC2 => 2, SCALAR => 1.
        let posCount = (accessors[0]["count"] as? Int ?? 0) * 3
        let normCount = (accessors[1]["count"] as? Int ?? 0) * 3
        let uvCount = (accessors[2]["count"] as? Int ?? 0) * 2
        let idxCount = (accessors[3]["count"] as? Int ?? 0)
        let positions = floats(from: bin, byteOffset: posView["byteOffset"], count: posCount)
        let normals = floats(from: bin, byteOffset: normView["byteOffset"], count: normCount)
        let uvs = floats(from: bin, byteOffset: uvView["byteOffset"], count: uvCount)
        let indices = ints(from: bin, byteOffset: idxView["byteOffset"], count: idxCount)
        let imgURI = (images[0]["uri"] as? String) ?? "model.png"
        let textureURL = gltfURL.deletingLastPathComponent().appendingPathComponent(imgURI)
        return (positions: positions, normals: normals, uvs: uvs, indices: indices, textureURL: textureURL)
    }

    enum ExportError: Error { case context, png, malformed }

    // MARK: - helpers

    private static func bufferByteLength(positions: [Float], normals: [Float], uvs: [Float], indices: [Int]) -> Int {
        positions.count * 4 + normals.count * 4 + uvs.count * 4 + indices.count * 4
    }

    private static func accessor(bufferView: Int, count: Int, type: String, componentType: Int,
                                 min: [Float]? = nil, max: [Float]? = nil) -> [String: Any] {
        var a: [String: Any] = ["bufferView": bufferView, "componentType": componentType, "count": count, "type": type]
        if let min { a["min"] = min }
        if let max { a["max"] = max }
        return a
    }
    private static func bboxMin(_ p: [Float]) -> [Float] {
        guard p.count >= 3 else { return [0, 0, 0] }
        var mx = p[0], my = p[1], mz = p[2]
        for i in stride(from: 0, to: p.count, by: 3) {
            mx = min(mx, p[i]); my = min(my, p[i + 1]); mz = min(mz, p[i + 2])
        }
        return [mx, my, mz]
    }
    private static func bboxMax(_ p: [Float]) -> [Float] {
        guard p.count >= 3 else { return [0, 0, 0] }
        var mx = p[0], my = p[1], mz = p[2]
        for i in stride(from: 0, to: p.count, by: 3) {
            mx = max(mx, p[i]); my = max(my, p[i + 1]); mz = max(mz, p[i + 2])
        }
        return [mx, my, mz]
    }

    private static func appendFloats(_ data: inout Data, _ vals: [Float]) {
        vals.withUnsafeBytes { data.append(contentsOf: $0) }
    }
    private static func appendUInt32s(_ data: inout Data, _ vals: [Int]) {
        let u32 = vals.map { UInt32($0) }
        u32.withUnsafeBytes { data.append(contentsOf: $0) }
    }
    private static func floats(from bin: Data, byteOffset: Any?, count: Any?) -> [Float] {
        let off = (byteOffset as? Int) ?? 0
        let requested = (count as? Int) ?? 0
        // Clamp to the bytes actually present: a truncated .bin yields a short
        // array, never an out-of-bounds read past the buffer end.
        guard off >= 0, requested > 0, off < bin.count else { return [] }
        let available = (bin.count - off) / MemoryLayout<Float>.size
        let n = min(requested, available)
        guard n > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: (bin as NSData).bytes.advanced(by: off).bindMemory(to: Float.self, capacity: n),
                                         count: n))
    }
    private static func ints(from bin: Data, byteOffset: Any?, count: Any?) -> [Int] {
        let off = (byteOffset as? Int) ?? 0
        let requested = (count as? Int) ?? 0
        // Same truncation clamp as floats(from:), with UInt32's element size.
        guard off >= 0, requested > 0, off < bin.count else { return [] }
        let available = (bin.count - off) / MemoryLayout<UInt32>.size
        let n = min(requested, available)
        guard n > 0 else { return [] }
        let u = Array(UnsafeBufferPointer(start: (bin as NSData).bytes.advanced(by: off).bindMemory(to: UInt32.self, capacity: n),
                                          count: n))
        return u.map { Int($0) }
    }
}
