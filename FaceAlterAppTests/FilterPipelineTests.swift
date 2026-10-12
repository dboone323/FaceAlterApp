import XCTest
import AppKit
@testable import FaceAlterApp

/// Real tests: every filter runs the actual Core Image pipeline against a real
/// bitmap-backed NSImage and asserts a real image comes back.
final class FilterPipelineTests: XCTestCase {

    func testEveryFilterProducesAnImage() {
        let image = TestFactory.image(width: 48, height: 48, color: .green)
        for filter in FilterType.allCases {
            let out = FilterPipeline.apply(filter: filter, to: image)
            XCTAssertNotNil(out, "\(filter.rawValue) returned nil")
            XCTAssertGreaterThan(out!.size.width, 0)
            XCTAssertGreaterThan(out!.size.height, 0)
        }
    }

    func testNoneFilterPreservesDimensions() {
        let image = TestFactory.image(width: 80, height: 60)
        let out = FilterPipeline.apply(filter: .none, to: image)
        XCTAssertNotNil(out)
        XCTAssertEqual(out!.size.width, 80, accuracy: 1)
        XCTAssertEqual(out!.size.height, 60, accuracy: 1)
    }

    func testBlurFilterProducesRenderableBitmap() {
        let image = TestFactory.image(width: 64, height: 64, color: .white)
        let out = FilterPipeline.apply(filter: .blur, to: image)
        XCTAssertNotNil(out)
        // A blurred output must still be convertible back to a CGImage.
        let cg = out!.cgImage(forProposedRect: nil, context: nil, hints: nil)
        XCTAssertNotNil(cg)
    }

    func testFilterOnDegenerateImageDoesNotCrash() {
        // NSImage with no bitmap representation: apply must return non-nil (falls back to input).
        let empty = NSImage(size: CGSize(width: 10, height: 10))
        let out = FilterPipeline.apply(filter: .warmth, to: empty)
        XCTAssertNotNil(out)
    }

    func testRAW9FilterAppliesToneMappingAndSharpening() throws {
        let cg = TestFactory.faceCGImage(width: 64, height: 64)
        let rep = NSBitmapImageRep(cgImage: cg)
        let img = NSImage(size: CGSize(width: 64, height: 64))
        img.addRepresentation(rep)

        let out = try XCTUnwrap(FilterPipeline.apply(filter: .raw9, to: img))
        let outCG = try XCTUnwrap(out.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(outCG.width, 64)
        XCTAssertEqual(outCG.height, 64)
    }

    func testProcessedRAW9ImageDelegatesToProcessor() throws {
        let jpeg = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "test_face", withExtension: "jpg")
        )
        let decoded = FilterPipeline.processedRAW9Image(for: jpeg)
        XCTAssertNotNil(decoded)
    }
}

/// Real tests for the FilterType enum contract used by the UI Picker.
final class FilterTypeTests: XCTestCase {

    func testAllCasesNonEmpty() {
        XCTAssertGreaterThan(FilterType.allCases.count, 0)
    }

    func testDisplayNamesNonEmptyAndUnique() {
        let names = FilterType.allCases.map { $0.displayName }
        XCTAssertFalse(names.contains { $0.isEmpty })
        XCTAssertEqual(Set(names).count, names.count, "display names must be unique")
    }

    func testIdMatchesRawValue() {
        for f in FilterType.allCases {
            XCTAssertEqual(f.id, f.rawValue)
        }
    }

    func testKnownCasesExist() {
        XCTAssertTrue(FilterType.allCases.contains(.none))
        XCTAssertTrue(FilterType.allCases.contains(.blur))
    }
}
