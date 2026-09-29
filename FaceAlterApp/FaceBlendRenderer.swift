import CoreImage
import CoreGraphics
import AppKit

enum FaceBlendMode: String, CaseIterable, Identifiable {
    case normal = "Normal"
    case overlay = "Overlay"
    case multiply = "Multiply"
    case screen = "Screen"
    case softLight = "Soft Light"
    case isolateSubject = "Isolate Subject"
    case blurBackground = "Blur Background"

    var id: String { rawValue }
}

struct FaceBlendSettings: Sendable {
    var mode: FaceBlendMode = .overlay
    var edgeFeather: CGFloat = 18
    var strength: CGFloat = 0.85
    var brightness: CGFloat = 0
    var contrast: CGFloat = 1
    var temperature: CGFloat = 0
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
        let overlayCI = CIImage(cgImage: overlayCG)

        switch settings.mode {
        case .isolateSubject, .blurBackground:
            return blendedSubjectImage(base: baseCI,
                                       overlay: overlayCI,
                                       faceRect: faceRect,
                                       size: size,
                                       settings: settings,
                                       innerLips: innerLips)
        default:
            break
        }

        guard let maskCG = featheredFaceMask(size: size, faceRect: faceRect, featherPoints: settings.edgeFeather, innerLips: innerLips) else {
            // No mask could be built — return the base frame unmodified rather
            // than blending with a corrupt mask or crashing.
            return base
        }
        var maskCI = CIImage(cgImage: maskCG)

        if let segCG = settings.segmentationMask {
            let segCI = CIImage(cgImage: segCG)
            let scaleX = size.width / segCI.extent.width
            let scaleY = size.height / segCI.extent.height
            let scaled = segCI.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            let clipped = maskCI.applyingFilter("CIMinimumCompositing",
                                                parameters: [kCIInputBackgroundImageKey: scaled])
            maskCI = clipped
        }

        let corrected: CIImage
        if let ringCG = borderRingMask(size: size, faceRect: faceRect, featherPoints: settings.edgeFeather) {
            corrected = colorCorrected(overlayCI,
                                       relativeTo: baseCI,
                                       targetRect: faceRect,
                                       borderMask: CIImage(cgImage: ringCG),
                                       settings: settings)
        } else {
            // No ring mask — skip color correction rather than crashing.
            corrected = overlayCI
        }

        if settings.strength < 0.999 {
            maskCI = maskCI.applyingFilter("CIColorMatrix",
                                           parameters: [
                                            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: settings.strength)
                                           ])
        }

        var blended = applyBlend(base: baseCI, overlay: corrected, mask: maskCI, mode: settings.mode)

        let sharpened = blended.applyingFilter("CIUnsharpMask",
                                               parameters: [
                                                "inputRadius": 1.5,
                                                "inputIntensity": 0.8
                                               ])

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

    private static func blendedSubjectImage(base: CIImage,
                                            overlay: CIImage,
                                            faceRect: CGRect,
                                            size: CGSize,
                                            settings: FaceBlendSettings,
                                            innerLips: [CGPoint]? = nil) -> NSImage? {
        guard let personMask = settings.segmentationMask else {
            guard let output = sharedCIContext.createCGImage(base, from: CGRect(origin: .zero, size: size)) else { return nil }
            return NSImage(cgImage: output, size: size)
        }

        let segCI = CIImage(cgImage: personMask)
        let scaleX = size.width / segCI.extent.width
        let scaleY = size.height / segCI.extent.height
        let scaledMask = segCI.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let background = base.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 14])
        let composite: CIImage

        switch settings.mode {
        case .blurBackground:
            let personLayer = base.applyingFilter("CIBlendWithMask",
                                                  parameters: [
                                                    "inputBackgroundImage": background,
                                                    "inputMaskImage": scaledMask
                                                  ])
            if let faceMaskCG = featheredFaceMask(size: size, faceRect: faceRect, featherPoints: settings.edgeFeather, innerLips: innerLips) {
                let faceMaskCI = CIImage(cgImage: faceMaskCG)
                let pixelFace = overlay.applyingFilter("CIColorMatrix",
                                                        parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: settings.strength)])
                composite = pixelFace.applyingFilter("CIBlendWithMask",
                                                      parameters: [
                                                        "inputBackgroundImage": personLayer,
                                                        "inputMaskImage": faceMaskCI
                                                      ])
            } else {
                // No face mask — keep the person/blurred-background composite
                // without the face overlay rather than crashing.
                composite = personLayer
            }
        case .isolateSubject:
            composite = base.applyingFilter("CIBlendWithMask",
                                            parameters: [
                                              "inputBackgroundImage": background,
                                              "inputMaskImage": scaledMask
                                            ])
        default:
            composite = base
        }

        guard let outputCG = sharedCIContext.createCGImage(composite, from: CGRect(origin: .zero, size: size)) else {
            return nil
        }
        return NSImage(cgImage: outputCG, size: size)
    }

    private static func featheredFaceMask(size: CGSize,
                                          faceRect: CGRect,
                                          featherPoints: CGFloat,
                                          innerLips: [CGPoint]? = nil) -> CGImage? {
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
            // Degrade: no drawing context — fall back to a zero (fully
            // transparent) mask instead of crashing. If even that can't be
            // built, return nil so the caller shows the base image unmodified.
            guard let provider = CGDataProvider(data: Data(repeating: 0, count: width * height) as CFData),
                  let blank = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                return nil
            }
            return blank
        }

        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))

        let ellipseRect = faceRect.insetBy(dx: -featherPoints, dy: -featherPoints * 1.1)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fillEllipse(in: ellipseRect)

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

        guard let maskImage = context.makeImage() else { return nil }
        return boxBlur(cgImage: maskImage, radius: max(1, Int(featherPoints)))
    }

    private static func borderRingMask(size: CGSize,
                                       faceRect: CGRect,
                                       featherPoints: CGFloat) -> CGImage? {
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
            // Degrade: no drawing context — fall back to a zero (fully
            // transparent) ring instead of crashing. If even that can't be
            // built, return nil so the caller skips color correction.
            guard let provider = CGDataProvider(data: Data(repeating: 0, count: width * height) as CFData),
                  let blank = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                return nil
            }
            return blank
        }

        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))

        let outerRect = faceRect.insetBy(dx: -featherPoints * 1.5, dy: -featherPoints * 1.6)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fillEllipse(in: outerRect)

        let innerRect = faceRect.insetBy(dx: featherPoints * 0.5, dy: featherPoints * 0.5)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fillEllipse(in: innerRect)

        guard let ringImage = context.makeImage() else { return nil }
        return boxBlur(cgImage: ringImage, radius: max(1, Int(featherPoints * 0.5)))
    }

    private static func colorCorrected(_ overlay: CIImage,
                                       relativeTo base: CIImage,
                                       targetRect: CGRect,
                                       borderMask: CIImage,
                                       settings: FaceBlendSettings) -> CIImage {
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
        let foreground: CIImage
        switch mode {
        case .normal:
            foreground = overlay
        case .multiply:
            foreground = overlay.applyingFilter("CIMultiplyBlendMode",
                                                parameters: [kCIInputBackgroundImageKey: base])
        case .screen:
            foreground = overlay.applyingFilter("CIScreenBlendMode",
                                                parameters: [kCIInputBackgroundImageKey: base])
        case .softLight:
            foreground = overlay.applyingFilter("CISoftLightBlendMode",
                                                parameters: [kCIInputBackgroundImageKey: base])
        case .overlay:
            foreground = overlay.applyingFilter("CIOverlayBlendMode",
                                                parameters: [kCIInputBackgroundImageKey: base])
        case .isolateSubject, .blurBackground:
            foreground = base
        }

        return foreground.applyingFilter("CIBlendWithMask",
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
        guard CGContext(data: nil,
                        width: width,
                        height: height,
                        bitsPerComponent: cgImage.bitsPerComponent,
                        bytesPerRow: 0,
                        space: colorSpace,
                        bitmapInfo: cgImage.bitmapInfo.rawValue) != nil else {
            return cgImage
        }

        guard let filter = CIFilter(name: "CIGaussianBlur") else { return cgImage }
        filter.setValue(CIImage(cgImage: cgImage), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)

        guard let output = filter.outputImage,
              let result = sharedCIContext.createCGImage(output, from: CGRect(x: 0, y: 0, width: width, height: height)) else {
            return cgImage
        }
        return result
    }
}
