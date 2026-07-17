import AVFoundation
import CoreGraphics
import Foundation
import CoreVideo

public actor VideoRecorder {
    private var assetWriter: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var isRecording = false
    private var startTime: CMTime?

    public init() {}

    public func start(outputURL: URL, size: CGSize) {
        guard !isRecording else { return }

        try? FileManager.default.removeItem(at: outputURL)
        guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .mp4) else { return }

        let width = Int(size.width) & ~1
        let height = Int(size.height) & ~1

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true

        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: pixelBufferAttributes)

        if writer.canAdd(input) {
            writer.add(input)
        } else {
            return
        }

        if !writer.startWriting() {
            return
        }
        writer.startSession(atSourceTime: .zero)

        self.assetWriter = writer
        self.writerInput = input
        self.pixelBufferAdaptor = adaptor
        self.isRecording = true
        self.startTime = nil
    }

    public func append(image: CGImage, at time: CMTime) {
        guard isRecording, let adaptor = pixelBufferAdaptor, let writerInput = writerInput, writerInput.isReadyForMoreMediaData else { return }

        let actualTime: CMTime
        if let start = startTime {
            actualTime = time - start
        } else {
            startTime = time
            actualTime = .zero
        }

        guard let pixelBuffer = createPixelBuffer(from: image) else { return }
        adaptor.append(pixelBuffer, withPresentationTime: actualTime)
    }

    public func stop() async {
        guard isRecording, let writer = assetWriter else { return }
        isRecording = false
        writerInput?.markAsFinished()
        await writer.finishWriting()
        self.assetWriter = nil
        self.writerInput = nil
        self.pixelBufferAdaptor = nil
    }

    private func createPixelBuffer(from image: CGImage) -> CVPixelBuffer? {
        let width = image.width
        let height = image.height
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, CVPixelBufferLockFlags(rawValue: 0))
        let data = CVPixelBufferGetBaseAddress(buffer)
        let context = CGContext(
            data: data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(buffer, CVPixelBufferLockFlags(rawValue: 0))

        return buffer
    }
}
