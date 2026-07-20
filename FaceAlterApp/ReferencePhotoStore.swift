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
    }

    @Published var image: NSImage?
    @Published var faceRect: CGRect?
    @Published var landmarks: [CGPoint]?
    @Published var references: [ReferenceAngle] = []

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
        let bounds = observation.boundingBox

        let imageRect = CGRect(x: bounds.origin.x,
                               y: 1.0 - bounds.origin.y - bounds.height,
                               width: bounds.width,
                               height: bounds.height)

        let scaleX = CGFloat(ciImage.extent.width) / imageRect.width
        let scaleY = CGFloat(ciImage.extent.height) / imageRect.height
        let maxScale = max(scaleX, scaleY)

        let cropSize = CGSize(width: CGFloat(ciImage.extent.width) / maxScale,
                              height: CGFloat(ciImage.extent.height) / maxScale)
        let cropOrigin = CGPoint(x: imageRect.midX - cropSize.width / 2,
                                 y: imageRect.midY - cropSize.height / 2)
        let cropRect = CGRect(origin: cropOrigin, size: cropSize)
            .intersection(CGRect(origin: .zero, size: CGSize(width: 1, height: 1)))

        let cropped = ciImage.clampedToExtent().cropped(to: cropRect)

        let points = observation.landmarks?.allPoints?.normalizedPoints ?? []
        guard !points.isEmpty else { return }

        if let cgImage = context.createCGImage(cropped, from: cropped.extent) {
            let img = NSImage(cgImage: cgImage, size: cropped.extent.size)
            let rect = CGRect(x: 0, y: 0, width: cropped.extent.width, height: cropped.extent.height)
            let yaw = Self.calculateYaw(observation: observation)
            
            let newRef = ReferenceAngle(image: img, faceRect: rect, landmarks: points, yaw: yaw)
            references.removeAll { abs($0.yaw - yaw) < 0.15 }
            references.append(newRef)
            
            self.image = img
            self.faceRect = rect
            self.landmarks = points
        }
    }

    func update(from cgImage: CGImage, observation: VNFaceObservation) {
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let bounds = observation.boundingBox
        
        let cropRect = CGRect(
            x: bounds.origin.x * width,
            y: (1.0 - bounds.origin.y - bounds.height) * height,
            width: bounds.width * width,
            height: bounds.height * height
        )
        
        guard let croppedCG = cgImage.cropping(to: cropRect) else { return }
        
        let points = observation.landmarks?.allPoints?.normalizedPoints ?? []
        guard !points.isEmpty else { return }
        
        let img = NSImage(cgImage: croppedCG, size: CGSize(width: croppedCG.width, height: croppedCG.height))
        let rect = CGRect(x: 0, y: 0, width: croppedCG.width, height: croppedCG.height)
        let yaw = Self.calculateYaw(observation: observation)
        
        let newRef = ReferenceAngle(image: img, faceRect: rect, landmarks: points, yaw: yaw)
        references.removeAll { abs($0.yaw - yaw) < 0.15 }
        references.append(newRef)
        
        self.image = img
        self.faceRect = rect
        self.landmarks = points
    }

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
        
        let newRef = ReferenceAngle(image: img, faceRect: rect, landmarks: fallbackPoints, yaw: 0.0)
        references.removeAll { abs($0.yaw) < 0.15 }
        references.append(newRef)
        
        self.image = img
        self.faceRect = rect
        self.landmarks = fallbackPoints
    }
}
