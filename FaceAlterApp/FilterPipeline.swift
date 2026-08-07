import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

enum FilterType: String, CaseIterable, Identifiable {
    case none = "None"
    case blur = "Face Blur"
    case warmth = "Warmth"
    case cool = "Cool Tone"
    case contrast = "Contrast Boost"
    case fade = "Faded"
    case raw9 = "RAW 9"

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
            ciImage = ciImage.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 6])
        case .warmth:
            ciImage = ciImage.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6200, y: 35)
            ])
        case .cool:
            ciImage = ciImage.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6800, y: -25)
            ])
        case .contrast:
            ciImage = ciImage.applyingFilter("CIColorControls", parameters: [
                "inputContrast": 1.25,
                "inputBrightness": 0.04,
                "inputSaturation": 1.05
            ])
        case .fade:
            let sepia = ciImage.applyingFilter("CISepiaTone", parameters: ["inputIntensity": 0.12])
            ciImage = sepia.applyingFilter("CIColorControls", parameters: [
                "inputContrast": 0.92,
                "inputBrightness": 0.04
            ])
        case .raw9:
            break
        }

        let context = CIContext()
        guard let outputCG = context.createCGImage(ciImage, from: ciImage.extent) else {
            return image
        }

        let rep = NSBitmapImageRep(cgImage: outputCG)
        let img = NSImage(size: image.size)
        img.addRepresentation(rep)
        return img
    }

    static func processedRAW9Image(for url: URL) -> NSImage? {
        RAW9Processor.processedImage(for: url)
    }
}
