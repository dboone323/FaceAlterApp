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
}

enum FaceBlendRenderer {
    static func blendedImage(base: NSImage,
                             overlay: NSImage,
                             faceRect: CGRect,
                             settings: FaceBlendSettings = FaceBlendSettings()) -> NSImage? {
        guard let baseCG = base.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let overlayCG = overlay.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let size = base.size
        let context = CIContext()

        var baseCI = CIImage(cgImage: baseCG)
        var overlayCI = CIImage(cgImage: overlayCG)
        var maskCI = CIImage(cgImage: featheredFaceMask(size: size, faceRect: faceRect, featherPoints: settings.edgeFeather))

        overlayCI = colorCorrected(overlayCI,
                                   relativeTo: baseCI,
                                   targetRect: faceRect,
                                   settings: settings)

        if settings.strength < 0.98 {
            maskCI = maskCI.applyingFilter("CIColorMatrix",
                                           parameters: [
                                            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: settings.strength)
                                           ])
        }

        let blended = applyBlend(base: baseCI, overlay: overlayCI, mask: maskCI, mode: settings.mode)

        guard let outputCG = context.createCGImage(blended, from: blended.extent) else {
            return nil
        }

        return NSImage(cgImage: outputCG, size: size)
    }

    private static func applyBlend(base: CIImage, overlay: CIImage, mask: CIImage, mode: FaceBlendMode) -> CIImage {
        switch mode {
        case .normal:
            return overlay.applyingFilter("CIBlendWithMask",
                                          parameters: [
                                            "inputBackgroundImage": base,
                                            "inputMaskImage": mask
                                          ])
        case .multiply:
            return overlay.applyingFilter("CIBlendWithMask",
                                          parameters: [
                                            "inputBackgroundImage": base,
                                            "inputMaskImage": mask,
                                            "inputMode": "multiply"
                                          ])
        case .screen:
            return overlay.applyingFilter("CIBlendWithMask",
                                          parameters: [
                                            "inputBackgroundImage": base,
                                            "inputMaskImage": mask,
                                            "inputMode": "screen"
                                          ])
        case .softLight:
            return overlay.applyingFilter("CIBlendWithMask",
                                          parameters: [
                                            "inputBackgroundImage": base,
                                            "inputMaskImage": mask,
                                            "inputMode": "softLight"
                                          ])
        default:
            return overlay.applyingFilter("CIBlendWithMask",
                                          parameters: [
                                            "inputBackgroundImage": base,
                                            "inputMaskImage": mask,
                                            "inputMode": "overlay"
                                          ])
        }
    }

    private static func featheredFaceMask(size: CGSize,
                                          faceRect: CGRect,
                                          featherPoints: CGFloat) -> CGImage {
        let width = Int(size.width)
        let height = Int(size.height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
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

        let mask = context.makeImage()!
        return boxBlur(cgImage: mask, radius: max(1, Int(featherPoints)))
    }

    private static func colorCorrected(_ overlay: CIImage,
                                       relativeTo base: CIImage,
                                       targetRect: CGRect,
                                       settings: FaceBlendSettings) -> CIImage {
        let baseSample = base.cropped(to: targetRect)
        let overlaySample = overlay.cropped(to: targetRect)
        guard let baseMean = meanColor(of: baseSample),
              let overlayMean = meanColor(of: overlaySample) else {
            return overlay
        }

        var colorDr = baseMean.red - overlayMean.red
        var colorDg = baseMean.green - overlayMean.green
        var colorDb = baseMean.blue - overlayMean.blue

        if abs(settings.temperature) > 0.01 {
            let t = settings.temperature
            colorDr += 0.35 * t
            colorDb -= 0.35 * t
        }

        guard abs(colorDr) > 0.005 || abs(colorDg) > 0.005 || abs(colorDb) > 0.005 else {
            var corrected = overlay
            if abs(settings.brightness) > 0.005 || abs(settings.contrast - 1) > 0.005 {
                corrected = corrected.applyingFilter("CIColorControls",
                                                     parameters: [
                                                        "inputBrightness": settings.brightness,
                                                        "inputContrast": settings.contrast
                                                     ])
            }
            return corrected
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

    private static func meanColor(of image: CIImage) -> (red: CGFloat, green: CGFloat, blue: CGFloat)? {
        let extent = image.extent
        let rowBytes = 4 * Int(extent.width)
        let count = rowBytes * Int(extent.height)
        guard let data = calloc(count, 1) else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: data,
                                      width: Int(extent.width),
                                      height: Int(extent.height),
                                      bitsPerComponent: 8,
                                      bytesPerRow: rowBytes,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }

        let ciContext = CIContext()
        guard let cgImage = ciContext.createCGImage(image, from: extent) else { return nil }
        context.draw(cgImage, in: extent)

        let pixels = data.bindMemory(to: UInt8.self, capacity: count)
        var r: UInt64 = 0
        var g: UInt64 = 0
        var b: UInt64 = 0

        for y in 0..<Int(extent.height) {
            for x in 0..<Int(extent.width) {
                let idx = (y * rowBytes) + x * 4
                b += UInt64(pixels[idx])
                g += UInt64(pixels[idx + 1])
                r += UInt64(pixels[idx + 2])
            }
        }

        let total = extent.width * extent.height
        free(data)

        return (red: CGFloat(r) / total / 255,
                green: CGFloat(g) / total / 255,
                blue: CGFloat(b) / total / 255)
    }

    private static func boxBlur(cgImage: CGImage, radius: Int) -> CGImage {
        let width = cgImage.width
        let height = cgImage.height
        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: cgImage.bitsPerComponent,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: cgImage.bitmapInfo.rawValue) else {
            return cgImage
        }

        let filter = CIFilter(name: "CIGaussianBlur")!
        filter.setValue(CIImage(cgImage: cgImage), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)

        let ciContext = CIContext()
        guard let output = filter.outputImage,
              let result = ciContext.createCGImage(output, from: CGRect(x: 0, y: 0, width: width, height: height)) else {
            return cgImage
        }
        return result
    }
}
