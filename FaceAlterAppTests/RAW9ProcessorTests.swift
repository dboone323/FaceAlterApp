import XCTest
import AppKit
import CoreVideo
import CoreMedia
@testable import FaceAlterApp

/// Coverage for `RAW9Processor`.
///
/// The happy path — a real version-9 RAW decode — needs an actual RAW source
/// (`.dng`/`.arw`/`.nef`), which is not bundled in this repo and is not
/// synthesized here (a fake `.dng` would exercise nothing real). What IS
/// testable without a camera or a RAW fixture is every guard and error path,
/// using genuine `CoreImage`/`CoreVideo` inputs:
///
/// - `CIRAWFilter(imageURL:)` returns nil for a non-RAW file, so
///   `processedImage(for:)` must return nil rather than crash.
/// - `CIRAWFilter(cvPixelBuffer:properties:)` returns nil for an arbitrary
///   RGBA buffer, so `processedImage(pixelBuffer:)` must return nil.
/// - `ProcessError.errorDescription` is a plain computed `LocalizedError`
///   value and is fully exercisable.
final class RAW9ProcessorTests: XCTestCase {

    // A JPEG is a valid URL but not a RAW source, so CIRAWFilter cannot run the
    // v9 decoder — `supportsDecoderVersion9` is false and the processor falls
    // back to `renderedImage(from:)`, which still yields a decoded image. This
    // exercises the fallback branch (not the nil branch).
    func testProcessedImageForNonRawURLUsesFallbackDecode() throws {
        let jpeg = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "test_face", withExtension: "jpg"),
            "test_face.jpg fixture must be present"
        )
        let image = RAW9Processor.processedImage(for: jpeg)
        XCTAssertNotNil(image, "A non-RAW URL must still decode via the fallback path")
        XCTAssertEqual(image?.size, CGSize(width: 512, height: 512))
    }

    // A URL that CoreImage cannot open at all (here, a non-existent path) makes
    // `CIRAWFilter(imageURL:)` return nil, which is the guard the processor
    // must propagate as nil.
    func testProcessedImageForUnopenableURLReturnsNil() {
        let missing = URL(fileURLWithPath: "/nonexistent/path/does_not_exist.dng")
        XCTAssertNil(RAW9Processor.processedImage(for: missing),
                     "An unopenable URL must yield nil")
    }

    // An arbitrary 32BGRA pixel buffer is not a RAW frame, so
    // CIRAWFilter(cvPixelBuffer:properties:) returns nil and the processor
    // must short-circuit to nil.
    func testProcessedImageForNonRawPixelBufferReturnsNil() {
        let buffer = TestFactory.pixelBuffer(width: 32, height: 32)
        XCTAssertNil(RAW9Processor.processedImage(pixelBuffer: buffer),
                     "A non-RAW pixel buffer must yield nil")
    }

    func testProcessErrorDescriptions() {
        XCTAssertEqual(RAW9Processor.ProcessError.unsupportedCameraModel.errorDescription,
                       "Camera model not supported by CIRAWFilter.")
        XCTAssertEqual(RAW9Processor.ProcessError.unsupportedDecoderVersion.errorDescription,
                       "Decoder version unsupported for this RAW source.")
        XCTAssertEqual(RAW9Processor.ProcessError.decodeFailed.errorDescription,
                       "CIRAWFilter produced no output.")
    }

    func testProcessedImageWithProperties() {
        let buffer = TestFactory.pixelBuffer(width: 32, height: 32)
        let props: [String: Any] = ["kCGImageSourceTypeIdentifierHint": "public.camera-raw-image"]
        XCTAssertNil(RAW9Processor.processedImage(pixelBuffer: buffer, properties: props),
                     "A non-RAW pixel buffer with custom properties must yield nil gracefully")
    }

    func testIsRAWFileRecognizesExtensions() {
        XCTAssertTrue(RAW9Processor.isRAWFile(URL(fileURLWithPath: "/tmp/sample.dng")))
        XCTAssertTrue(RAW9Processor.isRAWFile(URL(fileURLWithPath: "/tmp/sample.RAW")))
        XCTAssertTrue(RAW9Processor.isRAWFile(URL(fileURLWithPath: "/tmp/sample.arw")))
        XCTAssertFalse(RAW9Processor.isRAWFile(URL(fileURLWithPath: "/tmp/sample.jpg")))
        XCTAssertFalse(RAW9Processor.isRAWFile(URL(fileURLWithPath: "/tmp/sample.png")))
    }

    func testApplyRAW9ToneMappingProducesValidCIImage() {
        let cg = TestFactory.faceCGImage(width: 64, height: 64)
        let inputCI = CIImage(cgImage: cg)
        let outputCI = RAW9Processor.applyRAW9ToneMapping(to: inputCI)
        XCTAssertFalse(outputCI.extent.isEmpty)
        let rendered = FaceBlendRenderer.sharedCIContext.createCGImage(outputCI, from: inputCI.extent)
        XCTAssertNotNil(rendered)
    }
}
