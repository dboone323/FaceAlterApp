import CoreImage
import CoreGraphics
import AppKit

enum FaceBlendMode: String, CaseIterable, Identifiable {
    case normal = "Normal"
    case overlay = "Overlay"
    case multiply = "Multiply"
    case screen = "Screen"
    case softLight = "Soft Light"

    var id: String { rawValue }
}

struct FaceBlendSettings: Sendable {
    var mode: FaceBlendMode = .overlay
    var edgeFeather: CGFloat = 18
    var strength: CGFloat = 0.85
    var brightness: CGFloat = 0
    var contrast: CGFloat = 1
    var temperature: CGFloat = 0
    /// Optional on-device person-segmentation mask (grayscale, white = person).
    /// When provided, the blend mask follows the real head/hair silhouette
    /// instead of the bbox ellipse, killing the "pasted-on" sticker look.
    var segmentationMask: CGImage? = nil
}

enum FaceBlendRenderer {
    nonisolated static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

    static func blendedImage(base: NSImage,
                             overlay: NSImage,
                             faceRect: CGRect,
                             settings: FaceBlendSettings = FaceBlendSettings(),
                             innerLips: [CGPoint]? = nil) -> NSImage? {
        guard let baseCG = base.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let overlayCG = overlay.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let size = CGSize(width: baseCG.width, height: baseCG.height)
        let context = sharedCIContext

        let baseCI = CIImage(cgImage: baseCG)
        var overlayCI = CIImage(cgImage: overlayCG)
        
        // Phase 3 & 1: Generate feathered face mask with optional inner mouth cavity cutout
        let maskCG = featheredFaceMask(size: size, faceRect: faceRect, featherPoints: settings.edgeFeather, innerLips: innerLips)
        var maskCI = CIImage(cgImage: maskCG)

        // Phase 3b: If an on-device person-segmentation mask is available, clip
        // the feathered bbox mask to the real head/hair silhouette. This removes
        // the oval "sticker" edge so the swapped face sits inside the actual
        // head outline (realistic 3D-filter technique).
        if let segCG = settings.segmentationMask {
            let segCI = CIImage(cgImage: segCG)
            let scaleX = size.width / segCI.extent.width
            let scaleY = size.height / segCI.extent.height
            let scaled = segCI.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            let clipped = maskCI.applyingFilter("CIMinimumCompositing",
                                                parameters: [kCIInputBackgroundImageKey: scaled])
            maskCI = clipped
        }

        // Phase 3: Poisson Blending Simulation via Localized Border Ring Color Matching
        let ringCG = borderRingMask(size: size, faceRect: faceRect, featherPoints: settings.edgeFeather)
        let ringCI = CIImage(cgImage: ringCG)
        
        overlayCI = colorCorrected(overlayCI,
                                   relativeTo: baseCI,
                                   targetRect: faceRect,
                                   borderMask: ringCI,
                                   settings: settings)

        // Phase 4: Apply out-of-bounds / user strength fading to mask alpha
        if settings.strength < 0.999 {
            maskCI = maskCI.applyingFilter("CIColorMatrix",
                                           parameters: [
                                            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: settings.strength)
                                           ])
        }

        var blended = applyBlend(base: baseCI, overlay: overlayCI, mask: maskCI, mode: settings.mode)

        // Phase 5: Detail Sharpening & Upscaling
        // Restore fine eyebrow, eyelash, and lip skin textures lost during TPS bilinear interpolation stretching
        let sharpened = blended.applyingFilter("CIUnsharpMask",
                                               parameters: [
                                                "inputRadius": 1.5,
                                                "inputIntensity": 0.8
                                               ])
        
        // Blend sharpened area smoothly within faceRect so surrounding background isn't over-sharpened
        blended = sharpened.applyingFilter("CIBlendWithMask",
                                           parameters: [
                                            "inputBackgroundImage": blended,
                                            "inputMaskImage": maskCI
                                           ])

        guard let outputCG = context.createCGImage(blended, from: CGRect(origin: .zero, size: size)) else {
            return nil
        }

        return NSImage(cgImage: outputCG, size: size)
    }

    private static func featheredFaceMask(size: CGSize,
                                          faceRect: CGRect,
                                          featherPoints: CGFloat,
                                          innerLips: [CGPoint]? = nil) -> CGImage {
        let width = max(1, Int(size.width))
        let height = max(1, Int(size.height))
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: width,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            let provider = CGDataProvider(data: Data(repeating: 0, count: width * height) as CFData)!
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }

        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))

        let ellipseRect = faceRect.insetBy(dx: -featherPoints, dy: -featherPoints * 1.1)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fillEllipse(in: ellipseRect)

        // Subtract inner lips cavity so teeth/dark cavity from base feed show through naturally
        if let innerLips = innerLips, innerLips.count >= 6 {
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            let path = CGMutablePath()
            path.move(to: innerLips[0])
            for pt in innerLips.dropFirst() {
                path.addLine(to: pt)
            }
            path.closeSubpath()
            context.addPath(path)
            context.fillPath()
        }

        let maskImage = context.makeImage()!
        return boxBlur(cgImage: maskImage, radius: max(1, Int(featherPoints)))
    }

    private static func borderRingMask(size: CGSize,
                                       faceRect: CGRect,
                                       featherPoints: CGFloat) -> CGImage {
        let width = max(1, Int(size.width))
        let height = max(1, Int(size.height))
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: width,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            let provider = CGDataProvider(data: Data(repeating: 0, count: width * height) as CFData)!
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }

        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))

        // Outer boundary ring around face mask edge
        let outerRect = faceRect.insetBy(dx: -featherPoints * 1.5, dy: -featherPoints * 1.6)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fillEllipse(in: outerRect)

        let innerRect = faceRect.insetBy(dx: featherPoints * 0.5, dy: featherPoints * 0.5)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fillEllipse(in: innerRect)

        let ringImage = context.makeImage()!
        return boxBlur(cgImage: ringImage, radius: max(1, Int(featherPoints * 0.5)))
    }

    private static func colorCorrected(_ overlay: CIImage,
                                       relativeTo base: CIImage,
                                       targetRect: CGRect,
                                       borderMask: CIImage,
                                       settings: FaceBlendSettings) -> CIImage {
        // Sample base skin vs overlay boundary ring to simulate Poisson gradient matching
        guard let baseMean = meanColor(of: base, maskedBy: borderMask),
              let overlayMean = meanColor(of: overlay, maskedBy: borderMask) else {
            return overlay
        }

        var colorDr = baseMean.red - overlayMean.red
        let colorDg = baseMean.green - overlayMean.green
        var colorDb = baseMean.blue - overlayMean.blue

        if abs(settings.temperature) > 0.01 {
            let t = settings.temperature
            colorDr += 0.35 * t
            colorDb -= 0.35 * t
        }

        var corrected = overlay.applyingFilter("CIColorMatrix",
                                               parameters: [
                                                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                                                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                                                "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                                                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                                                "inputBiasVector": CIVector(x: colorDr, y: colorDg, z: colorDb, w: 0)
                                               ])

        if abs(settings.brightness) > 0.005 || abs(settings.contrast - 1) > 0.005 {
            corrected = corrected.applyingFilter("CIColorControls",
                                                 parameters: [
                                                    "inputBrightness": settings.brightness,
                                                    "inputContrast": settings.contrast
                                                 ])
        }

        return corrected
    }

    private static func meanColor(of image: CIImage, maskedBy maskImage: CIImage) -> (red: CGFloat, green: CGFloat, blue: CGFloat)? {
        let extent = image.extent
        guard extent.width > 1, extent.height > 1 else { return nil }

        let masked = image.applyingFilter("CIMultiplyCompositing",
                                          parameters: [
                                            "inputBackgroundImage": maskImage
                                          ])
        
        guard let areaFilter = CIFilter(name: "CIAreaAverage") else { return nil }
        areaFilter.setValue(masked, forKey: kCIInputImageKey)
        areaFilter.setValue(CIVector(cgRect: extent), forKey: kCIInputExtentKey)
        guard let outputImage = areaFilter.outputImage else { return nil }
        
        let context = sharedCIContext
        var bitmap = [UInt8](repeating: 0, count: 4)
        context.render(outputImage,
                       toBitmap: &bitmap,
                       rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
        
        guard let maskAreaFilter = CIFilter(name: "CIAreaAverage") else { return nil }
        maskAreaFilter.setValue(maskImage, forKey: kCIInputImageKey)
        maskAreaFilter.setValue(CIVector(cgRect: extent), forKey: kCIInputExtentKey)
        guard let maskOutput = maskAreaFilter.outputImage else { return nil }
        
        var maskBitmap = [UInt8](repeating: 0, count: 4)
        context.render(maskOutput,
                       toBitmap: &maskBitmap,
                       rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
        
        let maskAverage = CGFloat(maskBitmap[0]) / 255.0
        guard maskAverage > 0.005 else {
            return (red: CGFloat(bitmap[0]) / 255.0,
                    green: CGFloat(bitmap[1]) / 255.0,
                    blue: CGFloat(bitmap[2]) / 255.0)
        }
        
        return (red: (CGFloat(bitmap[0]) / 255.0) / maskAverage,
                green: (CGFloat(bitmap[1]) / 255.0) / maskAverage,
                blue: (CGFloat(bitmap[2]) / 255.0) / maskAverage)
    }

    private static func applyBlend(base: CIImage, overlay: CIImage, mask: CIImage, mode: FaceBlendMode) -> CIImage {
        // CIBlendWithMask has no blend-mode parameter. To honor the selected
        // mode we first combine overlay+base with the matching blend-mode filter,
        // then composite that result over the base through the feathered mask.
        let combined: CIImage
        switch mode {
        case .normal:
            combined = overlay
        case .multiply:
            combined = overlay.applyingFilter("CIMultiplyBlendMode",
                                              parameters: [kCIInputBackgroundImageKey: base])
        case .screen:
            combined = overlay.applyingFilter("CIScreenBlendMode",
                                              parameters: [kCIInputBackgroundImageKey: base])
        case .softLight:
            combined = overlay.applyingFilter("CISoftLightBlendMode",
                                              parameters: [kCIInputBackgroundImageKey: base])
        case .overlay:
            combined = overlay.applyingFilter("CIOverlayBlendMode",
                                              parameters: [kCIInputBackgroundImageKey: base])
        }

        return combined.applyingFilter("CIBlendWithMask",
                                       parameters: [
                                        "inputBackgroundImage": base,
                                        "inputMaskImage": mask
                                       ])
    }

    private static func boxBlur(cgImage: CGImage, radius: Int) -> CGImage {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            return cgImage
        }
        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        // Validate that a bitmap context can be created for this image's
        // color space / pixel layout before running the CI blur path.
        guard CGContext(data: nil,
                        width: width,
                        height: height,
                        bitsPerComponent: cgImage.bitsPerComponent,
                        bytesPerRow: 0,
                        space: colorSpace,
                        bitmapInfo: cgImage.bitmapInfo.rawValue) != nil else {
            return cgImage
        }

        let filter = CIFilter(name: "CIGaussianBlur")!
        filter.setValue(CIImage(cgImage: cgImage), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)

        guard let output = filter.outputImage,
              let result = sharedCIContext.createCGImage(output, from: CGRect(x: 0, y: 0, width: width, height: height)) else {
            return cgImage
        }
        return result
    }
}