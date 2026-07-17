import XCTest
@testable import FaceAlterApp

final class VideoRecorderTests: XCTestCase {
    func testCreatePixelBufferReturnsBufferForValidImage() {
        let recorder = VideoRecorder()
        let image = NSImage(size: CGSize(width: 64, height: 64))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(origin: .zero, size: image.size).fill()
        image.unlockFocus()

        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return XCTFail("Unable to create cgImage")
        }

        let buffer = recorder.createPixelBuffer(from: cgImage)
        XCTAssertNotNil(buffer)
    }
}
