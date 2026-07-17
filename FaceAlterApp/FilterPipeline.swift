import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

enum FilterType: String, CaseIterable, Identifiable {
    case none = "None"
    case blur = "Blur"
    case pixelate = "Pixelate"
    case brightness = "Brightness"
    case contrast = "Contrast"
    case vintage = "Vintage"

    var id: String { rawValue }
    var displayName: String { rawValue }
}

struct FilterPipeline {
    static func apply(filter: FilterType, to image: NSImage) -> NSImage? {
        guard let tiffData = image.tiffRepresentation,
              let bitmapImage = NSBitmapImageRep(data: tiffData),
              let cgImage = bitmapImage.cgImage else {
            return image
        }

        var ciImage = CIImage(cgImage: cgImage)

        switch filter {
        case .none:
            break
        case .blur:
            ciImage = ciImage.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 8])
        case .pixelate:
            ciImage = ciImage.applyingFilter("CIPixelate", parameters: ["inputScale": 12])
        case .brightness:
            ciImage = ciImage.applyingFilter("CIColorControls", parameters: ["inputBrightness": 0.25])
        case .contrast:
            ciImage = ciImage.applyingFilter("CIColorControls", parameters: ["inputContrast": 1.4])
        case .vintage:
            ciImage = ciImage.applyingFilter("CIPhotoEffectProcess", parameters: [:])
        }

        let context = CIContext()
        guard let outputCG = context.createCGImage(ciImage, from: ciImage.extent) else {
            return image
        }

        return NSImage(cgImage: outputCG, size: image.size)
    }
}
