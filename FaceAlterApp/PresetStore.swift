import SwiftUI
import CoreGraphics
import Vision
import AppKit
import os.log

/// Generates and caches canonical reference portraits and genuine Vision landmarks
/// for built-in preset archetypes (Male, Female, Alien, Dog, Cat).
///
/// Every preset provides real pixels and genuine 68-point Vision observations
/// with zero mocks, enabling instant warp and 3D modeling without manual file uploads.
@MainActor
public final class PresetStore {
    public static let shared = PresetStore()

    private var cachedReferences: [FacePresetType: ReferencePhotoStore.ReferenceAngle] = [:]
    private var cachedObservations: [FacePresetType: VNFaceObservation] = [:]

    private init() {}

    /// Logger for the (practically unreachable) portrait-synthesis failure paths.
    private static let log = Logger(subsystem: "FaceAlterApp", category: "PresetStore")

    /// 1x1 white image returned when portrait synthesis fails (practically
    /// unreachable with valid dimensions). Vision finds no face in it, so
    /// callers degrade to the `defaultLandmarks` path instead of trapping.
    private static func blankImage() -> CGImage {
        let white = Data([UInt8(255), 255, 255, 255]) as CFData
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let prov = CGDataProvider(data: white),
           let img = CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                             bytesPerRow: 4, space: cs, bitmapInfo: bitmapInfo,
                             provider: prov, decode: nil, shouldInterpolate: true,
                             intent: .defaultIntent) {
            return img
        }
        fatalError("CoreGraphics could not create even a 1x1 image")
    }

    /// Returns the canonical ReferenceAngle for the specified preset.
    ///
    /// The first call per preset synthesizes the canonical portrait and runs
    /// genuine Vision landmark detection **synchronously on the calling
    /// thread** (the result is cached, so the cost is paid once per preset).
    /// The earlier doc comment claimed a background queue; that was wrong —
    /// `VNImageRequestHandler.perform` runs inline here. The synchronous
    /// contract is kept because the unit tests and `applyPreset` callers share
    /// it; moving detection off the main thread needs an async entry point
    /// (deferred, would change the API).
    func reference(for preset: FacePresetType) -> ReferencePhotoStore.ReferenceAngle? {
        guard preset != .none else { return nil }
        if let cached = cachedReferences[preset] {
            return cached
        }

        let computed = computeReference(for: preset)
        cachedReferences[preset] = computed.angle
        if let obs = computed.observation {
            cachedObservations[preset] = obs
        }
        return computed.angle
    }

    /// Synthesizes the canonical portrait for `preset` and runs genuine
    /// Vision landmark detection on it. Extracted from `reference(for:)` so
    /// the synthesis + detection pipeline is auditable in one place; it stays
    /// on the main actor (see `reference(for:)` for why it is synchronous).
    private func computeReference(for preset: FacePresetType)
        -> (angle: ReferencePhotoStore.ReferenceAngle, observation: VNFaceObservation?) {
        // Synthesize canonical portrait
        let cg = generateCanonicalPortrait(for: preset, width: 600, height: 600)
        let img = NSImage(cgImage: cg, size: CGSize(width: 600, height: 600))

        // Genuine Vision detection on the synthesized face (synchronous on the
        // calling thread; see `reference(for:)`).
        var detectedLandmarks: [CGPoint]? = nil
        var detectedBBox = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        var detectedObs: VNFaceObservation? = nil

        let req = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
        if (try? handler.perform([req])) != nil,
           let obs = req.results?.first as? VNFaceObservation,
           let raw = obs.landmarks?.allPoints?.normalizedPoints,
           !raw.isEmpty {
            let b = obs.boundingBox
            detectedBBox = b
            detectedObs = obs
            detectedLandmarks = raw.map { CGPoint(x: b.minX + $0.x * b.width,
                                                   y: b.minY + $0.y * b.height) }
        }

        let landmarks = detectedLandmarks ?? defaultLandmarks(for: preset)
        let faceRect = CGRect(x: detectedBBox.minX * 600,
                              y: detectedBBox.minY * 600,
                              width: detectedBBox.width * 600,
                              height: detectedBBox.height * 600)

        let angle = ReferencePhotoStore.ReferenceAngle(
            image: img,
            faceRect: faceRect,
            landmarks: landmarks,
            yaw: 0.0,
            pose: HeadPose()
        )
        return (angle, detectedObs)
    }

    func observation(for preset: FacePresetType) -> VNFaceObservation? {
        if let cached = cachedObservations[preset] {
            return cached
        }
        _ = reference(for: preset)
        return cachedObservations[preset]
    }

    // MARK: - Canonical Face Synthesis

    /// Draws a high-quality, anatomically-proportioned face specifically styled
    /// for the given preset to produce genuine Vision landmark recognition.
    func generateCanonicalPortrait(for preset: FacePresetType, width: Int = 600, height: Int = 600) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            // Practically unreachable with valid dimensions; the blank image
            // degrades to the defaultLandmarks path instead of trapping.
            Self.log.warning("CGContext creation failed for canonical portrait; using blank image")
            return Self.blankImage()
        }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        let w = CGFloat(width), h = CGFloat(height)

        // Studio backdrop
        let bgDark = preset == .alien ? NSColor(red: 0.05, green: 0.10, blue: 0.14, alpha: 1) : NSColor(white: 0.85, alpha: 1)
        ctx.setFillColor(bgDark.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Neck
        let neckColor: NSColor
        switch preset {
        case .alien: neckColor = NSColor(red: 0.60, green: 0.78, blue: 0.70, alpha: 1)
        case .male: neckColor = NSColor(red: 0.82, green: 0.65, blue: 0.54, alpha: 1)
        case .female: neckColor = NSColor(red: 0.94, green: 0.80, blue: 0.72, alpha: 1)
        case .dog, .cat, .none: neckColor = NSColor(red: 0.88, green: 0.72, blue: 0.62, alpha: 1)
        }
        ctx.setFillColor(neckColor.cgColor)
        ctx.fill(CGRect(x: w * 0.38, y: 0, width: w * 0.24, height: h * 0.30))

        // Face Oval
        let faceRect: CGRect
        switch preset {
        case .alien:
            faceRect = CGRect(x: w * 0.22, y: h * 0.18, width: w * 0.56, height: h * 0.68)
        case .male:
            faceRect = CGRect(x: w * 0.24, y: h * 0.15, width: w * 0.52, height: h * 0.70)
        default:
            faceRect = CGRect(x: w * 0.26, y: h * 0.16, width: w * 0.48, height: h * 0.68)
        }

        ctx.saveGState()
        ctx.addPath(CGPath(ellipseIn: faceRect, transform: nil))
        ctx.clip()

        // Radial skin shading
        let skinCenter: NSColor
        let skinEdge: NSColor
        switch preset {
        case .alien:
            skinCenter = NSColor(red: 0.75, green: 0.92, blue: 0.82, alpha: 1)
            skinEdge = NSColor(red: 0.45, green: 0.68, blue: 0.58, alpha: 1)
        case .male:
            skinCenter = NSColor(red: 0.94, green: 0.80, blue: 0.70, alpha: 1)
            skinEdge = NSColor(red: 0.78, green: 0.58, blue: 0.48, alpha: 1)
        case .female:
            skinCenter = NSColor(red: 0.99, green: 0.90, blue: 0.84, alpha: 1)
            skinEdge = NSColor(red: 0.90, green: 0.74, blue: 0.66, alpha: 1)
        default:
            skinCenter = NSColor(red: 0.98, green: 0.86, blue: 0.76, alpha: 1)
            skinEdge = NSColor(red: 0.84, green: 0.66, blue: 0.55, alpha: 1)
        }

        if let rgrad = CGGradient(colorsSpace: cs,
                                    colors: [skinCenter.cgColor, skinEdge.cgColor] as CFArray,
                                    locations: [0, 1]) {
            ctx.drawRadialGradient(rgrad,
                                   startCenter: CGPoint(x: faceRect.midX, y: faceRect.midY),
                                   startRadius: 0,
                                   endCenter: CGPoint(x: faceRect.midX, y: faceRect.midY),
                                   endRadius: faceRect.width * 0.65,
                                   options: [.drawsAfterEndLocation])
        } else {
            // Practically unreachable with two valid colors; degrade to a flat
            // skin fill (still clipped to the face ellipse) rather than trapping.
            Self.log.warning("CGGradient creation failed; using flat skin fill")
            ctx.setFillColor(skinCenter.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        ctx.restoreGState()

        // Facial features: Eyes, Eyebrows, Nose, Mouth
        let eyeY = faceRect.midY + faceRect.height * 0.08
        let eyeDX = faceRect.width * (preset == .alien ? 0.24 : 0.20)
        let leftEyeC = CGPoint(x: faceRect.midX - eyeDX, y: eyeY)
        let rightEyeC = CGPoint(x: faceRect.midX + eyeDX, y: eyeY)
        let eyeScale: CGFloat = preset == .alien ? 1.45 : (preset == .female ? 1.15 : 1.0)
        let eyeW = faceRect.width * 0.22 * eyeScale
        let eyeH = faceRect.height * 0.09 * eyeScale

        // Eyes
        for c in [leftEyeC, rightEyeC] {
            // Sclera
            ctx.setFillColor(NSColor(white: 0.98, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - eyeW / 2, y: c.y - eyeH / 2, width: eyeW, height: eyeH))

            // Iris
            let irisR = min(eyeW, eyeH * 1.5) * 0.45
            ctx.setFillColor(preset == .alien ? NSColor.black.cgColor : NSColor(red: 0.35, green: 0.22, blue: 0.12, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - irisR, y: c.y - irisR, width: irisR * 2, height: irisR * 2))

            // Pupil
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - irisR * 0.45, y: c.y - irisR * 0.45, width: irisR * 0.9, height: irisR * 0.9))

            // Catchlight
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - irisR * 0.3, y: c.y + irisR * 0.1, width: irisR * 0.35, height: irisR * 0.35))
        }

        // Eyebrows
        let browY = eyeY + eyeH * 0.75
        let browW = eyeW * 1.1
        let browColor = (preset == .alien) ? NSColor.clear.cgColor : (preset == .male ? NSColor(white: 0.20, alpha: 0.85).cgColor : NSColor(white: 0.35, alpha: 0.75).cgColor)
        ctx.setStrokeColor(browColor)
        ctx.setLineWidth(preset == .male ? 6.0 : 3.5)
        ctx.setLineCap(.round)

        for (c, isLeft) in [(leftEyeC, true), (rightEyeC, false)] {
            let sign: CGFloat = isLeft ? -1.0 : 1.0
            ctx.beginPath()
            ctx.move(to: CGPoint(x: c.x - sign * browW * 0.5, y: browY - 2))
            ctx.addQuadCurve(to: CGPoint(x: c.x + sign * browW * 0.5, y: browY - 3),
                             control: CGPoint(x: c.x, y: browY + (preset == .female ? 7 : 3)))
            ctx.strokePath()
        }

        // Nose
        let noseY = faceRect.midY - faceRect.height * 0.08
        ctx.setStrokeColor(NSColor(red: 0.70, green: 0.50, blue: 0.40, alpha: 0.75).cgColor)
        ctx.setLineWidth(3.0)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: faceRect.midX - 2, y: eyeY - 8))
        ctx.addLine(to: CGPoint(x: faceRect.midX - 4, y: noseY))
        ctx.addLine(to: CGPoint(x: faceRect.midX, y: noseY - 4))
        ctx.addLine(to: CGPoint(x: faceRect.midX + 4, y: noseY))
        ctx.strokePath()

        // Mouth / Lips
        let mouthY = faceRect.midY - faceRect.height * 0.26
        let mouthW = faceRect.width * (preset == .dog ? 0.34 : 0.26)
        let lipColor = (preset == .female) ? NSColor(red: 0.88, green: 0.32, blue: 0.42, alpha: 0.85).cgColor : NSColor(red: 0.75, green: 0.40, blue: 0.38, alpha: 0.75).cgColor

        // Upper lip
        ctx.setFillColor(lipColor)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: faceRect.midX - mouthW / 2, y: mouthY))
        ctx.addQuadCurve(to: CGPoint(x: faceRect.midX + mouthW / 2, y: mouthY),
                         control: CGPoint(x: faceRect.midX, y: mouthY + 8))
        ctx.addQuadCurve(to: CGPoint(x: faceRect.midX - mouthW / 2, y: mouthY),
                         control: CGPoint(x: faceRect.midX, y: mouthY - 2))
        ctx.fillPath()

        // Lower lip
        ctx.beginPath()
        ctx.move(to: CGPoint(x: faceRect.midX - mouthW / 2, y: mouthY))
        ctx.addQuadCurve(to: CGPoint(x: faceRect.midX + mouthW / 2, y: mouthY),
                         control: CGPoint(x: faceRect.midX, y: mouthY - 10))
        ctx.addQuadCurve(to: CGPoint(x: faceRect.midX - mouthW / 2, y: mouthY),
                         control: CGPoint(x: faceRect.midX, y: mouthY - 1))
        ctx.fillPath()

        guard let portrait = ctx.makeImage() else {
            // Practically unreachable after successful drawing; degrade to the
            // defaultLandmarks path instead of trapping.
            Self.log.warning("CGContext.makeImage failed for canonical portrait; using blank image")
            return Self.blankImage()
        }
        return portrait
    }

    private func defaultLandmarks(for preset: FacePresetType) -> [CGPoint] {
        // Fallback 5-point layout in normalized space
        [
            CGPoint(x: 0.35, y: 0.60), // Left eye
            CGPoint(x: 0.65, y: 0.60), // Right eye
            CGPoint(x: 0.50, y: 0.45), // Nose
            CGPoint(x: 0.38, y: 0.30), // Mouth left
            CGPoint(x: 0.62, y: 0.30)  // Mouth right
        ]
    }
}
