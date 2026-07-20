import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

@MainActor
enum FaceWarpCompositor {
    /// Low-pass state for the 3D pose delta (yaw/pitch/roll), eased across
    /// frames so head turns read smoothly instead of jittering.
    private static var smoothedDelta = HeadPose()
    /// Full-frame face swap. The reference face is warped (TPS, reference
    /// landmarks -> live landmarks) at the LIVE frame resolution, then blended
    /// over the live frame through a feathered mask around the live face. Working
    /// entirely in full-image space (no per-face crop) keeps the reference and
    /// live face in one coordinate system, which is what keeps the overlay
    /// upright, correctly scaled, and aligned to the live face.
    static func composeBlendedImage(referencePhotoStore: ReferencePhotoStore,
                                    landmarkDetector: FaceLandmarkDetector,
                                    settings: FaceBlendSettings,
                                    filter: FilterType = .none) async -> NSImage? {
        // 1. Dynamic profile matching by yaw.
        let liveYaw = landmarkDetector.currentYaw
        referencePhotoStore.updateActiveReference(forLiveYaw: liveYaw)
        let liveYawCG = CGFloat(liveYaw)

        guard let referenceImage = referencePhotoStore.image,
              let referenceCG = referenceImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        // 2. Live full frame is the base we composite onto. Without one there is
        // nothing to warp onto, so surface the reference image unchanged.
        guard let liveImage = frameImage(from: landmarkDetector.lastSampleBuffer),
              let liveCG = liveImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return referenceImage
        }
        let width = CGFloat(liveCG.width)
        let height = CGFloat(liveCG.height)
        let liveSize = CGSize(width: width, height: height)

        // 3. Landmarks are full-image normalized (bottom-left) in both stores.
        // Use the temporally-smoothed live landmarks so the warp doesn't jitter
        // frame-to-frame (the "laggy continuous refresh" symptom).
        let refLandmarks = referencePhotoStore.landmarks
        let liveLandmarks = landmarkDetector.smoothedLandmarks ?? landmarkDetector.landmarkPoints ?? refLandmarks

        guard let refLandmarks = refLandmarks,
              let liveLandmarks = liveLandmarks,
              refLandmarks.count == liveLandmarks.count,
              refLandmarks.count >= 3 else {
            // Not enough to warp — show the live frame unchanged.
            return liveImage
        }

        // 3b. 3D / pose-aware enhancement. Pure 2D TPS only slides landmarks in
        // the plane; to make the overlay turn / nod / tilt with the viewer's head
        // we estimate both poses and rotate the REFERENCE landmarks by the pose
        // DELTA (live - reference) in weakly-perspective 2.5D space. The rotated
        // reference points are then fed to the 2D TPS fit below, so the warp
        // itself stays 2D but the source geometry now carries 3D orientation.
        //
        // The delta is clamped and low-pass filtered (EMA) so head-motion reads
        // as a smooth turn rather than per-frame jitter, and a gentle gain keeps
        // the effect stable instead of over-rotating.
        let livePose = HeadPoseEstimator.estimate(landmarkDetector.currentObservation)
        let refPose = referencePhotoStore.references.first { $0.image == referenceImage }?.pose
            ?? HeadPoseEstimator.estimate(referencePhotoStore.currentReferenceObservation)

        var sourcePoints = refLandmarks
        if let livePose = livePose, let refPose = refPose {
            let clamp: (Float) -> Float = { max(-0.6, min(0.6, $0)) }
            let targetYaw = clamp(livePose.yaw - refPose.yaw) * 0.6
            let targetPitch = clamp(livePose.pitch - refPose.pitch) * 0.5
            let targetRoll = clamp(livePose.roll - refPose.roll) * 0.6
            // Low-pass the delta so it eases toward the target across frames.
            let a: Float = 0.35
            Self.smoothedDelta.yaw += a * (targetYaw - Self.smoothedDelta.yaw)
            Self.smoothedDelta.pitch += a * (targetPitch - Self.smoothedDelta.pitch)
            Self.smoothedDelta.roll += a * (targetRoll - Self.smoothedDelta.roll)

            // Centre the reference landmarks on their centroid (normalised,
            // bottom-left -> centred, y-up) so the rotation pivots on the face.
            let cx = refLandmarks.map { $0.x }.reduce(0, +) / CGFloat(refLandmarks.count)
            let cy = refLandmarks.map { $0.y }.reduce(0, +) / CGFloat(refLandmarks.count)
            let centred = refLandmarks.map { CGPoint(x: $0.x - cx, y: $0.y - cy) }
            let rotated = PoseTransformer.rotate(points: centred,
                                                 yaw: Self.smoothedDelta.yaw,
                                                 pitch: Self.smoothedDelta.pitch,
                                                 roll: Self.smoothedDelta.roll)
            sourcePoints = rotated.map { CGPoint(x: $0.x + cx, y: $0.y + cy) }
        }

        // 4. Out-of-bounds / yaw-mismatch fade.
        let activeRefYaw = CGFloat(referencePhotoStore.references.first { $0.image == referenceImage }?.yaw ?? 0.0)
        let yawDiff = abs(liveYawCG - activeRefYaw)
        var fadeStrength: CGFloat = 1.0
        if yawDiff > 0.35 {
            fadeStrength = max(0.0, 1.0 - ((yawDiff - 0.35) / 0.15))
        }
        if abs(liveYawCG) > 0.55 {
            fadeStrength = min(fadeStrength, max(0.0, 1.0 - ((abs(liveYawCG) - 0.55) / 0.15)))
        }

        // 5. Live face rect (pixels, bottom-left) for the blend mask.
        let liveBBox = landmarkDetector.currentObservation?.boundingBox
            ?? CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        let liveFaceRect = CGRect(x: liveBBox.minX * width,
                                  y: liveBBox.minY * height,
                                  width: liveBBox.width * width,
                                  height: liveBBox.height * height)

        // 6. Eye-blink reenactment: scale the destination (live) eye landmarks
        // vertically when the live eyes are narrowed/closed. All coordinates here
        // are full-image normalized to match `adjustedLiveLandmarks`.
        var adjustedLiveLandmarks = liveLandmarks
        if let leftEyeRaw = landmarkDetector.currentObservation?.landmarks?.leftEye?.normalizedPoints,
           let rightEyeRaw = landmarkDetector.currentObservation?.landmarks?.rightEye?.normalizedPoints,
           leftEyeRaw.count >= 6, rightEyeRaw.count >= 6 {
            let b = liveBBox
            let toImage: (CGPoint) -> CGPoint = { CGPoint(x: b.minX + $0.x * b.width,
                                                          y: b.minY + $0.y * b.height) }
            let leftEye = leftEyeRaw.map(toImage)
            let rightEye = rightEyeRaw.map(toImage)

            let leftEyeHeight = abs(leftEye[1].y - leftEye[5].y + leftEye[2].y - leftEye[4].y) / 2.0
            let leftEyeWidth = max(0.01, abs(leftEye[0].x - leftEye[3].x))
            let liveLeftRatio = leftEyeHeight / leftEyeWidth

            let rightEyeHeight = abs(rightEye[1].y - rightEye[5].y + rightEye[2].y - rightEye[4].y) / 2.0
            let rightEyeWidth = max(0.01, abs(rightEye[0].x - rightEye[3].x))
            let liveRightRatio = rightEyeHeight / rightEyeWidth

            if liveLeftRatio < 0.25 || liveRightRatio < 0.25 {
                let blinkScale: CGFloat = max(0.1, min(1.0, CGFloat((liveLeftRatio + liveRightRatio) / 0.5)))
                for i in 0..<adjustedLiveLandmarks.count {
                    let pt = adjustedLiveLandmarks[i]
                    if pt.x >= leftEye[0].x - 0.05 && pt.x <= leftEye[3].x + 0.05 && abs(pt.y - leftEye[0].y) < 0.08 {
                        let midY = (leftEye[0].y + leftEye[3].y) / 2.0
                        adjustedLiveLandmarks[i].y = midY + (pt.y - midY) * blinkScale
                    } else if pt.x >= rightEye[0].x - 0.05 && pt.x <= rightEye[3].x + 0.05 && abs(pt.y - rightEye[0].y) < 0.08 {
                        let midY = (rightEye[0].y + rightEye[3].y) / 2.0
                        adjustedLiveLandmarks[i].y = midY + (pt.y - midY) * blinkScale
                    }
                }
            }
        }

        // 7. Warp reference -> live geometry at full live-frame resolution.
        let input = WarpPipeline.Input(referenceImage: referenceCG,
                                       parameters: .init(sourcePoints: sourcePoints,
                                                         destinationPoints: adjustedLiveLandmarks),
                                       outputSize: liveSize)
        guard let warped = await Task.detached(operation: { WarpPipeline.run(input) }).value else {
            return liveImage
        }
        let warpedImage = NSImage(cgImage: warped.image, size: liveSize)

        // 8. Mouth-open cavity: cut the inner-lip polygon out of the mask so the
        // live mouth (with teeth) shows through. Points in pixels, bottom-left.
        var mappedLips: [CGPoint]? = nil
        if let innerLipsRaw = landmarkDetector.currentObservation?.landmarks?.innerLips?.normalizedPoints,
           innerLipsRaw.count >= 6 {
            let topY = (innerLipsRaw[0].y + innerLipsRaw[1].y + innerLipsRaw[2].y) / 3
            let bottomY = (innerLipsRaw[3].y + innerLipsRaw[4].y + innerLipsRaw[5].y) / 3
            if abs(topY - bottomY) > 0.022 {
                let b = liveBBox
                mappedLips = innerLipsRaw.map {
                    CGPoint(x: (b.minX + $0.x * b.width) * width,
                            y: (b.minY + $0.y * b.height) * height)
                }
            }
        }

        // 9. Blend the warped reference over the live frame through the mask.
        var adjustedSettings = settings
        adjustedSettings.strength *= fadeStrength

        let blended = FaceBlendRenderer.blendedImage(base: liveImage,
                                                     overlay: warpedImage,
                                                     faceRect: liveFaceRect,
                                                     settings: adjustedSettings,
                                                     innerLips: mappedLips) ?? liveImage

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
}
