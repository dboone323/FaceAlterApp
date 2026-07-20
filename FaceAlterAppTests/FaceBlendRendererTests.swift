import XCTest
import AppKit
import CoreGraphics
@testable import FaceAlterApp

/// Real tests for the Core Image face-blend renderer. Every blend mode runs the
/// actual CIFilter graph against real base/overlay bitmaps.
final class FaceBlendRendererTests: XCTestCase {

    private let faceRect = CGRect(x: 16, y: 16, width: 32, height: 32)

    func testBlendProducesImageForEveryMode() {
        let base = TestFactory.image(width: 64, height: 64, color: .darkGray)
        let overlay = TestFactory.image(width: 64, height: 64, color: .white)
        for mode in FaceBlendMode.allCases {
            var settings = FaceBlendSettings()
            settings.mode = mode
            let out = FaceBlendRenderer.blendedImage(base: base,
                                                     overlay: overlay,
                                                     faceRect: faceRect,
                                                     settings: settings)
            XCTAssertNotNil(out, "mode \(mode.rawValue) returned nil")
            XCTAssertNotNil(out!.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
    }

    func testBlendReturnsNilWhenBaseHasNoBitmap() {
        let base = NSImage(size: CGSize(width: 64, height: 64)) // no backing bitmap
        let overlay = TestFactory.image()
        let out = FaceBlendRenderer.blendedImage(base: base, overlay: overlay, faceRect: faceRect)
        XCTAssertNil(out)
    }

    func testBlendWithReducedStrength() {
        let base = TestFactory.image(color: .black)
        let overlay = TestFactory.image(color: .white)
        var settings = FaceBlendSettings()
        settings.strength = 0.3
        let out = FaceBlendRenderer.blendedImage(base: base,
                                                 overlay: overlay,
                                                 faceRect: faceRect,
                                                 settings: settings)
        XCTAssertNotNil(out)
    }

    func testBlendWithColorAdjustments() {
        let base = TestFactory.image(color: .gray)
        let overlay = TestFactory.image(color: .white)
        var settings = FaceBlendSettings()
        settings.brightness = 0.2
        settings.contrast = 1.3
        settings.temperature = 0.5
        let out = FaceBlendRenderer.blendedImage(base: base,
                                                 overlay: overlay,
                                                 faceRect: faceRect,
                                                 settings: settings)
        XCTAssertNotNil(out)
    }

    func testBlendWithInnerLipsCavity() {
        let base = TestFactory.image(color: .brown)
        let overlay = TestFactory.image(color: .white)
        let lips = [
            CGPoint(x: 24, y: 30), CGPoint(x: 32, y: 28), CGPoint(x: 40, y: 30),
            CGPoint(x: 40, y: 34), CGPoint(x: 32, y: 36), CGPoint(x: 24, y: 34)
        ]
        let out = FaceBlendRenderer.blendedImage(base: base,
                                                 overlay: overlay,
                                                 faceRect: faceRect,
                                                 settings: FaceBlendSettings(),
                                                 innerLips: lips)
        XCTAssertNotNil(out)
    }

    func testSharedCIContextIsReused() {
        // The static context is a stable shared instance (identity check).
        let a = FaceBlendRenderer.sharedCIContext
        let b = FaceBlendRenderer.sharedCIContext
        XCTAssertTrue(a === b)
    }
}

/// Real tests for the value types that back the blend UI.
final class FaceBlendModelTests: XCTestCase {

    func testBlendModeAllCasesHaveUniqueRawValues() {
        let raws = FaceBlendMode.allCases.map { $0.rawValue }
        XCTAssertEqual(Set(raws).count, raws.count)
        XCTAssertFalse(raws.contains { $0.isEmpty })
    }

    func testBlendModeIdentifiable() {
        for m in FaceBlendMode.allCases { XCTAssertEqual(m.id, m.rawValue) }
    }

    func testDefaultSettings() {
        let s = FaceBlendSettings()
        XCTAssertEqual(s.mode, .overlay)
        XCTAssertEqual(s.strength, 0.85, accuracy: 0.0001)
        XCTAssertEqual(s.edgeFeather, 18, accuracy: 0.0001)
        XCTAssertEqual(s.brightness, 0, accuracy: 0.0001)
        XCTAssertEqual(s.contrast, 1, accuracy: 0.0001)
        XCTAssertEqual(s.temperature, 0, accuracy: 0.0001)
    }

    func testSettingsAreMutable() {
        var s = FaceBlendSettings()
        s.mode = .multiply
        s.strength = 0.5
        XCTAssertEqual(s.mode, .multiply)
        XCTAssertEqual(s.strength, 0.5, accuracy: 0.0001)
    }
}
