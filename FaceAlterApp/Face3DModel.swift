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
            return MouthInterior(vertices: verts, uvs: uv, triangles: tris, texture: interiorTexture())
        }

        /// Procedural interior texture mapping a realistic open mouth: a thin
        /// upper-teeth row at the very top, upper gum, a mostly DARK oral cavity,
        /// and a pink tongue at the bottom. UV v=0 top (teeth) .. v=1 bottom (tongue).
        private static func interiorTexture() -> CGImage {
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
            let prov = CGDataProvider(data: Data(bytes: px, count: px.count) as CFData)!
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: w * 4, space: cs,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        }
    }

    /// Projects the mouth-interior shell (used by the renderer when open).
    func projectInterior(_ mi: MouthInterior, pose: Pose, size: CGSize,
                         expression: Expression) -> [CGPoint] {
        projectedShell(mi.vertices, uvs: mi.uvs, tris: mi.triangles, pose: pose, size: size, expression: expression)
    }

    /// Generic shell projector (interior or future shells) reusing the same pinhole
    /// math, so the interior and the front face share one camera/painter's pass.
    private func projectedShell(_ vlist: [Vertex3D], uvs: [CGPoint], tris: [UInt16],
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

