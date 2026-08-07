import XCTest
import AppKit
import CoreGraphics
import CoreVideo
import CoreMedia
import Vision
@testable import FaceAlterApp

/// Real object factories for tests. These build genuine CoreGraphics/CoreMedia
/// objects (not mocks) so the code under test runs its true pixel/sample paths.
enum TestFactory {

    /// A solid-color RGBA NSImage backed by a real CGImage.
    static func image(width: Int = 64, height: Int = 64, color: NSColor = .red) -> NSImage {
        let cg = cgImage(width: width, height: height, color: color)
        return NSImage(cgImage: cg, size: CGSize(width: width, height: height))
    }

    /// A solid-color RGBA CGImage.
    static func cgImage(width: Int = 64, height: Int = 64, color: NSColor = .red) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil,
                            width: width,
                            height: height,
                            bitsPerComponent: 8,
                            bytesPerRow: width * 4,
                            space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(color.usingColorSpace(.deviceRGB)!.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    /// A real CVPixelBuffer wrapped in a real CMSampleBuffer (32BGRA).
    static func sampleBuffer(width: Int = 64, height: Int = 64) -> CMSampleBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        let pixelBuffer = pb!

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(data: base,
                                width: width,
                                height: height,
                                bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            ctx?.setFillColor(NSColor.blue.cgColor)
            ctx?.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var formatDesc: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                     imageBuffer: pixelBuffer,
                                                     formatDescriptionOut: &formatDesc)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: .zero,
                                        decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                           imageBuffer: pixelBuffer,
                                           dataReady: true,
                                           makeDataReadyCallback: nil,
                                           refcon: nil,
                                           formatDescription: formatDesc!,
                                           sampleTiming: &timing,
                                           sampleBufferOut: &sampleBuffer)
        return sampleBuffer!
    }

    /// A real CMSampleBuffer whose pixels are the given CGImage (32BGRA). Used to
    /// drive sample-buffer code paths with genuine face pixels.
    static func sampleBuffer(from cgImage: CGImage) -> CMSampleBuffer {
        let width = cgImage.width, height = cgImage.height
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        let pixelBuffer = pb!

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(data: base,
                                width: width,
                                height: height,
                                bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            ctx?.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var formatDesc: CMFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                     imageBuffer: pixelBuffer,
                                                     formatDescriptionOut: &formatDesc)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: .zero,
                                        decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                           imageBuffer: pixelBuffer,
                                           dataReady: true,
                                           makeDataReadyCallback: nil,
                                           refcon: nil,
                                           formatDescription: formatDesc!,
                                           sampleTiming: &timing,
                                           sampleBufferOut: &sampleBuffer)
        return sampleBuffer!
    }

    /// Writes a real PNG to a temp file and returns its URL. Caller owns cleanup.
    static func writePNG(width: Int = 120, height: Int = 120, color: NSColor = .orange) -> URL {
        let cg = cgImage(width: width, height: height, color: color)
        let rep = NSBitmapImageRep(cgImage: cg)
        let data = rep.representation(using: .png, properties: [:])!
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("facealter-test-\(UUID().uuidString).png")
        try! data.write(to: url)
        return url
    }

    /// Draws a synthetic but realistically-proportioned frontal face intended to
    /// be recognizable by Apple's Vision landmark detector. Rendered with soft
    /// gradients and anatomically-placed features. This is a real image run
    /// through real Vision — not a mock observation. Detection is still
    /// environment/model-dependent; callers must handle a nil result honestly.
    static func faceCGImage(width: Int = 600, height: Int = 600) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        let w = CGFloat(width), h = CGFloat(height)

        // Neutral studio background.
        ctx.setFillColor(NSColor(white: 0.80, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Neck.
        ctx.setFillColor(NSColor(red: 0.90, green: 0.74, blue: 0.63, alpha: 1).cgColor)
        ctx.fill(CGRect(x: w*0.40, y: 0, width: w*0.20, height: h*0.30))

        // Face oval with radial shading (brighter center, darker jaw).
        let faceRect = CGRect(x: w*0.26, y: h*0.16, width: w*0.48, height: h*0.68)
        ctx.saveGState()
        ctx.addPath(CGPath(ellipseIn: faceRect, transform: nil)); ctx.clip()
        let skinCenter = NSColor(red: 0.99, green: 0.87, blue: 0.78, alpha: 1).cgColor
        let skinEdge = NSColor(red: 0.86, green: 0.68, blue: 0.57, alpha: 1).cgColor
        let rgrad = CGGradient(colorsSpace: cs, colors: [skinCenter, skinEdge] as CFArray,
                               locations: [0, 1])!
        ctx.drawRadialGradient(rgrad,
                               startCenter: CGPoint(x: faceRect.midX, y: faceRect.midY),
                               startRadius: 0,
                               endCenter: CGPoint(x: faceRect.midX, y: faceRect.midY),
                               endRadius: faceRect.width*0.65,
                               options: [.drawsAfterEndLocation])
        ctx.restoreGState()

        // Coordinates: Core Graphics origin is bottom-left. Place eyes on the
        // horizontal mid-line of the face, mouth ~1/3 up from chin.
        let eyeY = faceRect.midY + faceRect.height*0.08
        let eyeDX = faceRect.width*0.20
        let leftEyeC = CGPoint(x: faceRect.midX - eyeDX, y: eyeY)
        let rightEyeC = CGPoint(x: faceRect.midX + eyeDX, y: eyeY)
        let eyeW = faceRect.width*0.22, eyeH = faceRect.height*0.09

        // Eye sockets (subtle shadow).
        ctx.setFillColor(NSColor(red: 0.82, green: 0.64, blue: 0.54, alpha: 0.6).cgColor)
        for c in [leftEyeC, rightEyeC] {
            ctx.fillEllipse(in: CGRect(x: c.x-eyeW*0.62, y: c.y-eyeH*0.7, width: eyeW*1.24, height: eyeH*1.5))
        }

        func drawEye(_ c: CGPoint) {
            // Sclera.
            ctx.setFillColor(NSColor(white: 0.98, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x-eyeW/2, y: c.y-eyeH/2, width: eyeW, height: eyeH))
            // Iris (radial brown).
            let iris = min(eyeW, eyeH*1.6)*0.5
            ctx.saveGState()
            ctx.addPath(CGPath(ellipseIn: CGRect(x: c.x-iris, y: c.y-iris, width: iris*2, height: iris*2), transform: nil))
            ctx.clip()
            let irisG = CGGradient(colorsSpace: cs,
                                   colors: [NSColor(red: 0.45, green: 0.30, blue: 0.15, alpha: 1).cgColor,
                                            NSColor(red: 0.20, green: 0.12, blue: 0.05, alpha: 1).cgColor] as CFArray,
                                   locations: [0, 1])!
            ctx.drawRadialGradient(irisG, startCenter: c, startRadius: 0, endCenter: c, endRadius: iris, options: [])
            ctx.restoreGState()
            // Pupil + catchlight.
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x-iris*0.45, y: c.y-iris*0.45, width: iris*0.9, height: iris*0.9))
            ctx.setFillColor(NSColor(white: 1, alpha: 0.9).cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x-iris*0.15+iris*0.25, y: c.y+iris*0.15, width: iris*0.3, height: iris*0.3))
            // Upper eyelid line.
            ctx.setStrokeColor(NSColor(white: 0.2, alpha: 0.8).cgColor)
            ctx.setLineWidth(w*0.006)
            ctx.strokeEllipse(in: CGRect(x: c.x-eyeW/2, y: c.y-eyeH/2, width: eyeW, height: eyeH))
        }
        drawEye(leftEyeC)
        drawEye(rightEyeC)

        // Eyebrows above eyes.
        ctx.setFillColor(NSColor(red: 0.30, green: 0.20, blue: 0.12, alpha: 1).cgColor)
        for c in [leftEyeC, rightEyeC] {
            ctx.fill(CGRect(x: c.x-eyeW*0.55, y: c.y+eyeH*0.9, width: eyeW*1.1, height: h*0.015))
        }

        // Nose: bridge shadow + tip highlight, ending above the mouth.
        let noseTopY = eyeY - faceRect.height*0.02
        let noseBotY = faceRect.midY - faceRect.height*0.16
        ctx.setStrokeColor(NSColor(red: 0.80, green: 0.60, blue: 0.50, alpha: 0.8).cgColor)
        ctx.setLineWidth(w*0.012)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: faceRect.midX - w*0.01, y: noseTopY))
        ctx.addLine(to: CGPoint(x: faceRect.midX - w*0.02, y: noseBotY))
        ctx.strokePath()
        ctx.setFillColor(NSColor(red: 0.95, green: 0.82, blue: 0.72, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: faceRect.midX-w*0.035, y: noseBotY-h*0.02, width: w*0.07, height: h*0.04))
        // Nostrils.
        ctx.setFillColor(NSColor(red: 0.5, green: 0.35, blue: 0.28, alpha: 0.7).cgColor)
        ctx.fillEllipse(in: CGRect(x: faceRect.midX-w*0.028, y: noseBotY-h*0.008, width: w*0.016, height: h*0.01))
        ctx.fillEllipse(in: CGRect(x: faceRect.midX+w*0.012, y: noseBotY-h*0.008, width: w*0.016, height: h*0.01))

        // Lips: upper + lower with a slight line between.
        let mouthY = faceRect.midY - faceRect.height*0.28
        let mouthW = faceRect.width*0.34
        ctx.setFillColor(NSColor(red: 0.78, green: 0.40, blue: 0.40, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: faceRect.midX-mouthW/2, y: mouthY-h*0.006, width: mouthW, height: h*0.05))
        ctx.setStrokeColor(NSColor(red: 0.55, green: 0.25, blue: 0.25, alpha: 0.9).cgColor)
        ctx.setLineWidth(w*0.006)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: faceRect.midX-mouthW/2, y: mouthY+h*0.016))
        ctx.addLine(to: CGPoint(x: faceRect.midX+mouthW/2, y: mouthY+h*0.016))
        ctx.strokePath()

        return ctx.makeImage()!
    }

    /// Loads a REAL face photograph bundled as a test fixture
    /// (FaceAlterAppTests/test_face.jpg — a public-domain photo). This
    /// is genuine image data run through REAL Vision detection, not a mock
    /// observation and not a synthetic drawing (Apple's Vision CNN rejects
    /// hand-drawn faces, so a real photo is required to exercise the
    /// detection-driven code paths). Returns nil only if the fixture is missing
    /// from the test bundle.
    static func realFaceCGImage() -> CGImage? {
        let bundle = Bundle(for: ReferencePhotoStoreTests.self)
        guard let url = bundle.url(forResource: "test_face", withExtension: "jpg"),
              let nsImage = NSImage(contentsOf: url),
              let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return cg
    }

    /// Loads a REAL expressive-pose face photograph bundled as a test fixture
    /// (FaceAlterAppTests/test_face_expressive.jpg — a real photo with narrowed/
    /// closed eyes and an open mouth). Real Vision detection on this image yields
    /// landmark geometry that triggers the mouth-open cavity and eye-blink
    /// reenactment branches inside FaceWarpCompositor — branches a neutral photo
    /// never reaches. Genuine image data, no mocks, no synthetic drawing.
    static func realExpressiveFaceCGImage() -> CGImage? {
        let bundle = Bundle(for: ReferencePhotoStoreTests.self)
        guard let url = bundle.url(forResource: "test_face_expressive", withExtension: "jpg"),
              let nsImage = NSImage(contentsOf: url),
              let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return cg
    }

    /// Downscales a CGImage to fit within maxEdge on the longest side, returning a
    /// fresh CGImage. Used to keep GPU/Metal allocation modest in warp tests.
    static func downscaled(_ cg: CGImage, maxEdge: Int) -> CGImage {
        let longest = max(cg.width, cg.height)
        guard longest > maxEdge else { return cg }
        let scale = CGFloat(maxEdge) / CGFloat(longest)
        let w = max(1, Int(CGFloat(cg.width) * scale))
        let h = max(1, Int(CGFloat(cg.height) * scale))
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    /// Runs REAL Vision face-landmark detection and returns the first observation
    /// with landmarks, or nil. No mocks — genuine VNDetectFaceLandmarksRequest.
    static func detectFace(in cgImage: CGImage) -> VNFaceObservation? {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        return request.results?.first { $0.landmarks != nil }
    }

    /// A real `CVPixelBuffer` (32BGRA) filled with a solid color. Unlike
    /// `sampleBuffer`, this is just the pixel buffer — used to exercise code
    /// paths that take a `CVPixelBuffer` directly rather than a
    /// `CMSampleBuffer`.
    static func pixelBuffer(width: Int = 32, height: Int = 32) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        let pixelBuffer = pb!
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let ctx = CGContext(data: base,
                                width: width,
                                height: height,
                                bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            ctx?.setFillColor(NSColor.blue.cgColor)
            ctx?.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        return pixelBuffer
    }
}


