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
    /// The observation used to build the currently-active reference (for pose
    /// estimation of the reference face so the 3D delta can be computed).
    @Published var currentReferenceObservation: VNFaceObservation?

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

    func update(from sampleBuffer: CMSampleBuffer, observation: VNFaceObservation) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        // Store the FULL frame (no crop). Full-frame warping keeps the reference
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

        let img = NSImage(cgImage: cgImage, size: CGSize(width: width, height: height))
        // Face rect in pixels, bottom-left origin (matches CIImage/CGContext used
        // by the blend renderer).
        let rect = CGRect(x: bbox.minX * width,
                          y: bbox.minY * height,
                          width: bbox.width * width,
                          height: bbox.height * height)
        let yaw = Self.calculateYaw(observation: observation)

        let newRef = ReferenceAngle(image: img, faceRect: rect, landmarks: imageLandmarks, yaw: yaw,
                                   pose: HeadPoseEstimator.estimate(observation) ?? HeadPose())
        references.removeAll { abs($0.yaw - yaw) < 0.15 }
        references.append(newRef)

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
        
        let img = NSImage(cgImage: cgImage, size: CGSize(width: width, height: height))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        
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
        self.currentReferenceObservation = nil
        
        self.image = img
        self.faceRect = rect
        self.landmarks = fallbackPoints
    }
    #endif
}
