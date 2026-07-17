import Foundation

struct WarpJob: Sendable {
    let referenceImage: CGImage
    let parameters: TPSWarpParameters
    let outputSize: CGSize
}

struct WarpResult: Sendable {
    let image: CGImage
}

final class WarpPipeline: @unchecked Sendable {
    static func run(_ job: WarpJob) -> WarpResult? {
        let width = Int(job.outputSize.width)
        let height = Int(job.outputSize.height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }

        context.interpolationQuality = .high
        context.draw(job.referenceImage, in: CGRect(origin: .zero, size: job.outputSize))

        guard let output = context.makeImage() else { return nil }
        return WarpResult(image: output)
    }
}
