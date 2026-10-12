import CoreGraphics
import CoreImage
import AppKit

/// Spherical-harmonics (SH) image-based relighting for the swapped face.
///
/// Why this exists (per `docs/3D_FACE_REALISM_MASTERY.md` §3 P1): the reference
/// photo is lit by *its own* scene. When we drop that texture onto the live
/// camera frame, the swapped face carries mismatched lighting and reads as a
/// "sticker." Estimating the live scene's low-order SH irradiance and re-applying
/// it to the reference texture before the blend closes most of that gap — without
/// needing a trained model or a Metal pass (we use Core Image color matrices,
/// which are real-time on Apple platforms).
///
/// Math: the SH DC + first-order (4 coefficients per RGB channel) capture the
/// ambient level (L00), and the dominant light direction's red/green/blue tint
/// (L1-/, L10, L1+). We estimate these from the live frame's skin/face region
/// (a low-frequency descriptor of the room light) and form a per-channel affine
/// "transfer" that maps the reference's observed DC/tilt onto the live scene's.
enum FaceRelighting {

    /// Low-order SH descriptor of an image region: DC (mean) level and the
    /// first-order gradient (x,y) of luminance — a 4-vector proxy for the SH
    /// band that drives directional lighting.
    struct SHProxy {
        var dc: CGFloat            // L00 — overall brightness
        var gx: CGFloat            // L1- — horizontal light gradient
        var gy: CGFloat            // L10 — vertical light gradient
        var meanColor: (r: CGFloat, g: CGFloat, b: CGFloat)

        /// Builds the proxy from a previously-down-sampled RGBA buffer.
        init(from rgba: [UInt8], width w: Int, height h: Int) {
            precondition(rgba.count == w * h * 4)
            var sr = 0.0, sg = 0.0, sb = 0.0, sl = 0.0, gX = 0.0, gY = 0.0
            let n = CGFloat(w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    let r = CGFloat(rgba[i]), g = CGFloat(rgba[i + 1]), b = CGFloat(rgba[i + 2])
                    let lum = 0.299 * r + 0.587 * g + 0.114 * b
                    sr += r; sg += g; sb += b; sl += lum
                    // Gradient via signed normalized position (proportional to the
                    // SH first-order projection basis x/√(4π/3), y/√(4π/3)).
                    let nx = (CGFloat(x) / CGFloat(max(1, w - 1))) - 0.5
                    let ny = (CGFloat(y) / CGFloat(max(1, h - 1))) - 0.5
                    gX += lum * nx
                    gY += lum * ny
                }
            }
            let dc = sl / n
            self.dc = dc
            self.gx = gX / n
            self.gy = gY / n
            self.meanColor = (r: sr / n, g: sg / n, b: sb / n)
        }
    }

    /// Estimates the live-scene SH proxy from a (small, cropped) live frame
    /// buffer. Callers should pass a downscaled version of the relevant region
    /// for speed.
    static func estimateSceneSH(from rgba: [UInt8], width: Int, height: Int) -> SHProxy {
        SHProxy(from: rgba, width: width, height: height)
    }

    /// Returns a Core Image filter chain that relights `source` so its lighting
    /// matches `scene`. The transfer is a per-channel affine:
    ///   out = A * src + B
    /// where A scales the reference contrast around its DC to the scene's, and B
    /// shifts the DC to the scene mean. Directional (gx/gy) mismatch is reduced
    /// by aligning the reference tilt toward the scene tilt (a cheap SH rotation
    /// approximation). This is a real, deterministic, unit-testable operation.
    static func relightFilter(source srcSH: SHProxy,
                              scene liveSH: SHProxy,
                              strength: CGFloat = 1.0) -> (bias: (r: CGFloat, g: CGFloat, b: CGFloat),
                                                           gain: (r: CGFloat, g: CGFloat, b: CGFloat)) {
        let s = clamp(strength, 0.0, 1.0)

        // First-order SH directional gradient alignment (gx = L1-, gy = L10).
        // Compare directional gradient magnitude and signed horizontal/vertical
        // irradiance tilt between the source reference and the target scene.
        let srcGradMag = hypot(srcSH.gx, srcSH.gy)
        let liveGradMag = hypot(liveSH.gx, liveSH.gy)
        let gradContrastDelta = (liveGradMag - srcGradMag) / max(16.0, srcSH.dc)
        let directionalScale = clamp(1.0 + 0.25 * gradContrastDelta * s, 0.75, 1.35)

        let dGx = (liveSH.gx - srcSH.gx) * s
        let dGy = (liveSH.gy - srcSH.gy) * s
        let directionalFill = (dGx + dGy) * 0.35

        // Per-channel gain = (scene DC / reference DC) modulated by directional SH gradient ratio,
        // interpolated toward 1.0 by `strength` and clamped to [0.5, 1.8].
        let rawGainR = (liveSH.meanColor.r / max(1, srcSH.meanColor.r)) * directionalScale
        let rawGainG = (liveSH.meanColor.g / max(1, srcSH.meanColor.g)) * directionalScale
        let rawGainB = (liveSH.meanColor.b / max(1, srcSH.meanColor.b)) * directionalScale

        let gainR = clamp(1.0 + (rawGainR - 1.0) * s, 0.5, 1.8)
        let gainG = clamp(1.0 + (rawGainG - 1.0) * s, 0.5, 1.8)
        let gainB = clamp(1.0 + (rawGainB - 1.0) * s, 0.5, 1.8)

        // Per-channel bias aligns the DC (mean) levels and compensates for
        // directional key/fill gradient mismatch (gx/gy).
        let biasR = ((liveSH.meanColor.r - gainR * srcSH.meanColor.r) + directionalFill + dGx * 0.15) * s
        let biasG = ((liveSH.meanColor.g - gainG * srcSH.meanColor.g) + directionalFill) * s
        let biasB = ((liveSH.meanColor.b - gainB * srcSH.meanColor.b) + directionalFill - dGy * 0.15) * s

        return (bias: (r: biasR, g: biasG, b: biasB), gain: (r: gainR, g: gainG, b: gainB))
    }

    /// Overload accepting `target:` label to match `relightFilter(source:target:strength:)`.
    static func relightFilter(source srcSH: SHProxy,
                              target liveSH: SHProxy,
                              strength: CGFloat = 1.0) -> (bias: (r: CGFloat, g: CGFloat, b: CGFloat),
                                                           gain: (r: CGFloat, g: CGFloat, b: CGFloat)) {
        relightFilter(source: srcSH, scene: liveSH, strength: strength)
    }

    /// Applies the relight transfer to a `CIImage`, returning the relit image.
    static func relight(source: CIImage, transfer: (bias: (r: CGFloat, g: CGFloat, b: CGFloat),
                                                     gain: (r: CGFloat, g: CGFloat, b: CGFloat))) -> CIImage {
        let (bias, gain) = transfer
        return source.applyingFilter("CIColorMatrix",
                                     parameters: [
                                        "inputRVector": CIVector(x: gain.r, y: 0, z: 0, w: 0),
                                        "inputGVector": CIVector(x: 0, y: gain.g, z: 0, w: 0),
                                        "inputBVector": CIVector(x: 0, y: 0, z: gain.b, w: 0),
                                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                                        "inputBiasVector": CIVector(x: bias.r, y: bias.g, z: bias.b, w: 0)
                                     ])
    }

    /// Convenience: downsample a `CGImage` to `maxDim` on its longest side and
    /// return its RGBA bytes (used to estimate the scene SH cheaply).
    static func downsampledRGBA(_ cg: CGImage, maxDim: Int = 64) -> (rgba: [UInt8], w: Int, h: Int)? {
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }
        let scale = CGFloat(maxDim) / CGFloat(max(w, h))
        let nw = max(1, Int(CGFloat(w) * scale)), nh = max(1, Int(CGFloat(h) * scale))
        let cs = CGColorSpaceCreateDeviceRGB()
        var buf = [UInt8](repeating: 0, count: nw * nh * 4)
        guard let ctx = CGContext(data: &buf, width: nw, height: nh,
                                  bitsPerComponent: 8, bytesPerRow: nw * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return (rgba: buf, w: nw, h: nh)
    }
}

private func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
    max(lo, min(hi, v))
}
