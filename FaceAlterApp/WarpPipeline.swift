import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

@MainActor
final class WarpPipeline: ObservableObject {
    @Published private(set) var isProcessing = false
    @Published var lastWarpedImage: CIImage?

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
