import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

@MainActor
enum FaceWarpCompositor {
    static func composeBlendedImage(referencePhotoStore: ReferencePhotoStore,
                                    landmarkDetector: FaceLandmarkDetector,
                                    settings: FaceBlendSettings,
                                    filter: FilterType = .none) async -> NSImage? {
        // 1. Dynamic profile matching
        let liveYaw = landmarkDetector.currentYaw
        referencePhotoStore.updateActiveReference(forLiveYaw: liveYaw)
        let liveYawCG = CGFloat(liveYaw)

        guard let referenceImage = referencePhotoStore.image else { return nil }
        let liveImage = frameImage(from: landmarkDetector.lastSampleBuffer) ?? referenceImage
        let liveFaceRect = landmarkDetector.currentObservation?.boundingBox ?? referencePhotoStore.faceRect ?? CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

        let liveRect = CGRect(x: liveFaceRect.origin.x,
                              y: 1.0 - liveFaceRect.origin.y - liveFaceRect.height,
                              width: liveFaceRect.width,
                              height: liveFaceRect.height)

        let xPad: CGFloat = 0.08
        let yPad: CGFloat = 0.12
        let paddedRect = liveRect.insetBy(dx: -xPad, dy: -yPad)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))

        let width = liveImage.size.width
        let height = liveImage.size.height
        let cropRect = CGRect(
            x: paddedRect.origin.x * width,
            y: paddedRect.origin.y * height,
            width: paddedRect.width * width,
            height: paddedRect.height * height
        )

        let liveFaceImage = crop(image: liveImage, to: cropRect)

        // 2. Out-of-Bounds fade calculation
        let activeRefYaw = CGFloat(referencePhotoStore.references.first { $0.image == referenceImage }?.yaw ?? 0.0)
        let yawDiff = abs(liveYawCG - activeRefYaw)
        var fadeStrength: CGFloat = 1.0
        if yawDiff > 0.35 {
            let overflow = yawDiff - 0.35
            fadeStrength = max(0.0, 1.0 - (overflow / 0.15))
        }
        if abs(liveYawCG) > 0.55 {
            let overflow = abs(liveYawCG) - 0.55
            fadeStrength = min(fadeStrength, max(0.0, 1.0 - (overflow / 0.15)))
        }

        let refLandmarks = referencePhotoStore.landmarks
        let liveLandmarks = landmarkDetector.landmarkPoints ?? refLandmarks

        guard let refLandmarks = refLandmarks,
              let liveLandmarks = liveLandmarks,
              refLandmarks.count == liveLandmarks.count,
              refLandmarks.count >= 3 else {
            return liveFaceImage
        }

        // 3. Mouth open cavity detection and drawing
        let mapPoint = { (p: CGPoint) -> CGPoint in
            CGPoint(
                x: p.x * width - cropRect.origin.x,
                y: (1.0 - p.y) * height - cropRect.origin.y
            )
        }

        var isMouthOpen = false
        var mappedLips: [CGPoint]? = nil
        if let innerLips = landmarkDetector.currentObservation?.landmarks?.innerLips?.normalizedPoints,
           innerLips.count >= 6 {
            let topY = (innerLips[0].y + innerLips[1].y + innerLips[2].y) / 3
            let bottomY = (innerLips[3].y + innerLips[4].y + innerLips[5].y) / 3
            if abs(topY - bottomY) > 0.022 {
                isMouthOpen = true
                mappedLips = innerLips.map { mapPoint($0) }
            }
        }

        var baseFaceImage = liveFaceImage
        if isMouthOpen, let mappedLips = mappedLips {
            let target = NSImage(size: liveFaceImage.size)
            target.lockFocus()
            liveFaceImage.draw(in: CGRect(origin: .zero, size: liveFaceImage.size))
            if let context = NSGraphicsContext.current?.cgContext {
                context.setFillColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 0.95)
                let path = CGMutablePath()
                path.move(to: mappedLips[0])
                for pt in mappedLips.dropFirst() {
                    path.addLine(to: pt)
                }
                path.closeSubpath()
                context.addPath(path)
                context.fillPath()
            }
            target.unlockFocus()
            baseFaceImage = target
        }

        // Phase 2: Expression & Eye Reenactment - Vertical eye scaling to reflect live eye blinks
        var adjustedLiveLandmarks = liveLandmarks
        if let leftEye = landmarkDetector.currentObservation?.landmarks?.leftEye?.normalizedPoints,
           let rightEye = landmarkDetector.currentObservation?.landmarks?.rightEye?.normalizedPoints,
           leftEye.count >= 6, rightEye.count >= 6 {
            
            // Calculate eye openness ratios
            let leftEyeHeight = abs(leftEye[1].y - leftEye[5].y + leftEye[2].y - leftEye[4].y) / 2.0
            let leftEyeWidth = max(0.01, abs(leftEye[0].x - leftEye[3].x))
            let liveLeftRatio = leftEyeHeight / leftEyeWidth
            
            let rightEyeHeight = abs(rightEye[1].y - rightEye[5].y + rightEye[2].y - rightEye[4].y) / 2.0
            let rightEyeWidth = max(0.01, abs(rightEye[0].x - rightEye[3].x))
            let liveRightRatio = rightEyeHeight / rightEyeWidth
            
            // If live eyes are blinking or significantly narrowed (< 0.25 openness ratio), scale upper/lower points vertically
            if liveLeftRatio < 0.25 || liveRightRatio < 0.25 {
                let blinkScale: CGFloat = max(0.1, min(1.0, CGFloat((liveLeftRatio + liveRightRatio) / 0.5)))
                for i in 0..<adjustedLiveLandmarks.count {
                    let pt = adjustedLiveLandmarks[i]
                    // Left eye region check
                    if pt.x >= leftEye[0].x - 0.05 && pt.x <= leftEye[3].x + 0.05 && abs(pt.y - leftEye[0].y) < 0.08 {
                        let midY = (leftEye[0].y + leftEye[3].y) / 2.0
                        adjustedLiveLandmarks[i].y = midY + (pt.y - midY) * blinkScale
                    }
                    // Right eye region check
                    else if pt.x >= rightEye[0].x - 0.05 && pt.x <= rightEye[3].x + 0.05 && abs(pt.y - rightEye[0].y) < 0.08 {
                        let midY = (rightEye[0].y + rightEye[3].y) / 2.0
                        adjustedLiveLandmarks[i].y = midY + (pt.y - midY) * blinkScale
                    }
                }
            }
        }

        let input = WarpPipeline.Input(referenceImage: referenceImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                       parameters: .init(sourcePoints: refLandmarks, destinationPoints: adjustedLiveLandmarks),
                                       outputSize: baseFaceImage.size)
        guard let warped = await Task.detached(operation: { WarpPipeline.run(input) }).value else {
            return baseFaceImage
        }

        let warpedImage = NSImage(cgImage: warped.image, size: baseFaceImage.size)
        let faceRectInCrop = CGRect(origin: .zero, size: baseFaceImage.size)
        
        var adjustedSettings = settings
        adjustedSettings.strength *= fadeStrength
        
        let blended = FaceBlendRenderer.blendedImage(base: baseFaceImage,
                                                     overlay: warpedImage,
                                                     faceRect: faceRectInCrop,
                                                     settings: adjustedSettings,
                                                     innerLips: mappedLips) ?? baseFaceImage

        return FilterPipeline.apply(filter: filter, to: blended)
    }

    private static func frameImage(from sampleBuffer: CMSampleBuffer?) -> NSImage? {
        guard let sampleBuffer else { return nil }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = FaceBlendRenderer.sharedCIContext
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: ciImage.extent.size)
    }

    private static func crop(image: NSImage, to rect: CGRect) -> NSImage {
        guard rect.width > 1, rect.height > 1, image.size.width > 1, image.size.height > 1 else {
            return image
        }
        let size = CGSize(width: rect.width, height: rect.height)
        let target = NSImage(size: size)
        target.lockFocus()
        image.draw(in: CGRect(origin: .zero, size: size),
                   from: rect,
                   operation: .sourceOver,
                   fraction: 1.0)
        target.unlockFocus()
        return target
    }
}
