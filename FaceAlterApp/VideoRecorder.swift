import AVFoundation
import CoreGraphics
import Foundation
import CoreVideo
import os.log

public actor VideoRecorder {
    private var assetWriter: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var isRecording = false
    private var startTime: CMTime?

    public init() {}

    public func start(outputURL: URL, size: CGSize) {
        guard !isRecording else {
            AppLogger.logWarning(AppLogger.recording, message: "Recording already in progress")
            return
        }

        do {
            try FileManager.default.removeItem(at: outputURL)
        } catch {
            AppLogger.logWarning(AppLogger.recording, message: "Could not remove existing file at \(outputURL.path)")
        }
        
        guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .mp4) else {
            AppLogger.logError(AppLogger.recording, category: "initialization", message: "Failed to create AVAssetWriter at \(outputURL.path)")
            return
        }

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
            AppLogger.recording.debug("Video input added to writer")
        } else {
            AppLogger.logError(AppLogger.recording, category: "inputConfiguration", message: "Cannot add video input to writer")
            return
        }

        if !writer.startWriting() {
            AppLogger.logError(AppLogger.recording, category: "writerInitialization", message: "Failed to start writing: \(writer.error?.localizedDescription ?? "unknown error")")
            return
        }
        writer.startSession(atSourceTime: .zero)

        self.assetWriter = writer
        self.writerInput = input
        self.pixelBufferAdaptor = adaptor
        self.isRecording = true
        self.startTime = nil
        AppLogger.recording.debug("Video recording started")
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

        guard let pixelBuffer = createPixelBuffer(from: image) else {
            AppLogger.logWarning(AppLogger.recording, message: "Failed to create pixel buffer for frame")
            return
        }
        adaptor.append(pixelBuffer, withPresentationTime: actualTime)
    }

    public func stop() async {
        guard isRecording, let writer = assetWriter else { return }
        isRecording = false
        writerInput?.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error {
            AppLogger.logError(AppLogger.recording, category: "finalization", message: "Error finishing write session", error: error)
        } else {
            AppLogger.recording.debug("Video recording finished successfully")
        }
        self.assetWriter = nil
        self.writerInput = nil
        self.pixelBufferAdaptor = nil
    }

    private func createPixelBuffer(from image: CGImage) -> CVPixelBuffer? {
        let width = image.width
        let height = image.height
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            AppLogger.logWarning(AppLogger.recording, message: "CVPixelBufferCreate failed with status \(status)")
            return nil
        }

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
        guard context != nil else {
            CVPixelBufferUnlockBaseAddress(buffer, CVPixelBufferLockFlags(rawValue: 0))
            AppLogger.logWarning(AppLogger.recording, message: "Failed to create CGContext for pixel buffer")
            return nil
        }
        
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(buffer, CVPixelBufferLockFlags(rawValue: 0))

        return buffer
    }
}
