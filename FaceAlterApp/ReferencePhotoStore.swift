import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

@MainActor
final class ReferencePhotoStore: ObservableObject {
    @Published var image: NSImage?
    @Published var faceRect: CGRect?
    @Published var landmarks: [CGPoint]?

    private let context = CIContext()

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

        landmarks = observation.landmarks?.allPoints?.allPoints.map {
            CGPoint(x: CGFloat($0.x), y: CGFloat($0.y))
        }

        if let cgImage = context.createCGImage(cropped, from: cropped.extent) {
            image = NSImage(cgImage: cgImage, size: cropped.extent.size)
            faceRect = CGRect(x: 0, y: 0, width: cropped.extent.width, height: cropped.extent.height)
        }
    }
}
