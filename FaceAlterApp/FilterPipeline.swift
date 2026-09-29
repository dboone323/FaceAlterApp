import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

enum FilterType: String, CaseIterable, Identifiable {
    case none = "None"
    case blur = "Blur"
    case warmth = "Warmth"
    case cool = "Cool Tone"
    case contrast = "Contrast Boost"
    case fade = "Faded"
    case raw9 = "RAW 9"

    var id: String { rawValue }
    var displayName: String { rawValue }
}

struct FilterPipeline {
    /// Shared render context. CIContext compiles its shaders on first use, so
    /// creating a fresh one per call recompiled on every frame. CIContext is
    /// thread-safe for rendering and this struct is stateless, so a single
    /// shared context is sound; `nonisolated(unsafe)` silences the
    /// strict-concurrency check for the non-Sendable class.
    private static nonisolated(unsafe) let sharedContext = CIContext()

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
            // Intentionally a no-op: real RAW9 decoding needs the original
            // file URL (see processedRAW9Image(for:) below), but this function
            // only receives a decoded NSImage. Wiring a RAW9 path through here
            // is deferred rather than guessing at a lossy conversion.
            break
        }

        guard let outputCG = Self.sharedContext.createCGImage(ciImage, from: ciImage.extent) else {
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
