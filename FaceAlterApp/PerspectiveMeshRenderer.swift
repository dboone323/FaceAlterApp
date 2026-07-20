import CoreGraphics
import CoreImage

/// Renders the `Face3DModel` mesh textured with the reference image, viewed
/// through a real perspective camera at the fitted pose. This is the 3D-filter
/// core: instead of a 2D TPS warp (which tears under pose), we draw the mesh
/// triangles back-to-front and, for every rasterized pixel, barycentrically
/// interpolate the vertex UVs and BILINEARLY sample the reference texture. This
/// gives full-resolution texture (not the blocky per-vertex Gouraud shading the
/// first version produced — only ~672 color samples across the whole face).
///
/// Output is a full-frame `CGImage` (transparent outside the mesh) ready to be
/// composited over the live camera frame through the segmentation/feathered mask.
enum PerspectiveMeshRenderer {

    /// Renders the mesh to a full-frame RGBA image.
    /// - Parameters:
    ///   - model: canonical face mesh (with UVs into the reference image).
    ///   - reference: the reference face image used as the texture.
    ///   - pose: fitted 6-DoF pose.
    ///   - size: output image size in pixels (the live frame size).
    /// - Returns: RGBA `CGImage` with the textured mesh, or nil on failure.
    static func render(model: Face3DModel,
                       reference: CGImage,
                       pose: Face3DModel.Pose,
                       size: CGSize,
                       expression: Face3DModel.Expression = Face3DModel.Expression()) -> CGImage? {
        let width = max(1, Int(size.width))
        let height = max(1, Int(size.height))

        // Project all mesh vertices once.
        let pts = model.projectedPoints(pose: pose, size: size, expression: expression)
        guard pts.count == model.vertices.count, model.uvs.count == pts.count else { return nil }

        // Decode the reference into a raw RGBA buffer ONCE, so the rasterizer can
        // bilinearly sample any texel per output pixel (full-res texturing).
        let refW = reference.width
        let refH = reference.height
        guard refW > 0, refH > 0 else { return nil }
        var refPixels = [UInt8](repeating: 0, count: refW * refH * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let refCtx = CGContext(data: &refPixels, width: refW, height: refH,
                                     bitsPerComponent: 8, bytesPerRow: refW * 4, space: cs,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        refCtx.draw(reference, in: CGRect(x: 0, y: 0, width: refW, height: refH))

        // Per-vertex UV in reference TOP-LEFT pixel coordinates. UVs are stored in
        // normalized image space (bottom-left from Vision), so flip v.
        let uvPx: [CGPoint] = model.uvs.map { uv in
            CGPoint(x: uv.x * CGFloat(refW), y: (1 - uv.y) * CGFloat(refH))
        }

        // Z-sort triangles back-to-front (painter's algorithm) using mean depth.
        let order = (0..<(model.triangles.count / 3)).sorted { a, b in
            let za = model.vertices[Int(model.triangles[3 * a])].z * pose.scale
            let zb = model.vertices[Int(model.triangles[3 * b])].z * pose.scale
            return za < zb
        }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        refPixels.withUnsafeBufferPointer { refBuf in
            for tri in order {
                let i0 = Int(model.triangles[3 * tri])
                let i1 = Int(model.triangles[3 * tri + 1])
                let i2 = Int(model.triangles[3 * tri + 2])
                rasterizeTriangle(p0: pts[i0], p1: pts[i1], p2: pts[i2],
                                  uv0: uvPx[i0], uv1: uvPx[i1], uv2: uvPx[i2],
                                  ref: refBuf, refW: refW, refH: refH,
                                  width: width, height: height, pixels: &pixels)
            }
        }

        guard let provider = CGDataProvider(data: Data(bytes: pixels, count: width * height * 4) as CFData),
              let out = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                bytesPerRow: width * 4, space: cs,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            return nil
        }
        return out
    }

    /// Barycentric triangle rasterizer with per-pixel UV interpolation +
    /// bilinear texture sampling, writing premultiplied RGBA into `pixels`.
    private static func rasterizeTriangle(p0: CGPoint, p1: CGPoint, p2: CGPoint,
                                          uv0: CGPoint, uv1: CGPoint, uv2: CGPoint,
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

                // Interpolate UV in reference pixel space, then bilinearly sample.
                let u = w0 * uv0.x + w1 * uv1.x + w2 * uv2.x
                let v = w0 * uv0.y + w1 * uv1.y + w2 * uv2.y
                let (r, g, b) = bilinear(ref: ref, refW: refW, refH: refH, u: u, v: v)

                let idx = (y * width + x) * 4
                pixels[idx]     = r
                pixels[idx + 1] = g
                pixels[idx + 2] = b
                pixels[idx + 3] = 255
            }
        }
    }

    /// Bilinear sample of the reference RGBA buffer at fractional (u,v) pixels.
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
