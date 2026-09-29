import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics
import Vision
import AppKit

@MainActor
final class ReferencePhotoStore: ObservableObject {
    struct ReferenceAngle: Sendable, Identifiable {
        let id = UUID()
        let image: NSImage
        let faceRect: CGRect
        let landmarks: [CGPoint]
        let yaw: Float
        let pose: HeadPose
    }

    @Published var image: NSImage?
    @Published var faceRect: CGRect?
    @Published var landmarks: [CGPoint]?
    @Published var references: [ReferenceAngle] = []
    @Published var activePreset: FacePresetType = .none
    /// The observation used to build the currently-active reference (for pose
    /// estimation of the reference face so the 3D delta can be computed).
    @Published var currentReferenceObservation: VNFaceObservation?

    /// Sets or clears the active preset archetype. When a preset is selected,
    /// its canonical reference portrait and Vision landmarks are loaded.
    func applyPreset(_ preset: FacePresetType) {
        self.activePreset = preset
        guard preset != .none else { return }
        if let angle = PresetStore.shared.reference(for: preset) {
            self.image = angle.image
            self.faceRect = angle.faceRect
            self.landmarks = angle.landmarks
            self.references = [angle]
            self.currentReferenceObservation = PresetStore.shared.observation(for: preset)
        }
    }

    private let context = CIContext()

    nonisolated static func calculateYaw(observation: VNFaceObservation?) -> Float {
        guard let observation,
              let noseBridge = observation.landmarks?.medianLine?.normalizedPoints,
              let leftEye = observation.landmarks?.leftEye?.normalizedPoints,
              let rightEye = observation.landmarks?.rightEye?.normalizedPoints,
              let noseBridgeMid = noseBridge.first,
              let leftEyeOuter = leftEye.first,
              let rightEyeOuter = rightEye.last else {
            return 0.0
        }
        
        let dxLeft = abs(noseBridgeMid.x - leftEyeOuter.x)
        let dxRight = abs(rightEyeOuter.x - noseBridgeMid.x)
        
        if dxLeft + dxRight > 0.0001 {
            return Float((dxLeft - dxRight) / (dxLeft + dxRight))
        }
        return 0.0
    }

    func updateActiveReference(forLiveYaw liveYaw: Float) {
        guard !references.isEmpty else { return }
        if let bestMatch = references.min(by: { abs($0.yaw - liveYaw) < abs($1.yaw - liveYaw) }) {
            self.image = bestMatch.image
            self.faceRect = bestMatch.faceRect
            self.landmarks = bestMatch.landmarks
        }
    }

    /// Maximum retained yaw-keyed references. Each holds an NSImage; without
    /// a cap a long capture session accumulates hundreds of MB.
    private static let maxReferences = 8

    /// Evicts references beyond `maxReferences`, dropping the entry whose yaw
    /// is farthest from the current yaw first (keeps the references most
    /// likely to match the live head angle).
    private func evictExcessReferences(currentYaw yaw: Float) {
        while references.count > Self.maxReferences {
            guard let farthest = references.max(by: { abs($0.yaw - yaw) < abs($1.yaw - yaw) }) else { break }
            references.removeAll { $0.id == farthest.id }
        }
    }

    /// Downscales `cgImage` so its longest edge is at most `maxDimension`.
    /// Full camera frames are megapixels; 720px on the long edge is plenty
    /// for warping. Returns the original when already small enough or when
    /// the downscale fails.
    private static func downscaled(_ cgImage: CGImage, maxDimension: CGFloat = 720) -> CGImage {
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0 else { return cgImage }
        let longest = CGFloat(max(w, h))
        guard longest > maxDimension else { return cgImage }
        let scale = maxDimension / longest
        let nw = max(1, Int((CGFloat(w) * scale).rounded(.down)))
        let nh = max(1, Int((CGFloat(h) * scale).rounded(.down)))
        guard let ctx = CGContext(data: nil, width: nw, height: nh,
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return cgImage
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? cgImage
    }

    func update(from sampleBuffer: CMSampleBuffer, observation: VNFaceObservation) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        // Store the full frame (no crop), downscaled to bound memory (see
        // update(from:observation:)). Full-frame warping keeps the reference
        // and live face in one coordinate space and avoids the crop-origin flips.
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return }
        update(from: cgImage, observation: observation)
    }

    func update(from cgImage: CGImage, observation: VNFaceObservation) {
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        guard width > 0, height > 0 else { return }

        // Vision `allPoints.normalizedPoints` are normalized to the FACE bounding
        // box (0..1 within the face), in a bottom-left origin. Convert to
        // full-image normalized (still bottom-left) so downstream warping works
        // in image space.
        guard let rawPoints = observation.landmarks?.allPoints?.normalizedPoints,
              !rawPoints.isEmpty else { return }
        let bbox = observation.boundingBox
        let imageLandmarks = rawPoints.map { p in
            CGPoint(x: bbox.minX + p.x * bbox.width,
                    y: bbox.minY + p.y * bbox.height)
        }

        // Memory guard: downscale the stored image (720px long edge is
        // plenty for warping) and keep the face rect in the STORED image's
        // pixel space; landmarks stay full-image normalized so they are
        // resolution-free.
        let storedCG = Self.downscaled(cgImage, maxDimension: 720)
        let sw = CGFloat(storedCG.width), sh = CGFloat(storedCG.height)
        let img = NSImage(cgImage: storedCG, size: CGSize(width: sw, height: sh))
        // Face rect in pixels, bottom-left origin (matches CIImage/CGContext used
        // by the blend renderer).
        let rect = CGRect(x: bbox.minX * sw,
                          y: bbox.minY * sh,
                          width: bbox.width * sw,
                          height: bbox.height * sh)
        let yaw = Self.calculateYaw(observation: observation)

        let newRef = ReferenceAngle(image: img, faceRect: rect, landmarks: imageLandmarks, yaw: yaw,
                                   pose: HeadPoseEstimator.estimate(observation) ?? HeadPose())
        references.removeAll { abs($0.yaw - yaw) < 0.15 }
        references.append(newRef)
        evictExcessReferences(currentYaw: yaw)

        self.activePreset = .none
        self.image = img
        self.faceRect = rect
        self.landmarks = imageLandmarks
        self.currentReferenceObservation = observation
    }

    /// Test-support fallback: seeds a reference with a synthetic 5-point
    /// landmark set when no real detection is available. NEVER called from app
    /// code (app paths always go through `update(from:observation:)` with a real
    /// Vision observation); compiled only into DEBUG builds so it cannot ship.
    #if DEBUG
    func updateFallback(from cgImage: CGImage) {
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        guard width > 0, height > 0 else { return }
        
        let storedCG = Self.downscaled(cgImage, maxDimension: 720)
        let sw = CGFloat(storedCG.width), sh = CGFloat(storedCG.height)
        let img = NSImage(cgImage: storedCG, size: CGSize(width: sw, height: sh))
        let rect = CGRect(x: 0, y: 0, width: sw, height: sh)
        
        // Generate default 5 grid/anchor points around center if no landmarks detected
        let fallbackPoints: [CGPoint] = [
            CGPoint(x: 0.3, y: 0.6), // Left eye
            CGPoint(x: 0.7, y: 0.6), // Right eye
            CGPoint(x: 0.5, y: 0.45), // Nose
            CGPoint(x: 0.35, y: 0.3), // Mouth left
            CGPoint(x: 0.65, y: 0.3)  // Mouth right
        ]
        
        let newRef = ReferenceAngle(image: img, faceRect: rect, landmarks: fallbackPoints, yaw: 0.0, pose: HeadPose())
        references.removeAll { abs($0.yaw) < 0.15 }
        references.append(newRef)
        evictExcessReferences(currentYaw: 0.0)
        self.currentReferenceObservation = nil
        
        self.image = img
        self.faceRect = rect
        self.landmarks = fallbackPoints
    }
    #endif
}
