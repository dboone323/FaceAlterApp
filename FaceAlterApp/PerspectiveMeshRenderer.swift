import CoreGraphics
import CoreImage

/// Renders the `Face3DModel` mesh textured with the reference image, viewed
/// through a real perspective camera at the fitted pose. This is the 3D-filter
/// core: instead of a 2D TPS warp (which tears under pose), we draw the mesh
/// triangles back-to-front, sampling the reference texture at each vertex's UV.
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
                       size: CGSize) -> CGImage? {
        let width = max(1, Int(size.width))
        let height = max(1, Int(size.height))

        // Project all mesh vertices once.
        let pts = model.projectedPoints(pose: pose, size: size)
        guard pts.count == model.vertices.count, model.uvs.count == pts.count else { return nil }

        // Reference texture size for UV -> pixel sampling.
        let refW = CGFloat(reference.width)
        let refH = CGFloat(reference.height)

        // Sample reference colors at every vertex UV (Core Graphics is top-left).
        let refCI = CIImage(cgImage: reference)
        let ctx = FaceBlendRenderer.sharedCIContext
        var vertexColors: [SIMD4<UInt8>] = []
        vertexColors.reserveCapacity(pts.count)
        for uv in model.uvs {
            // UVs are in normalized image space (bottom-left from Vision). Convert
            // to top-left pixel coords for sampling the reference texture.
            let sx = uv.x * refW
            let syTop = (1 - uv.y) * refH
            var px = [UInt8](repeating: 0, count: 4)
            let r = CGRect(x: CGFloat(sx), y: CGFloat(syTop), width: 1, height: 1)
            ctx.render(refCI,
                       toBitmap: &px,
                       rowBytes: 4,
                       bounds: r,
                       format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
            vertexColors.append(SIMD4<UInt8>(px[0], px[1], px[2], 255))
        }

        // Z-sort triangles back-to-front (painter's algorithm) using mean depth.
        let order = (0..<(model.triangles.count / 3)).sorted { a, b in
            let ia = Int(model.triangles[3 * a])
            let ib = Int(model.triangles[3 * b])
            let za = model.vertices[ia].z * pose.scale
            let zb = model.vertices[ib].z * pose.scale
            return za < zb
        }

        // Rasterize into a plain RGBA buffer.
        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        for tri in order {
            let i0 = Int(model.triangles[3 * tri])
            let i1 = Int(model.triangles[3 * tri + 1])
            let i2 = Int(model.triangles[3 * tri + 2])
            rasterizeTriangle(p0: pts[i0], p1: pts[i1], p2: pts[i2],
                              c0: vertexColors[i0], c1: vertexColors[i1], c2: vertexColors[i2],
                              width: width, height: height, pixels: &pixels)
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

    /// Barycentric triangle rasterizer with per-vertex color interpolation,
    /// writing premultiplied RGBA into `pixels`.
    private static func rasterizeTriangle(p0: CGPoint, p1: CGPoint, p2: CGPoint,
                                          c0: SIMD4<UInt8>, c1: SIMD4<UInt8>, c2: SIMD4<UInt8>,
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

                let f0 = Float(w0)
                let f1 = Float(w1)
                let f2 = Float(w2)
                let r0 = Float(c0.x) * f0
                let r1 = Float(c1.x) * f1
                let r2v = Float(c2.x) * f2
                let g0 = Float(c0.y) * f0
                let g1 = Float(c1.y) * f1
                let g2 = Float(c2.y) * f2
                let b0 = Float(c0.z) * f0
                let b1 = Float(c1.z) * f1
                let b2 = Float(c2.z) * f2
                let r = r0 + r1 + r2v
                let g = g0 + g1 + g2
                let b = b0 + b1 + b2

                let idx = (y * width + x) * 4
                pixels[idx]     = UInt8(clamping: Int(r))
                pixels[idx + 1] = UInt8(clamping: Int(g))
                pixels[idx + 2] = UInt8(clamping: Int(b))
                pixels[idx + 3] = 255
            }
        }
    }
}
