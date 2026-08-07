import AVFoundation
import CoreGraphics
import Foundation
import CoreVideo
import os.log

public actor VideoRecorder {
    private var assetWriter: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    /// macOS 27 replacement for `AVAssetWriterInputPixelBufferAdaptor`. Obtained
    /// from `AVAssetWriter.inputPixelBufferReceiver(for:pixelBufferAttributes:)`
    /// and used for the async `append(_:with:)` path, which supplies the
    /// backpressure that `isReadyForMoreMediaData` polling used to provide.
    private var pixelBufferReceiver: AVAssetWriterInput.PixelBufferReceiver?
    private var isRecording = false
    private var startTime: CMTime?
    /// Even-aligned output dimensions fixed at `start(...)`. Every appended
    /// frame is rendered INTO a buffer of exactly this size so the pixel
    /// buffers always match the receiver's creation attributes (feeding e.g.
    /// non-640x480 frames to a 640x480 receiver corrupts/drops frames
    /// silently).
    private var outputWidth = 0
    private var outputHeight = 0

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

        // `inputPixelBufferReceiver(for:...)` both registers the input with the
        // writer and vends the receiver, replacing the old
        // `writer.add(input)` + `AVAssetWriterInputPixelBufferAdaptor` pair.
        let attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: width, height: height)
        )
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)

        do {
            try writer.start()
        } catch {
            AppLogger.logError(AppLogger.recording, category: "writerInitialization", message: "Failed to start writing", error: error)
            return
        }
        writer.startSession(atSourceTime: .zero)

        self.assetWriter = writer
        self.writerInput = input
        self.pixelBufferReceiver = receiver
        self.isRecording = true
        self.startTime = nil
        self.outputWidth = width
        self.outputHeight = height
        AppLogger.recording.debug("Video recording started")
    }

    public func append(image: CGImage, at time: CMTime) async {
        guard isRecording, let receiver = pixelBufferReceiver else { return }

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

        // The async append suspends until the writer is ready, so there is no
        // `isReadyForMoreMediaData` poll and no silently-dropped frame.
        do {
            try await receiver.append(pixelBuffer, with: actualTime)
        } catch {
            AppLogger.logError(AppLogger.recording, category: "append", message: "Failed to append frame", error: error)
        }
    }

    public func stop() async {
        guard isRecording, let writer = assetWriter else { return }
        isRecording = false
        pixelBufferReceiver?.finish()
        await writer.finishWriting()
        if let error = writer.error {
            AppLogger.logError(AppLogger.recording, category: "finalization", message: "Error finishing write session", error: error)
        } else {
            AppLogger.recording.debug("Video recording finished successfully")
        }
        self.assetWriter = nil
        self.writerInput = nil
        self.pixelBufferReceiver = nil
    }

    /// Renders `image` into a freshly allocated buffer at the fixed output size
    /// and hands back an immutable buffer ready for the receiver.
    private func createPixelBuffer(from image: CGImage) -> CVReadOnlyPixelBuffer? {
        // Always allocate at the FIXED output size set in start(...), then draw
        // the incoming frame (any resolution) scaled to fill it. This guarantees
        // every appended buffer matches the receiver's creation attributes.
        let width = outputWidth > 0 ? outputWidth : image.width
        let height = outputHeight > 0 ? outputHeight : image.height

        let attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: width, height: height)
        )

        var mutableBuffer: CVMutablePixelBuffer
        do {
            mutableBuffer = try CVMutablePixelBuffer(attributes)
        } catch {
            AppLogger.logError(AppLogger.recording, category: "pixelBuffer", message: "CVMutablePixelBuffer allocation failed", error: error)
            return nil
        }

        // `accessUnsafeMutableRawPlaneBytes` handles the base-address lock/unlock
        // that CVPixelBufferLockBaseAddress used to do by hand.
        let drew = mutableBuffer.accessUnsafeMutableRawPlaneBytes { planes -> Bool in
            guard let plane = planes.first, let base = plane.bytes.baseAddress else { return false }
            guard let context = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: plane.properties.bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) else {
                return false
            }

            // Clear then draw the frame scaled to fit the output rectangle so
            // there is never a stale/garbage border and the aspect is preserved.
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            let srcW = CGFloat(image.width), srcH = CGFloat(image.height)
            let dstW = CGFloat(width), dstH = CGFloat(height)
            let scale = min(dstW / srcW, dstH / srcH)
            let dw = srcW * scale, dh = srcH * scale
            let drawRect = CGRect(x: (dstW - dw) / 2, y: (dstH - dh) / 2, width: dw, height: dh)
            context.draw(image, in: drawRect)
            return true
        }

        guard drew else {
            AppLogger.logWarning(AppLogger.recording, message: "Failed to create CGContext for pixel buffer")
            return nil
        }

        return CVReadOnlyPixelBuffer(consume mutableBuffer)
    }
}
