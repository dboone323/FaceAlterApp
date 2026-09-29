import CoreGraphics
import CoreImage
import AppKit

/// Renders the `Face3DModel` mesh textured with the reference image, viewed
/// through a real perspective camera at the fitted pose. This is the 3D-filter
/// core: instead of a 2D TPS warp (which tears under pose), we draw mesh
/// triangles back-to-front and, for every rasterized pixel, barycentrically
/// interpolate the vertex UVs and BILINEARLY sample the texture. This gives
/// full-resolution texturing (the first version used per-vertex Gouraud shading,
/// which quantized the whole face to ~672 color samples and looked blocky).
///
/// When the face is open-mouthed, a separate `MouthInterior` shell (teeth/cavity/
/// tongue) is drawn *behind* the lips, so an open mouth reveals a real interior
/// instead of a flattened lower lip. All shells share one pinhole camera and one
/// painter's pass (sorted by mean camera depth, interior first).
///
/// Output is a full-frame `CGImage` (transparent outside the mesh) ready to be
/// composited over the live camera frame through the segmentation/feathered mask.
enum PerspectiveMeshRenderer {

    /// One textured triangle mesh to draw in the painter's pass.
    private struct Shell {
        var pts: [CGPoint]          // projected vertices (pixel space)
        var uvPx: [CGPoint]         // per-vertex UV in the shell's texture pixels
        var shade: [Float]          // per-vertex skin-shade factor (SSS/specular)
        var tris: [UInt16]          // shared triangle indices
        var texData: [UInt8]        // texture RGBA bytes (retained; pointer derived on use)
        var texW: Int
        var texH: Int
        var depth: Float            // mean camera depth (for painter's sort)
    }

    /// Caches the decoded reference-texture bytes across frames. `makeFaceShell`
    /// used to re-decode the entire reference image into RGBA *every frame* even
    /// though the reference is static. The cache is keyed on object identity
    /// (`===`): the caller-supplied `textureCacheKey` when given (stable across
    /// frames, e.g. the source `NSImage`), otherwise the `CGImage` itself. A key
    /// change (new reference photo) decodes once and then hits.
    ///
    /// `NSLock` guards the mutable state so concurrent renders can't race; the
    /// class is `@unchecked Sendable` because the lock owns the invariant, and a
    /// `static let` keeps this sound under Swift 6 strict concurrency.
    private final class ReferenceTextureCache: @unchecked Sendable {
        private let lock = NSLock()
        private weak var key: AnyObject?
        private var width: Int = 0
        private var height: Int = 0
        private var bytes: [UInt8] = []

        /// The cached decode for `key` matching `width` x `height`, or `nil` on a miss.
        func cachedBytes(for key: AnyObject, width: Int, height: Int) -> [UInt8]? {
            lock.lock()
            defer { lock.unlock() }
            guard let current = self.key,
                  current === key,
                  self.width == width,
                  self.height == height,
                  self.bytes.count == width * height * 4 else { return nil }
            return bytes
        }

        func store(_ bytes: [UInt8], for key: AnyObject, width: Int, height: Int) {
            lock.lock()
            defer { lock.unlock() }
            self.key = key
            self.width = width
            self.height = height
            self.bytes = bytes
        }
    }

    private static let referenceTextureCache = ReferenceTextureCache()

    /// Renders the face mesh (and optional mouth interior) to a full-frame RGBA.
    ///
    /// - Parameter textureCacheKey: optional stable identity for the reference
    ///   texture (e.g. the source `NSImage`). When the same key is passed across
    ///   frames, the decoded reference bytes are reused instead of re-decoded.
    ///   Defaults to `nil`, in which case the `CGImage` instance itself is the key.
    static func render(model: Face3DModel,
                       reference: CGImage,
                       pose: Face3DModel.Pose,
                       size: CGSize,
                       expression: Face3DModel.Expression = Face3DModel.Expression(),
                       textureCacheKey: AnyObject? = nil) -> CGImage? {
        let width = max(1, Int(size.width))
        let height = max(1, Int(size.height))

        // ---- Build shells (face first) ----
        var shells: [Shell] = []

        // Face shell: project + decode the reference texture.
        let facePts = model.projectedPoints(pose: pose, size: size, expression: expression)
        guard facePts.count == model.vertices.count else { return nil }
        let faceShade = Face3DModel.skinShade(vertices: model.vertices, triangles: model.triangles)
        guard let faceShell = makeFaceShell(pts: facePts, uv: model.uvs, shade: faceShade,
                                            model: model, reference: reference,
                                            cacheKey: textureCacheKey) else { return nil }
        shells.append(faceShell)

        // Mouth-interior shell: only when meaningfully open. It sits behind the
        // lips; the open mouth (front face morph drops the lower lip) reveals it.
        if expression.mouthOpen > 0.15 {
            let mi = Face3DModel.MouthInterior.make(open: expression.mouthOpen)
            let miPts = model.projectInterior(mi, pose: pose, size: size, expression: expression)
            guard miPts.count == mi.vertices.count else { return nil }
            if let miShell = makeInteriorShell(pts: miPts, interior: mi) {
                shells.append(miShell)
            }
        }

        // ---- Paint shells back-to-front in a single buffer. ----
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        // Sort shell indices by mean depth ascending (far first).
        let order = shells.indices.sorted { shells[$0].depth < shells[$1].depth }
        for si in order {
            let shell = shells[si]
            for tri in 0..<(shell.tris.count / 3) {
                let i0 = Int(shell.tris[3 * tri])
                let i1 = Int(shell.tris[3 * tri + 1])
                let i2 = Int(shell.tris[3 * tri + 2])
                shell.texData.withUnsafeBufferPointer { buf in
                    rasterizeTriangle(p0: shell.pts[i0], p1: shell.pts[i1], p2: shell.pts[i2],
                                      uv0: shell.uvPx[i0], uv1: shell.uvPx[i1], uv2: shell.uvPx[i2],
                                      shade0: shell.shade[i0], shade1: shell.shade[i1], shade2: shell.shade[i2],
                                      ref: buf, refW: shell.texW, refH: shell.texH,
                                      width: width, height: height, pixels: &pixels)
                }
            }
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(bytes: pixels, count: width * height * 4) as CFData),
              let out = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                bytesPerRow: width * 4, space: cs,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            return nil
        }
        return out
    }

    // MARK: - Shell builders

    private static func makeFaceShell(pts: [CGPoint], uv: [CGPoint], shade: [Float],
                                       model: Face3DModel, reference: CGImage,
                                       cacheKey: AnyObject? = nil) -> Shell? {
        let refW = reference.width, refH = reference.height
        guard refW > 0, refH > 0 else { return nil }
        // The reference texture is static across frames: reuse the decoded
        // bytes when the cache key matches instead of re-decoding every frame.
        // A miss (first frame, or a new reference photo) decodes and stores.
        let key: AnyObject = cacheKey ?? reference
        let refPixels: [UInt8]
        if let cached = referenceTextureCache.cachedBytes(for: key, width: refW, height: refH) {
            refPixels = cached
        } else {
            var decoded = [UInt8](repeating: 0, count: refW * refH * 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: &decoded, width: refW, height: refH,
                                      bitsPerComponent: 8, bytesPerRow: refW * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(reference, in: CGRect(x: 0, y: 0, width: refW, height: refH))
            referenceTextureCache.store(decoded, for: key, width: refW, height: refH)
            refPixels = decoded
        }
        let uvPx: [CGPoint] = uv.map { uvp in
            CGPoint(x: uvp.x * CGFloat(refW), y: (1 - uvp.y) * CGFloat(refH))
        }
        // Mean depth from canonical z (front face, so positive).
        let depth = model.vertices.map { $0.z }.reduce(0, +) / Float(model.vertices.count)
        return Shell(pts: pts, uvPx: uvPx, shade: shade, tris: model.triangles, texData: refPixels,
                     texW: refW, texH: refH, depth: -depth)   // negative so it sorts AFTER interior
    }

    private static func makeInteriorShell(pts: [CGPoint], interior: Face3DModel.MouthInterior) -> Shell? {
        let refW = interior.texture.width, refH = interior.texture.height
        guard refW > 0, refH > 0 else { return nil }
        var refPixels = [UInt8](repeating: 0, count: refW * refH * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &refPixels, width: refW, height: refH,
                                  bitsPerComponent: 8, bytesPerRow: refW * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(interior.texture, in: CGRect(x: 0, y: 0, width: refW, height: refH))
        let uvPx: [CGPoint] = interior.uvs.map { uv in
            CGPoint(x: uv.x * CGFloat(refW), y: (1 - uv.y) * CGFloat(refH))
        }
        // Interior is drawn ON TOP of the face (a decal in the mouth opening):
        // larger depth => drawn later in the ascending painter's sort. Lips/jaw
        // remain around it, so the full lower face stays intact.
        let depth = interior.vertices.map { $0.z }.reduce(0, +) / Float(interior.vertices.count)
        // Interior has no skin shading (it's teeth/tongue/cavity), so shade is
        // uniform 1.0 — the rasterizer still interpolates it, leaving colors raw.
        let shade = [Float](repeating: 1.0, count: interior.vertices.count)
        return Shell(pts: pts, uvPx: uvPx, shade: shade, tris: interior.triangles, texData: refPixels,
                     texW: refW, texH: refH, depth: depth + 2.0)
    }

    // MARK: - Rasterizer

    /// Barycentric triangle rasterizer with per-pixel UV interpolation +
    /// bilinear texture sampling, writing premultiplied RGBA into `pixels`.
    /// Overwrites (painter's algorithm: far shells drawn first, near last).
    private static func rasterizeTriangle(p0: CGPoint, p1: CGPoint, p2: CGPoint,
                                          uv0: CGPoint, uv1: CGPoint, uv2: CGPoint,
                                          shade0: Float, shade1: Float, shade2: Float,
                                          ref: UnsafeBufferPointer<UInt8>, refW: Int, refH: Int,
                                          width: Int, height: Int, pixels: inout [UInt8]) {
        let minX = max(0, Int(floor(min(p0.x, p1.x, p2.x))))
        let maxX = min(width - 1, Int(ceil(max(p0.x, p1.x, p2.x))))
        let minY = max(0, Int(floor(min(p0.y, p1.y, p2.y))))
        let maxY = min(height - 1, Int(ceil(max(p0.y, p1.y, p2.y))))
        guard maxX >= minX, maxY >= minY else { return }

        let denom = (p1.y - p2.y) * (p0.x - p2.x) + (p2.x - p1.x) * (p0.y - p2.y)
        guard abs(denom) > 1e-6 else { return }

        for y in minY...maxY {
            for x in minX...maxX {
                let px = CGFloat(x) + 0.5
                let py = CGFloat(y) + 0.5
                let w0 = ((p1.y - p2.y) * (px - p2.x) + (p2.x - p1.x) * (py - p2.y)) / denom
                let w1 = ((p2.y - p0.y) * (px - p2.x) + (p0.x - p2.x) * (py - p2.y)) / denom
                let w2 = 1 - w0 - w1
                guard w0 >= 0, w1 >= 0, w2 >= 0 else { continue }

                let u = w0 * uv0.x + w1 * uv1.x + w2 * uv2.x
                let v = w0 * uv0.y + w1 * uv1.y + w2 * uv2.y
                let (r, g, b) = bilinear(ref: ref, refW: refW, refH: refH, u: u, v: v)

                // Skin shading: interpolate the per-vertex shade (SSS wrap +
                // specular) and multiply the texture color so the face reads as
                // lit skin rather than a flat texture. (Metal compute would do
                // this per-fragment, but Core Image path is real-time sufficient.)
                let sh = w0 * CGFloat(shade0) + w1 * CGFloat(shade1) + w2 * CGFloat(shade2)

                let idx = (y * width + x) * 4
                pixels[idx]     = UInt8(clamping: Int(CGFloat(r) * CGFloat(sh)))
                pixels[idx + 1] = UInt8(clamping: Int(CGFloat(g) * CGFloat(sh)))
                pixels[idx + 2] = UInt8(clamping: Int(CGFloat(b) * CGFloat(sh)))
                pixels[idx + 3] = 255
            }
        }
    }

    /// Bilinear sample of an RGBA buffer at fractional (u,v) pixels.
    private static func bilinear(ref: UnsafeBufferPointer<UInt8>, refW: Int, refH: Int,
                                 u: CGFloat, v: CGFloat) -> (UInt8, UInt8, UInt8) {
        let cu = min(max(u, 0), CGFloat(refW - 1))
        let cv = min(max(v, 0), CGFloat(refH - 1))
        let x0 = Int(floor(cu)), y0 = Int(floor(cv))
        let x1 = min(x0 + 1, refW - 1), y1 = min(y0 + 1, refH - 1)
        let fx = cu - CGFloat(x0), fy = cv - CGFloat(y0)

        func texel(_ x: Int, _ y: Int) -> (CGFloat, CGFloat, CGFloat) {
            let i = (y * refW + x) * 4
            return (CGFloat(ref[i]), CGFloat(ref[i + 1]), CGFloat(ref[i + 2]))
        }
        let (r00, g00, b00) = texel(x0, y0)
        let (r10, g10, b10) = texel(x1, y0)
        let (r01, g01, b01) = texel(x0, y1)
        let (r11, g11, b11) = texel(x1, y1)

        let r = lerp(lerp(r00, r10, fx), lerp(r01, r11, fx), fy)
        let g = lerp(lerp(g00, g10, fx), lerp(g01, g11, fx), fy)
        let b = lerp(lerp(b00, b10, fx), lerp(b01, b11, fx), fy)
        return (UInt8(clamping: Int(r)), UInt8(clamping: Int(g)), UInt8(clamping: Int(b)))
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
}
