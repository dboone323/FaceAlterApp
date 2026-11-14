import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics
import Vision

@MainActor
enum FaceWarpCompositor {
    /// All cross-frame smoothing state, grouped into a single value so it can be
    /// reset atomically. This is process-global temporal state: it is only valid
    /// for one continuous stream of frames at one resolution. Tests that call the
    /// compositor at different sizes (or that assert on the first frame) must
    /// call `resetSmoothingState()` in `setUp`, otherwise state leaks between
    /// cases and makes them order-dependent.
    struct SmoothingState {
        /// Low-pass state for the 3D pose delta (yaw/pitch/roll), eased across
        /// frames so head turns read smoothly instead of jittering.
        var delta = HeadPose()
        /// Low-pass state for the 3D anchor points, EMA'd across frames so the
        /// fitted mesh tracks the head without per-frame jitter. Keyed to frame
        /// size — reset when the live frame dimensions change so stale anchors
        /// from a different resolution can't corrupt the fit.
        var anchors: [CGPoint]?
        var anchorsSize: CGSize?
    }

    private static var smoothing = SmoothingState()

    /// Quantized SH transfer parameters (bias to 1.0, gain to 0.01) used to key
    /// the relit reference image cache. Sensor noise causes minute frame-to-frame
    /// variations in estimated SH coefficients; quantizing stabilizes the key so
    /// static scenes hit the cache continuously without visible color steps.
    struct QuantizedTransfer: Equatable, Sendable {
        let biasR: Int
        let biasG: Int
        let biasB: Int
        let gainR: Int
        let gainG: Int
        let gainB: Int

        init(transfer: (bias: (r: CGFloat, g: CGFloat, b: CGFloat),
                        gain: (r: CGFloat, g: CGFloat, b: CGFloat))) {
            self.biasR = Int(round(transfer.bias.r / 1.0))
            self.biasG = Int(round(transfer.bias.g / 1.0))
            self.biasB = Int(round(transfer.bias.b / 1.0))
            self.gainR = Int(round(transfer.gain.r / 0.01))
            self.gainG = Int(round(transfer.gain.g / 0.01))
            self.gainB = Int(round(transfer.gain.b / 0.01))
        }
    }

    /// Single-entry @MainActor cache for the SH-relit reference image.
    /// Keyed by source reference CGImage identity and quantized SH transfer.
    /// Cleared by `resetSmoothingState()`.
    private struct RelitReferenceCache {
        let reference: CGImage
        let transfer: QuantizedTransfer
        let relitImage: CGImage
    }

    private static var relitCache: RelitReferenceCache?
    private static var lastTelemetryLogTime: Double = 0

    /// Clears all cross-frame smoothing state. Call between independent frame
    /// streams (and from test `setUp`) so no temporal state leaks across them.
    static func resetSmoothingState() {
        smoothing = SmoothingState()
        relitCache = nil
        lastTelemetryLogTime = 0
    }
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
        let (image, _) = await composeBlendedFrame(referencePhotoStore: referencePhotoStore,
                                                   landmarkDetector: landmarkDetector,
                                                   settings: settings,
                                                   filter: filter,
                                                   preset: referencePhotoStore.activePreset)
        return image
    }

    /// Composes the warped face with telemetry metrics for deterministic UI test verification,
    /// applying preset landmark morphs and AR accessories when an active preset is set.
    static func composeBlendedFrame(referencePhotoStore: ReferencePhotoStore,
                                    landmarkDetector: FaceLandmarkDetector,
                                    settings: FaceBlendSettings,
                                    filter: FilterType = .none,
                                    preset: FacePresetType = .none) async -> (image: NSImage?, telemetry: WarpExecutionTelemetry) {
        let startTime = CACurrentMediaTime()
        let activePreset = preset != .none ? preset : referencePhotoStore.activePreset

        // 1. Dynamic profile matching by yaw.
        let liveYaw = landmarkDetector.currentYaw
        referencePhotoStore.updateActiveReference(forLiveYaw: liveYaw)
        let liveYawCG = CGFloat(liveYaw)

        guard let referenceImage = referencePhotoStore.image,
              let referenceCG = referenceImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return (nil, WarpExecutionTelemetry(activePreset: activePreset.displayName))
        }

        // 2. Live full frame is the base we composite onto. Without one there is
        // nothing to warp onto, so surface the reference image unchanged.
        guard let liveImage = frameImage(from: landmarkDetector.lastSampleBuffer),
              let liveCG = liveImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return (referenceImage, WarpExecutionTelemetry(isAltered: false, activePreset: activePreset.displayName))
        }
        let width = CGFloat(liveCG.width)
        let height = CGFloat(liveCG.height)
        let liveSize = CGSize(width: width, height: height)

        // 2b. SH relighting (P1 of the realism map): the reference photo is lit
        // by its own scene. Estimate the live-scene low-order SH from the live
        // frame and relight the reference texture to match BEFORE we build the
        // overlay, so the swapped face carries the room's lighting instead of
        // its own. Without this the result reads as a "sticker."
        //
        // Cache optimization (issue #20): cache the relit CGImage keyed by
        // quantized SH transfer (bias to 1.0, gain to 0.01) and reference identity.
        // This eliminates the per-frame full-res relight re-render and restores
        // PerspectiveMeshRenderer's ReferenceTextureCache hit rate.
        let relightStart = CACurrentMediaTime()
        var relitRef = referenceCG
        if let liveDown = FaceRelighting.downsampledRGBA(liveCG, maxDim: 48),
           let refDown = FaceRelighting.downsampledRGBA(referenceCG, maxDim: 48) {
            let liveSH = FaceRelighting.estimateSceneSH(from: liveDown.rgba, width: liveDown.w, height: liveDown.h)
            let refSH = FaceRelighting.estimateSceneSH(from: refDown.rgba, width: refDown.w, height: refDown.h)
            let transfer = FaceRelighting.relightFilter(source: refSH, scene: liveSH)
            let qTransfer = QuantizedTransfer(transfer: transfer)

            if let cached = relitCache,
               cached.reference === referenceCG,
               cached.transfer == qTransfer {
                relitRef = cached.relitImage
            } else if let relit = relightCGImage(referenceCG, transfer: transfer) {
                relitRef = relit
                relitCache = RelitReferenceCache(reference: referenceCG,
                                                 transfer: qTransfer,
                                                 relitImage: relit)
            }
        }
        let relightDurationMs = (CACurrentMediaTime() - relightStart) * 1000.0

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
            let count = liveLandmarks?.count ?? 0
            return (liveImage, WarpExecutionTelemetry(isAltered: false, controlPointCount: count, activePreset: activePreset.displayName, faceDetected: liveLandmarks != nil))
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
            let a: Float = 0.35
            Self.smoothing.delta.yaw += a * (targetYaw - Self.smoothing.delta.yaw)
            Self.smoothing.delta.pitch += a * (targetPitch - Self.smoothing.delta.pitch)
            Self.smoothing.delta.roll += a * (targetRoll - Self.smoothing.delta.roll)

            let cx = refLandmarks.map { $0.x }.reduce(0, +) / CGFloat(refLandmarks.count)
            let cy = refLandmarks.map { $0.y }.reduce(0, +) / CGFloat(refLandmarks.count)
            let centred = refLandmarks.map { CGPoint(x: $0.x - cx, y: $0.y - cy) }
            let rotated = PoseTransformer.rotate(points: centred,
                                                 yaw: Self.smoothing.delta.yaw,
                                                 pitch: Self.smoothing.delta.pitch,
                                                 roll: Self.smoothing.delta.roll)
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

        // 6b. Preset landmark deformation (Snapchat-style archetype morphing)
        if activePreset != .none {
            adjustedLiveLandmarks = PresetMorphEngine.deform(
                points: adjustedLiveLandmarks,
                observation: landmarkDetector.currentObservation,
                preset: activePreset
            )
        }

        // 7. Build the overlay.
        // For custom presets, bypass the rigid 3D perspective mesh so TPS warp
        // faithfully executes the preset's dramatic landmark morphs (e.g. alien eyes, V-chin).
        let overlayStart = CACurrentMediaTime()
        var overlayImage: NSImage? = nil
        if activePreset == .none {
            // Texture-cache key: pass the relitRef itself (or referenceImage when
            // relitRef === referenceCG). Because relitRef is cached across frames
            // for the same quantized transfer and reference, its object identity
            // is stable and PerspectiveMeshRenderer's ReferenceTextureCache hits,
            // avoiding both the per-frame CIContext relight and the per-frame
            // reference texture re-decode!
            let textureKey: AnyObject? = (relitRef === referenceCG) ? referenceImage : relitRef
            overlayImage = perspectiveOverlay(referenceCG: relitRef,
                                              observation: landmarkDetector.currentObservation,
                                              liveSize: liveSize,
                                              referenceFaceRect: normalizedReferenceFaceRect(
                                                  store: referencePhotoStore,
                                                  referenceCG: referenceCG),
                                              textureCacheKey: textureKey)
        }

        if overlayImage == nil {
            // FALLBACK: warp reference -> live geometry at full live-frame resolution.
            let input = WarpPipeline.Input(referenceImage: relitRef,
                                           parameters: .init(sourcePoints: sourcePoints,
                                                             destinationPoints: adjustedLiveLandmarks),
                                           outputSize: liveSize)
            let result = await Task.detached(operation: { () -> Result<WarpPipeline.Output?, Error> in
                do { return .success(try WarpPipeline.run(input)) }
                catch { return .failure(error) }
            }).value
            switch result {
            case .success(let warped):
                guard let warped else {
                    return (liveImage, WarpExecutionTelemetry(isAltered: false, controlPointCount: liveLandmarks.count, activePreset: activePreset.displayName, faceDetected: true))
                }
                // Wrap in an NSBitmapImageRep-backed NSImage (see note below).
                let rep = NSBitmapImageRep(cgImage: warped.image)
                let img = NSImage(size: liveSize)
                img.addRepresentation(rep)
                overlayImage = img
            case .failure(let error):
                // REAL error surface: publish to the UI instead of pretending the
                // un-warped reference is a successful warp. Show the live frame
                // unmodified underneath the error banner.
                landmarkDetector.warpError = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                return (liveImage, WarpExecutionTelemetry(isAltered: false, controlPointCount: liveLandmarks.count, activePreset: activePreset.displayName, faceDetected: true))
            }
        }
        guard let warpedImage = overlayImage else {
            return (liveImage, WarpExecutionTelemetry(isAltered: false, controlPointCount: liveLandmarks.count, activePreset: activePreset.displayName, faceDetected: true))
        }
        let overlayDurationMs = (CACurrentMediaTime() - overlayStart) * 1000.0
        // A frame composed successfully — clear any stale warp error.
        if landmarkDetector.warpError != nil { landmarkDetector.warpError = nil }

        // 8. Mouth-open cavity: cut the inner-lip polygon out of the mask so the
        // live mouth (with teeth) shows through. Points in pixels, bottom-left.
        var mappedLips: [CGPoint]? = nil
        if let innerLipsRaw = landmarkDetector.currentObservation?.landmarks?.innerLips?.normalizedPoints,
           FaceLandmarkDetector.isMouthOpen(innerLips: innerLipsRaw) {
            let b = liveBBox
            mappedLips = innerLipsRaw.map {
                CGPoint(x: (b.minX + $0.x * b.width) * width,
                        y: (b.minY + $0.y * b.height) * height)
            }
        }

        // 9. Blend the warped reference over the live frame through the mask.
        let blendStart = CACurrentMediaTime()
        var adjustedSettings = settings
        adjustedSettings.strength *= fadeStrength
        // Feed the on-device person-segmentation silhouette into the blend so the
        // overlay edge follows the real head outline (Part 1 of realistic-3D work).
        adjustedSettings.segmentationMask = landmarkDetector.personSegmentationMask

        let blended = FaceBlendRenderer.blendedImage(base: liveImage,
                                                     overlay: warpedImage,
                                                     faceRect: liveFaceRect,
                                                     settings: adjustedSettings,
                                                     innerLips: mappedLips)
        var final = blended ?? liveImage
        let blendDurationMs = (CACurrentMediaTime() - blendStart) * 1000.0

        // 10. Procedural AR accessories (Dog ears/snout/tongue, Cat ears/whiskers, Alien eyes)
        if activePreset != .none, let finalCG = final.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let cs = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(data: nil,
                                   width: Int(width),
                                   height: Int(height),
                                   bitsPerComponent: 8,
                                   bytesPerRow: Int(width) * 4,
                                   space: cs,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(finalCG, in: CGRect(x: 0, y: 0, width: width, height: height))
                ARFeatureRenderer.drawFeatures(in: ctx,
                                               size: liveSize,
                                               points: liveLandmarks,
                                               observation: landmarkDetector.currentObservation,
                                               preset: activePreset,
                                               mouthOpen: landmarkDetector.isMouthOpen)
                if let arCG = ctx.makeImage() {
                    let rep = NSBitmapImageRep(cgImage: arCG)
                    let arImg = NSImage(size: liveSize)
                    arImg.addRepresentation(rep)
                    final = arImg
                }
            }
        }

        // 11. Color grading (filter parameter or preset default)
        let filterStart = CACurrentMediaTime()
        let effectiveFilter = (filter == .none && activePreset != .none) ? activePreset.defaultFilter : filter
        let filtered = FilterPipeline.apply(filter: effectiveFilter, to: final) ?? final
        let filterDurationMs = (CACurrentMediaTime() - filterStart) * 1000.0

        let elapsed = (CACurrentMediaTime() - startTime) * 1000.0
        let telemetry = WarpExecutionTelemetry(
            isAltered: true,
            controlPointCount: liveLandmarks.count,
            activeFilter: effectiveFilter.displayName,
            blendMode: settings.mode.rawValue,
            activePreset: activePreset.displayName,
            renderDurationMs: elapsed,
            faceDetected: landmarkDetector.currentObservation != nil,
            mouthOpen: landmarkDetector.isMouthOpen,
            fps: elapsed > 0 ? min(60.0, 1000.0 / elapsed) : 0.0
        )

        // Issue #20 measurement: emit the frame timing and stage breakdown
        // to the unified log at 1 Hz for live verification.
        let logNow = CACurrentMediaTime()
        if logNow - lastTelemetryLogTime >= 1.0 {
            lastTelemetryLogTime = logNow
            let telemetryLine = String(
                format: "warp telemetry: renderMs=%.1f fps=%.1f pts=%d (relight=%.1fms overlay=%.1fms blend=%.1fms filter=%.1fms)",
                telemetry.renderDurationMs, telemetry.fps, telemetry.controlPointCount,
                relightDurationMs, overlayDurationMs, blendDurationMs, filterDurationMs)
            AppLogger.warping.notice("\(telemetryLine, privacy: .public)")
        }

        return (filtered, telemetry)
    }

    /// PRIMARY overlay: fit a real 3D head pose from the live face landmarks via
    /// Gauss-Newton, then render the reference image as a texture-mapped
    /// perspective mesh at that pose. Returns nil when the required anchor
    /// landmarks (eyes, nose, mouth corners) are unavailable or the reference
    /// face rect can't be formed — the caller then falls back to the TPS warp.
    ///
    /// Anchor 2D positions are computed in TOP-LEFT pixel space (row 0 = visual
    /// top) to match `Face3DModel`'s projection convention, so the rendered mesh
    /// is upright and aligned with the live frame.
    static func perspectiveOverlay(referenceCG: CGImage,
                                   observation: VNFaceObservation?,
                                   liveSize: CGSize,
                                   referenceFaceRect: CGRect? = nil,
                                   textureCacheKey: AnyObject? = nil) -> NSImage? {
        guard let obs = observation, let lm = obs.landmarks else { return nil }
        let b = obs.boundingBox
        let w = liveSize.width
        let h = liveSize.height

        // Vision normalized points are face-local, bottom-left. Convert to
        // full-image top-left pixels.
        func center(_ region: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let pts = region?.normalizedPoints, !pts.isEmpty else { return nil }
            let mx = pts.map { $0.x }.reduce(0, +) / CGFloat(pts.count)
            let my = pts.map { $0.y }.reduce(0, +) / CGFloat(pts.count)
            let imgX = (b.minX + mx * b.width) * w
            let imgYBottom = (b.minY + my * b.height) * h
            return CGPoint(x: imgX, y: h - imgYBottom) // flip to top-left
        }

        guard let leftEye = center(lm.leftEye),
              let rightEye = center(lm.rightEye),
              let nose = center(lm.nose),
              let outerLips = lm.outerLips?.normalizedPoints, outerLips.count >= 6 else {
            return nil
        }
        // Mouth corners = leftmost / rightmost outer-lip points.
        let lipsImg = outerLips.map { p -> CGPoint in
            let x = (b.minX + p.x * b.width) * w
            let yB = (b.minY + p.y * b.height) * h
            return CGPoint(x: x, y: h - yB)
        }
        guard let mouthLeft = lipsImg.min(by: { $0.x < $1.x }),
              let mouthRight = lipsImg.max(by: { $0.x < $1.x }) else { return nil }

        // --- Temporal coherence: EMA-smooth the 5 anchor points across frames so
        // the fitted pose (and thus the rendered mesh) tracks the head smoothly
        // instead of jittering frame-to-frame. Reset when the frame size changes
        // so anchors from a different resolution can't leak in. ---
        let rawAnchors = [leftEye, rightEye, nose, mouthLeft, mouthRight]
        let a: CGFloat = 0.4
        let observed: [CGPoint]
        if let prev = Self.smoothing.anchors, prev.count == rawAnchors.count,
           Self.smoothing.anchorsSize == liveSize {
            let eased = zip(prev, rawAnchors).map {
                CGPoint(x: $0.x + a * ($1.x - $0.x), y: $0.y + a * ($1.y - $0.y))
            }
            Self.smoothing.anchors = eased
            observed = eased
        } else {
            Self.smoothing.anchors = rawAnchors
            Self.smoothing.anchorsSize = liveSize
            observed = rawAnchors
        }

        // --- Derive per-frame expression from live landmark ratios. ---
        let expr = expression(from: lm, b: b, w: w, h: h,
                              mouthLeft: mouthLeft, mouthRight: mouthRight)

        guard let pose = Face3DFitter.fit(observed: observed, size: liveSize) else { return nil }

        // Reference face rect: use the DETECTED reference face rect (from the
        // store) when supplied so the mesh UVs sample the actual face pixels;
        // fall back to a centered default only when no detection exists.
        let refRect = referenceFaceRect ?? CGRect(x: 0.15, y: 0.15, width: 0.7, height: 0.7)
        let model = Face3DModel.make(faceRect: refRect)
        guard let rendered = PerspectiveMeshRenderer.render(model: model,
                                                            reference: referenceCG,
                                                            pose: pose,
                                                            size: liveSize,
                                                            expression: expr,
                                                            textureCacheKey: textureCacheKey) else { return nil }
        // Wrap the CGImage in an NSBitmapImageRep-backed NSImage so that
        // downstream `.cgImage(forProposedRect:)` returns a pixel-for-pixel
        // identical image. `NSImage(cgImage:size:)` lazily re-rasterizes and
        // distorts the coordinate space (halves X on tall frames).
        let rep = NSBitmapImageRep(cgImage: rendered)
        let img = NSImage(size: liveSize)
        img.addRepresentation(rep)
        return img
    }

    /// Derives a per-frame `Face3DModel.Expression` from the live face landmarks.
    /// All ratios are normalized by the face bbox so they're resolution/scale
    /// invariant. `mouthOpen` from inner-lip vertical span, `eyeClose` from eye
    /// vertical span (vs. rest), `smile` from how far the mouth corners sit above
    /// the lip-centroid (corner-lift).
    private static func expression(from lm: VNFaceLandmarks2D, b: CGRect,
                                   w: CGFloat, h: CGFloat,
                                   mouthLeft: CGPoint, mouthRight: CGPoint) -> Face3DModel.Expression {
        var expr = Face3DModel.Expression()
        let faceH = b.height * h

        // Mouth open: inner-lip vertical extent / face height (rest ~0.04, open ~0.12).
        if let inner = lm.innerLips?.normalizedPoints, !inner.isEmpty {
            let ys = inner.map { $0.y }
            let span = (ys.max()! - ys.min()!) * b.height * h
            expr.mouthOpen = max(0, min(1, Float((span / max(1, faceH) - 0.04) / 0.10)))
            // Jaw drop: the same inner-lip span also lowers the jaw — use a
            // slightly different rest/scale so the two read as distinct motions.
            expr.jawOpen = max(0, min(1, Float((span / max(1, faceH) - 0.05) / 0.14)))
        }
        // Eye close: eye vertical extent / face height (rest ~0.05, shut ~0.01).
        if let le = lm.leftEye?.normalizedPoints, !le.isEmpty,
           let re = lm.rightEye?.normalizedPoints, !re.isEmpty {
            let leH = (le.map { $0.y }.max()! - le.map { $0.y }.min()!) * b.height * h
            let reH = (re.map { $0.y }.max()! - re.map { $0.y }.min()!) * b.height * h
            let eyeH = (leH + reH) * 0.5
            let rest: CGFloat = 0.05 * faceH
            expr.eyeClose = max(0, min(1, Float((rest - eyeH) / (rest + 1))))
            // Brow raise: distance from brow landmarks to the eye midline.
            // Vision exposes `faceContour`/`leftEyebrow`/`rightEyebrow`; when
            // present we measure eyebrow-to-eye gap and compare to a rest span.
            if let leb = lm.leftEyebrow?.normalizedPoints, !leb.isEmpty,
               let reb = lm.rightEyebrow?.normalizedPoints, !reb.isEmpty {
                let eyeMidY = (le.map { $0.y }.min()! + re.map { $0.y }.min()!) * 0.5 * b.height * h
                let browY = ((leb.map { $0.y }.min()!) + (reb.map { $0.y }.min()!)) * 0.5 * b.height * h
                let gap = (browY - eyeMidY)   // bottom-left origin: larger y = higher
                let restGap: CGFloat = 0.10 * faceH
                expr.browRaise = max(0, min(1, Float((gap - restGap) / (0.06 * faceH))))
            }
        }
        // Smile: mouth-corner lift above the outer-lip centroid. BOTH terms are
        // computed in TOP-LEFT pixel space (smaller y = higher) so the sign of
        // the lift is independent of where the face sits in the frame:
        // `mouthLeft/mouthRight` were already flipped to top-left above, so the
        // centroid must be flipped the same way before differencing.
        let cornersY = (mouthLeft.y + mouthRight.y) * 0.5
        if let outer = lm.outerLips?.normalizedPoints, !outer.isEmpty {
            let cys = outer.map { $0.y }
            let centroidYBottomLeft = (b.minY + (cys.reduce(0, +) / CGFloat(cys.count)) * b.height) * h
            let centroidY = h - centroidYBottomLeft   // -> top-left, same as corners
            let lift = (centroidY - cornersY) / max(1, faceH)   // + when corners above centroid
            expr.smile = max(-1, min(1, Float(lift / 0.12)))
        }
        return expr
    }

    /// Normalizes the store's detected reference face rect (pixels, bottom-left —
    /// ReferencePhotoStore.faceRect) into the [0,1] bottom-left space that
    /// `Face3DModel.make(faceRect:)` expects for UV layout. Returns nil when the
    /// store has no detected rect, letting the caller fall back to the default.
    private static func normalizedReferenceFaceRect(store: ReferencePhotoStore,
                                                    referenceCG: CGImage) -> CGRect? {
        guard let rect = store.faceRect else { return nil }
        let w = CGFloat(referenceCG.width)
        let h = CGFloat(referenceCG.height)
        guard w > 0, h > 0, rect.width > 0, rect.height > 0 else { return nil }
        return CGRect(x: rect.minX / w, y: rect.minY / h,
                      width: rect.width / w, height: rect.height / h)
    }

    private static func frameImage(from sampleBuffer: CMSampleBuffer?) -> NSImage? {
        guard let sampleBuffer else { return nil }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = FaceBlendRenderer.sharedCIContext
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: ciImage.extent.size)
    }

    /// Applies a `FaceRelighting` transfer to a reference `CGImage` and returns
    /// the relit `CGImage`. The transfer (per-channel affine) is a real SH-based
    /// relight of the reference texture so it matches the live scene lighting.
    private static func relightCGImage(_ cg: CGImage,
                                       transfer: (bias: (r: CGFloat, g: CGFloat, b: CGFloat),
                                                  gain: (r: CGFloat, g: CGFloat, b: CGFloat))) -> CGImage? {
        let src = CIImage(cgImage: cg)
        let relit = FaceRelighting.relight(source: src, transfer: transfer)
        return FaceBlendRenderer.sharedCIContext.createCGImage(relit, from: src.extent)
    }
}
