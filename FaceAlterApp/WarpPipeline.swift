import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

@MainActor
final class WarpPipeline: ObservableObject {
    @Published private(set) var isProcessing = false
    @Published var lastWarpedImage: CIImage?

    struct Input: Sendable {
        let referenceImage: CGImage?
        let parameters: TPSWarpParameters
        let outputSize: CGSize
    }

    struct Output: Sendable {
        let image: CGImage
    }

    nonisolated static func run(_ input: Input) -> Output? {
        guard let referenceImage = input.referenceImage else { return nil }
        
        let refWidth = CGFloat(referenceImage.width)
        let refHeight = CGFloat(referenceImage.height)
        
        // Scale landmarks from normalized coordinates to pixel coordinates
        let srcPixels = input.parameters.sourcePoints.map {
            CGPoint(x: $0.x * refWidth, y: $0.y * refHeight)
        }
        
        let destWidth = input.outputSize.width
        let destHeight = input.outputSize.height
        let destPixels = input.parameters.destinationPoints.map {
            CGPoint(x: $0.x * destWidth, y: $0.y * destHeight)
        }
        
        // Compute TPS warping coefficients
        guard let coefficients = try? TPSWarp.computeCoefficients(from: srcPixels, to: destPixels) else {
            return Output(image: referenceImage)
        }
        
        // Get raw reference image bytes
        guard let provider = referenceImage.dataProvider,
              let refData = provider.data,
              let refBytes = CFDataGetBytePtr(refData) else {
            return Output(image: referenceImage)
        }
        
        let bytesPerPixel = referenceImage.bitsPerPixel / 8
        let bytesPerRow = referenceImage.bytesPerRow
        let refWidthInt = Int(refWidth)
        let refHeightInt = Int(refHeight)
        
        let destWidthInt = Int(destWidth)
        let destHeightInt = Int(destHeight)
        
        // Allocate target pixel buffer
        var destBytes = [UInt8](repeating: 0, count: destWidthInt * destHeightInt * 4)
        
        // Warping pixel loop (backward mapping)
        for y in 0..<destHeightInt {
            for x in 0..<destWidthInt {
                // Map top-left (x, y) to bottom-left (tx, ty) for evaluation
                let tx = CGFloat(x)
                let ty = destHeight - CGFloat(y)
                
                let srcPoint = TPSWarp.evaluate(at: CGPoint(x: tx, y: ty), coefficients: coefficients)
                
                // Map bottom-left source (su, sv) to top-left image coordinate (su, refHeight - sv)
                let su = Double(srcPoint.x)
                let sv = Double(refHeight - srcPoint.y)
                
                let (r, g, b, a) = sampleBilinear(
                    bytes: refBytes,
                    x: su,
                    y: sv,
                    width: refWidthInt,
                    height: refHeightInt,
                    bytesPerRow: bytesPerRow,
                    bytesPerPixel: bytesPerPixel
                )
                
                let destIndex = (y * destWidthInt + x) * 4
                destBytes[destIndex] = r
                destBytes[destIndex + 1] = g
                destBytes[destIndex + 2] = b
                destBytes[destIndex + 3] = a
            }
        }
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        
        guard let destDataProvider = CGDataProvider(data: Data(destBytes) as CFData),
              let warpedCGImage = CGImage(
                width: destWidthInt,
                height: destHeightInt,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: destWidthInt * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: destDataProvider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return Output(image: referenceImage)
        }
        
        return Output(image: warpedCGImage)
    }

    nonisolated private static func sampleBilinear(
        bytes: UnsafePointer<UInt8>,
        x: Double,
        y: Double,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        bytesPerPixel: Int
    ) -> (UInt8, UInt8, UInt8, UInt8) {
        let x0 = Int(floor(x))
        let y0 = Int(floor(y))
        let x1 = max(0, min(x0 + 1, width - 1))
        let y1 = max(0, min(y0 + 1, height - 1))
        let rx0 = max(0, min(x0, width - 1))
        let ry0 = max(0, min(y0, height - 1))
        
        let dx = x - Double(x0)
        let dy = y - Double(y0)
        
        func getPixel(_ px: Int, _ py: Int) -> (Double, Double, Double, Double) {
            let idx = py * bytesPerRow + px * bytesPerPixel
            return (Double(bytes[idx]), Double(bytes[idx + 1]), Double(bytes[idx + 2]), Double(bytes[idx + 3]))
        }
        
        let p00 = getPixel(rx0, ry0)
        let p10 = getPixel(x1, ry0)
        let p01 = getPixel(rx0, y1)
        let p11 = getPixel(x1, y1)
        
        let r = p00.0 * (1.0 - dx) * (1.0 - dy) + p10.0 * dx * (1.0 - dy) + p01.0 * (1.0 - dx) * dy + p11.0 * dx * dy
        let g = p00.1 * (1.0 - dx) * (1.0 - dy) + p10.1 * dx * (1.0 - dy) + p01.1 * (1.0 - dx) * dy + p11.1 * dx * dy
        let b = p00.2 * (1.0 - dx) * (1.0 - dy) + p10.2 * dx * (1.0 - dy) + p01.2 * (1.0 - dx) * dy + p11.2 * dx * dy
        let a = p00.3 * (1.0 - dx) * (1.0 - dy) + p10.3 * dx * (1.0 - dy) + p01.3 * (1.0 - dx) * dy + p11.3 * dx * dy
        
        return (
            UInt8(max(0.0, min(255.0, r))),
            UInt8(max(0.0, min(255.0, g))),
            UInt8(max(0.0, min(255.0, b))),
            UInt8(max(0.0, min(255.0, a)))
        )
    }

    private let context = CIContext()

    func run() async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false }

        lastWarpedImage = nil
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        lastWarpedImage = placeholderWarp()
    }

    private func placeholderWarp() -> CIImage {
        let size = CGSize(width: 640, height: 480)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))
        }

        context.setFillColor(NSColor.lightGray.cgColor)
        context.fill(CGRect(origin: .zero, size: size))

        guard let cgImage = context.makeImage() else {
            return CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))
        }
        return CIImage(cgImage: cgImage)
    }
}
