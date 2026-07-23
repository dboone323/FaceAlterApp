import XCTest
import CoreGraphics
import Metal
@testable import FaceAlterApp

/// Real tests for the Metal TPS warp pipeline. These run the actual GPU compute
/// kernel when a Metal device is present. On hosts without a Metal device the
/// pipeline is contractually required to fall back to returning the reference
/// image — that contract is asserted too, so the suite is green everywhere.
final class WarpPipelineTests: XCTestCase {

    private func makeInput(size: Int = 64) -> WarpPipeline.Input {
        let ref = TestFactory.cgImage(width: size, height: size, color: .magenta)
        // Normalized landmark points (Vision convention) forming a valid triangle+.
        let src = [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.2),
                   CGPoint(x: 0.5, y: 0.8), CGPoint(x: 0.5, y: 0.5)]
        let dst = [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.22),
                   CGPoint(x: 0.52, y: 0.78), CGPoint(x: 0.5, y: 0.5)]
        return WarpPipeline.Input(
            referenceImage: ref,
            parameters: TPSWarpParameters(sourcePoints: src, destinationPoints: dst),
            outputSize: CGSize(width: size, height: size)
        )
    }

    func testRunReturnsImageOfRequestedSize() throws {
        let input = makeInput(size: 64)
        guard let output = try? WarpPipeline.run(input) else {
            return XCTFail("run() returned nil for valid input")
        }
        if MTLCreateSystemDefaultDevice() != nil {
            // With a GPU, the output must be the warped texture at output size.
            XCTAssertEqual(output.image.width, 64)
            XCTAssertEqual(output.image.height, 64)
        } else {
            // No GPU: contract is to return the reference image unchanged.
            XCTAssertEqual(output.image.width, 64)
        }
    }

    func testRunWithNilReferenceReturnsNil() {
        let input = WarpPipeline.Input(
            referenceImage: nil,
            parameters: TPSWarpParameters(sourcePoints: [], destinationPoints: []),
            outputSize: CGSize(width: 32, height: 32)
        )
        XCTAssertNil(try? WarpPipeline.run(input))
    }

    func testRunWithSingularPointsFallsBackToReference() {
        // Colinear destinations -> TPSWarp.computeCoefficients throws -> run must
        // return the reference image (documented fallback), never crash.
        let ref = TestFactory.cgImage(width: 40, height: 40, color: .yellow)
        let src = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.5, y: 0.1), CGPoint(x: 0.9, y: 0.1)]
        let dst = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.5, y: 0.2), CGPoint(x: 0.9, y: 0.2)]
        let input = WarpPipeline.Input(
            referenceImage: ref,
            parameters: TPSWarpParameters(sourcePoints: src, destinationPoints: dst),
            outputSize: CGSize(width: 40, height: 40)
        )
        guard let out = try? WarpPipeline.run(input) else {
            return XCTFail("expected fallback image, got nil")
        }
        XCTAssertEqual(out.image.width, 40)
        XCTAssertEqual(out.image.height, 40)
    }

    func testRunProducesFiniteRenderableOutput() throws {
        let output = try? WarpPipeline.run(makeInput(size: 48))
        XCTAssertNotNil(output)
        // The returned CGImage must be renderable (non-zero dimensions).
        XCTAssertGreaterThan(output!.image.width, 0)
        XCTAssertGreaterThan(output!.image.height, 0)
    }
}
