import CoreImage
import CoreGraphics
import AppKit
import os.log

/// RAW9 decode pipeline using verified macOS 27 CoreImage APIs.
///
/// Confirmed live symbols:
/// - `CIRAWFilter`
/// - `decoderVersion = .version9`
/// - `boostShadowAmount`, `isHighlightRecoveryEnabled`
/// - `supportedCameraModels(version:)` / `supportedCameraModelsWithVersion`
/// - `filterWithImageURL` / `filterWithCVPixelBuffer`
enum RAW9Processor {

    static let logger = AppLogger.rawProcessor

    enum ProcessError: LocalizedError {
        case unsupportedCameraModel
        case unsupportedDecoderVersion
        case decodeFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedCameraModel: "Camera model not supported by CIRAWFilter."
            case .unsupportedDecoderVersion: "Decoder version unsupported for this RAW source."
            case .decodeFailed: "CIRAWFilter produced no output."
            }
        }
    }

    /// Attempt version-9 decode for a RAW source URL. If v9 is unavailable,
    /// this falls back to the filter’s default newest decoder rather than
    /// producing a broken composite.
    ///
    /// Returns `nil` (rather than throwing `ProcessError`) when the source
    /// cannot be decoded: every call site treats a missing image as "fall
    /// back to the non-RAW path", so a `Result`/throwing API would add
    /// ceremony without changing behavior. `ProcessError` is retained for a
    /// future throwing entry point.
    static func processedImage(for url: URL) -> NSImage? {
        guard let filter = CIRAWFilter(imageURL: url) else {
            logger.warning("CIRAWFilter could not open URL: \(url.path, privacy: .private)")
            return nil
        }

        if !supportsDecoderVersion9(filter: filter) {
            logger.info("RAW source does not support v9 decoder; using default decoder.")
            return renderedImage(from: filter)
        }

        filter.decoderVersion = CIRAWDecoderVersion.version9
        filter.boostShadowAmount = 1.1
        // Deployment floor is macOS 27, so highlight recovery (macOS 26+) is
        // unconditionally available; the availability gate was dead code.
        filter.isHighlightRecoveryEnabled = true

        return renderedImage(from: filter)
    }

    /// Decode from pixel buffer + metadata, when the capture pipeline already
    /// has a CVPixelBuffer-looking RAW frame.
    static func processedImage(pixelBuffer: CVPixelBuffer,
                               properties: [String: Any]? = nil) -> NSImage? {
        guard let filter = CIRAWFilter(cvPixelBuffer: pixelBuffer,
                                       properties: properties ?? [:]) else {
            logger.warning("CIRAWFilter could not initialize from pixel buffer.")
            return nil
        }

        if !supportsDecoderVersion9(filter: filter) {
            logger.info("RAW buffer does not support v9 decoder; using default decoder.")
            return renderedImage(from: filter)
        }

        filter.decoderVersion = CIRAWDecoderVersion.version9
        filter.boostShadowAmount = 1.1
        // Deployment floor is macOS 27, so highlight recovery (macOS 26+) is
        // unconditionally available; the availability gate was dead code.
        filter.isHighlightRecoveryEnabled = true

        return renderedImage(from: filter)
    }

    static let supportedRAWExtensions: Set<String> = [
        "dng", "raw", "arw", "cr2", "cr3", "nef", "orf", "raf", "rw2"
    ]

    /// Returns `true` when `url` has a recognized camera RAW file extension (e.g. `.dng`, `.raw`).
    static func isRAWFile(_ url: URL) -> Bool {
        supportedRAWExtensions.contains(url.pathExtension.lowercased())
    }

    /// Applies the RAW9 tone-mapping, highlight recovery, shadow boost, vibrance,
    /// and luminance sharpening pipeline to any `CIImage`.
    static func applyRAW9ToneMapping(to ciImage: CIImage) -> CIImage {
        let toneMapped = ciImage.applyingFilter("CIHighlightShadowAdjust", parameters: [
            "inputShadowAmount": 0.28,
            "inputHighlightAmount": 0.82
        ])
        let vibrant = toneMapped.applyingFilter("CIVibrance", parameters: [
            "inputAmount": 0.18
        ])
        let contrasted = vibrant.applyingFilter("CIColorControls", parameters: [
            "inputContrast": 1.08,
            "inputBrightness": 0.01,
            "inputSaturation": 1.04
        ])
        return contrasted.applyingFilter("CISharpenLuminance", parameters: [
            "inputSharpness": 0.45,
            "inputRadius": 1.6
        ])
    }

    private static func supportsDecoderVersion9(filter: CIRAWFilter) -> Bool {
        let supported = filter.supportedDecoderVersions
        return supported.contains(CIRAWDecoderVersion.version9)
    }

    private static func renderedImage(from filter: CIRAWFilter) -> NSImage? {
        guard let outputCI = filter.outputImage else {
            logger.warning("CIRAWFilter produced no output image.")
            return nil
        }

        let context = CIContext(options: [.useSoftwareRenderer: false])
        let extent = outputCI.extent
        guard let cgImage = context.createCGImage(outputCI, from: extent) else {
            logger.warning("CIRAWFilter output CGImage creation failed.")
            return nil
        }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        let image = NSImage(size: extent.size)
        image.addRepresentation(rep)
        logger.debug("RAW9 decode produced image size: \(extent.size.width)x\(extent.size.height)")
        return image
    }
}
