import SwiftUI
import CoreGraphics
import Vision

/// Procedural AR feature renderer for Snapchat-style accessories (ears, snouts, whiskers, eyes, tongues).
/// Anchors elements directly to tracked facial landmarks.
public enum ARFeatureRenderer {

    /// Draws AR accessories for the active preset directly onto a CGContext.
    /// - Parameters:
    ///   - ctx: Destination graphics context.
    ///   - size: Canvas size in pixels.
    ///   - points: Full-image normalized landmark points (bottom-left origin).
    ///   - observation: Active Vision face observation.
    ///   - preset: The active preset archetype.
    ///   - mouthOpen: Whether the user's mouth is open (triggers tongue for Dog).
    public static func drawFeatures(
        in ctx: CGContext,
        size: CGSize,
        points: [CGPoint],
        observation: VNFaceObservation?,
        preset: FacePresetType,
        mouthOpen: Bool
    ) {
        guard preset != .none, !points.isEmpty else { return }
        let w = size.width
        let h = size.height
        guard w > 0, h > 0 else { return }

        // Convert normalized bottom-left point to canvas coordinates (CoreGraphics bottom-left)
        func pt(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x * w, y: p.y * h)
        }

        let bbox = observation?.boundingBox ?? CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        let headTop = pt(CGPoint(x: bbox.midX, y: bbox.maxY))
        let faceW = bbox.width * w
        let faceH = bbox.height * h

        ctx.saveGState()

        switch preset {
        case .dog:
            drawDogFeatures(in: ctx, size: size, points: points, headTop: headTop, faceW: faceW, faceH: faceH, mouthOpen: mouthOpen, pt: pt)

        case .cat:
            drawCatFeatures(in: ctx, size: size, points: points, headTop: headTop, faceW: faceW, faceH: faceH, pt: pt)

        case .alien:
            drawAlienFeatures(in: ctx, size: size, points: points, faceW: faceW, faceH: faceH, pt: pt)

        case .male, .female, .none:
            break
        }

        ctx.restoreGState()
    }

    // MARK: - Dog / Puppy Filter

    private static func drawDogFeatures(
        in ctx: CGContext,
        size: CGSize,
        points: [CGPoint],
        headTop: CGPoint,
        faceW: CGFloat,
        faceH: CGFloat,
        mouthOpen: Bool,
        pt: (CGPoint) -> CGPoint
    ) {
        let earW = faceW * 0.38
        let earH = faceH * 0.55

        // Left floppy ear (anchored top-left)
        let leftEarOrigin = CGPoint(x: headTop.x - faceW * 0.50, y: headTop.y - earH * 0.30)
        drawFloppyEar(in: ctx, at: leftEarOrigin, width: earW, height: earH, isLeft: true)

        // Right floppy ear (anchored top-right)
        let rightEarOrigin = CGPoint(x: headTop.x + faceW * 0.50, y: headTop.y - earH * 0.30)
        drawFloppyEar(in: ctx, at: rightEarOrigin, width: earW, height: earH, isLeft: false)

        // Dog nose (anchored at nose tip: landmark 30/33 or nose centroid)
        let nosePoint: CGPoint
        if points.count >= 34 {
            nosePoint = pt(points[33]) // center nose tip
        } else {
            nosePoint = CGPoint(x: headTop.x, y: headTop.y - faceH * 0.55)
        }

        let noseW = faceW * 0.28
        let noseH = faceH * 0.18
        let noseRect = CGRect(x: nosePoint.x - noseW / 2, y: nosePoint.y - noseH / 2, width: noseW, height: noseH)

        // Shiny black dog nose pad
        ctx.setFillColor(CGColor(red: 0.12, green: 0.09, blue: 0.08, alpha: 0.95))
        let nosePath = CGMutablePath()
        nosePath.addRoundedRect(in: noseRect, cornerWidth: noseW * 0.35, cornerHeight: noseH * 0.35)
        ctx.addPath(nosePath)
        ctx.fillPath()

        // White specular highlight
        ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.6))
        ctx.fillEllipse(in: CGRect(x: noseRect.midX - noseW * 0.2, y: noseRect.midY + noseH * 0.05, width: noseW * 0.35, height: noseH * 0.22))

        // Nostril indentations
        ctx.setFillColor(CGColor(red: 0.05, green: 0.03, blue: 0.02, alpha: 0.8))
        ctx.fillEllipse(in: CGRect(x: noseRect.minX + noseW * 0.15, y: noseRect.minY + noseH * 0.2, width: noseW * 0.18, height: noseH * 0.25))
        ctx.fillEllipse(in: CGRect(x: noseRect.maxX - noseW * 0.33, y: noseRect.minY + noseH * 0.2, width: noseW * 0.18, height: noseH * 0.25))

        // Animated puppy tongue when mouth is open
        if mouthOpen, points.count >= 58 {
            let mouthBottom = pt(points[57]) // bottom lip center
            let tongueW = faceW * 0.22
            let tongueH = faceH * 0.32
            let tongueRect = CGRect(x: mouthBottom.x - tongueW / 2, y: mouthBottom.y - tongueH * 0.9, width: tongueW, height: tongueH)

            // Pink tongue body
            ctx.setFillColor(CGColor(red: 1.0, green: 0.42, blue: 0.56, alpha: 0.96))
            let tonguePath = CGMutablePath()
            tonguePath.addRoundedRect(in: tongueRect, cornerWidth: tongueW * 0.45, cornerHeight: tongueH * 0.3)
            ctx.addPath(tonguePath)
            ctx.fillPath()

            // Tongue central groove line
            ctx.setStrokeColor(CGColor(red: 0.85, green: 0.25, blue: 0.40, alpha: 0.7))
            ctx.setLineWidth(2.5)
            ctx.move(to: CGPoint(x: tongueRect.midX, y: tongueRect.maxY - 2))
            ctx.addLine(to: CGPoint(x: tongueRect.midX, y: tongueRect.minY + tongueH * 0.25))
            ctx.strokePath()
        }
    }

    private static func drawFloppyEar(in ctx: CGContext, at origin: CGPoint, width: CGFloat, height: CGFloat, isLeft: Bool) {
        ctx.saveGState()

        // Outer brown ear
        let earPath = CGMutablePath()
        let sign: CGFloat = isLeft ? -1.0 : 1.0
        earPath.move(to: origin)
        earPath.addCurve(
            to: CGPoint(x: origin.x + sign * width * 0.7, y: origin.y - height),
            control1: CGPoint(x: origin.x + sign * width * 1.1, y: origin.y - height * 0.3),
            control2: CGPoint(x: origin.x + sign * width * 0.9, y: origin.y - height * 0.8)
        )
        earPath.addCurve(
            to: CGPoint(x: origin.x - sign * width * 0.1, y: origin.y - height * 0.2),
            control1: CGPoint(x: origin.x + sign * width * 0.3, y: origin.y - height * 0.9),
            control2: CGPoint(x: origin.x, y: origin.y - height * 0.5)
        )
        earPath.closeSubpath()

        ctx.setFillColor(CGColor(red: 0.62, green: 0.38, blue: 0.22, alpha: 0.95))
        ctx.addPath(earPath)
        ctx.fillPath()

        // Inner darker ear flap
        ctx.setFillColor(CGColor(red: 0.48, green: 0.26, blue: 0.14, alpha: 0.85))
        let innerRect = CGRect(x: isLeft ? origin.x - width * 0.5 : origin.x,
                               y: origin.y - height * 0.8,
                               width: width * 0.45,
                               height: height * 0.6)
        ctx.fillEllipse(in: innerRect)

        ctx.restoreGState()
    }

    // MARK: - Cat / Kitty Filter

    private static func drawCatFeatures(
        in ctx: CGContext,
        size: CGSize,
        points: [CGPoint],
        headTop: CGPoint,
        faceW: CGFloat,
        faceH: CGFloat,
        pt: (CGPoint) -> CGPoint
    ) {
        let earW = faceW * 0.36
        let earH = faceH * 0.42

        // Left pointed cat ear
        let leftEarBase = CGPoint(x: headTop.x - faceW * 0.38, y: headTop.y - earH * 0.1)
        drawCatEar(in: ctx, base: leftEarBase, width: earW, height: earH, tilt: -0.22)

        // Right pointed cat ear
        let rightEarBase = CGPoint(x: headTop.x + faceW * 0.38, y: headTop.y - earH * 0.1)
        drawCatEar(in: ctx, base: rightEarBase, width: earW, height: earH, tilt: 0.22)

        // Small pink cat nose (landmark 33 or nose tip)
        let nosePoint: CGPoint
        if points.count >= 34 {
            nosePoint = pt(points[33])
        } else {
            nosePoint = CGPoint(x: headTop.x, y: headTop.y - faceH * 0.55)
        }

        let catNoseW = faceW * 0.14
        let catNoseH = faceH * 0.10

        // Inverted pink triangle cat nose
        let nosePath = CGMutablePath()
        nosePath.move(to: CGPoint(x: nosePoint.x - catNoseW / 2, y: nosePoint.y + catNoseH / 2))
        nosePath.addLine(to: CGPoint(x: nosePoint.x + catNoseW / 2, y: nosePoint.y + catNoseH / 2))
        nosePath.addLine(to: CGPoint(x: nosePoint.x, y: nosePoint.y - catNoseH / 2))
        nosePath.closeSubpath()

        ctx.setFillColor(CGColor(red: 1.0, green: 0.55, blue: 0.68, alpha: 0.95))
        ctx.addPath(nosePath)
        ctx.fillPath()

        // Whisker lines extending from cheeks
        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.85))
        ctx.setLineWidth(2.0)

        // Left whiskers
        let leftCheek = CGPoint(x: nosePoint.x - catNoseW * 0.9, y: nosePoint.y)
        let whiskerLen = faceW * 0.42
        for angle in [-0.18, 0.0, 0.18] {
            ctx.move(to: leftCheek)
            ctx.addLine(to: CGPoint(x: leftCheek.x - whiskerLen * cos(angle),
                                   y: leftCheek.y + whiskerLen * sin(angle)))
            ctx.strokePath()
        }

        // Right whiskers
        let rightCheek = CGPoint(x: nosePoint.x + catNoseW * 0.9, y: nosePoint.y)
        for angle in [-0.18, 0.0, 0.18] {
            ctx.move(to: rightCheek)
            ctx.addLine(to: CGPoint(x: rightCheek.x + whiskerLen * cos(angle),
                                   y: rightCheek.y + whiskerLen * sin(angle)))
            ctx.strokePath()
        }
    }

    private static func drawCatEar(in ctx: CGContext, base: CGPoint, width: CGFloat, height: CGFloat, tilt: CGFloat) {
        ctx.saveGState()

        // Outer white/cream pointed ear
        let outerPath = CGMutablePath()
        outerPath.move(to: CGPoint(x: base.x - width / 2, y: base.y))
        outerPath.addLine(to: CGPoint(x: base.x + tilt * width, y: base.y + height))
        outerPath.addLine(to: CGPoint(x: base.x + width / 2, y: base.y))
        outerPath.closeSubpath()

        ctx.setFillColor(CGColor(red: 0.96, green: 0.94, blue: 0.92, alpha: 0.96))
        ctx.addPath(outerPath)
        ctx.fillPath()

        // Inner pink ear triangle
        let innerPath = CGMutablePath()
        innerPath.move(to: CGPoint(x: base.x - width * 0.32, y: base.y + height * 0.08))
        innerPath.addLine(to: CGPoint(x: base.x + tilt * width * 0.8, y: base.y + height * 0.82))
        innerPath.addLine(to: CGPoint(x: base.x + width * 0.32, y: base.y + height * 0.08))
        innerPath.closeSubpath()

        ctx.setFillColor(CGColor(red: 1.0, green: 0.60, blue: 0.72, alpha: 0.90))
        ctx.addPath(innerPath)
        ctx.fillPath()

        ctx.restoreGState()
    }

    // MARK: - Alien Filter

    private static func drawAlienFeatures(
        in ctx: CGContext,
        size: CGSize,
        points: [CGPoint],
        faceW: CGFloat,
        faceH: CGFloat,
        pt: (CGPoint) -> CGPoint
    ) {
        guard points.count >= 2 else { return }

        let leftEyeCenter: CGPoint
        let rightEyeCenter: CGPoint

        if points.count >= 48 {
            let leftEyePts = points[36..<42].map { pt($0) }
            let rightEyePts = points[42..<48].map { pt($0) }
            leftEyeCenter = CGPoint(x: leftEyePts.map { $0.x }.reduce(0, +) / CGFloat(leftEyePts.count),
                                    y: leftEyePts.map { $0.y }.reduce(0, +) / CGFloat(leftEyePts.count))
            rightEyeCenter = CGPoint(x: rightEyePts.map { $0.x }.reduce(0, +) / CGFloat(rightEyePts.count),
                                     y: rightEyePts.map { $0.y }.reduce(0, +) / CGFloat(rightEyePts.count))
        } else {
            leftEyeCenter = pt(points[0])
            rightEyeCenter = pt(points[1])
        }

        func drawAlienEye(center: CGPoint) {
            let eyeW = faceW * 0.28
            let eyeH = faceH * 0.18
            let eyeRect = CGRect(x: center.x - eyeW / 2, y: center.y - eyeH / 2, width: eyeW, height: eyeH)

            // Deep glossy black almond iris
            ctx.saveGState()
            ctx.setFillColor(CGColor(red: 0.04, green: 0.06, blue: 0.08, alpha: 0.94))
            ctx.fillEllipse(in: eyeRect)

            // Iridescent cyan sheen
            ctx.setStrokeColor(CGColor(red: 0.2, green: 0.95, blue: 0.85, alpha: 0.6))
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: eyeRect.insetBy(dx: 2, dy: 2))

            // White specular highlight
            ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.85))
            ctx.fillEllipse(in: CGRect(x: eyeRect.midX - eyeW * 0.22, y: eyeRect.midY + eyeH * 0.12, width: eyeW * 0.25, height: eyeH * 0.25))
            ctx.restoreGState()
        }

        drawAlienEye(center: leftEyeCenter)
        drawAlienEye(center: rightEyeCenter)
    }
}
