import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

@MainActor
enum FaceWarpCompositor {
    static func composeBlendedImage(referencePhotoStore: ReferencePhotoStore,
                                    landmarkDetector: FaceLandmarkDetector,
                                    filter: FilterType = .none) async -> NSImage? {
        guard let referenceImage = referencePhotoStore.image else { return nil }
        guard let liveImage = frameImage(from: landmarkDetector.lastSampleBuffer) else { return nil }
        guard let liveFaceRect = landmarkDetector.currentObservation?.boundingBox else { return nil }

        let liveRect = CGRect(x: liveFaceRect.origin.x,
                              y: 1.0 - liveFaceRect.origin.y - liveFaceRect.height,
                              width: liveFaceRect.width,
                              height: liveFaceRect.height)

        let xPad: CGFloat = 0.08
        let yPad: CGFloat = 0.12
        let paddedRect = liveRect.insetBy(dx: -xPad, dy: -yPad)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))

        let liveFaceImage = crop(image: liveImage, to: paddedRect)

        guard let refLandmarks = referencePhotoStore.landmarks,
              let liveLandmarks = landmarkDetector.landmarkPoints,
              refLandmarks.count == liveLandmarks.count,
              refLandmarks.count >= 3 else {
            return liveFaceImage
        }

        guard let warped = WarpPipeline.run(.init(referenceImage: referenceImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                                   parameters: .init(sourcePoints: refLandmarks, destinationPoints: liveLandmarks),
                                                   outputSize: liveFaceImage.size)) else {
            return liveFaceImage
        }

        let warpedImage = NSImage(cgImage: warped.image, size: liveFaceImage.size)
        let faceRectInCrop = CGRect(origin: .zero, size: liveFaceImage.size)
        let blended = FaceBlendRenderer.blendedImage(base: liveFaceImage,
                                                     overlay: warpedImage,
                                                     faceRect: faceRectInCrop,
                                                     settings: FaceBlendSettings(mode: .overlay, edgeFeather: 20, strength: 0.9)) ?? liveFaceImage

        return FilterPipeline.apply(filter: filter, to: blended)
    }

    private static func frameImage(from sampleBuffer: CMSampleBuffer?) -> NSImage? {
        guard let sampleBuffer else { return nil }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let context = CIContext()
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: ciImage.extent.size)
    }

    private static func crop(image: NSImage, to rect: CGRect) -> NSImage {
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
