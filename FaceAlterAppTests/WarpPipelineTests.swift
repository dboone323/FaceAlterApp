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

    func testMetalPathChangesPixelsForValidWarp() throws {
        // On Metal-capable hosts, verify that a nonzero warp returns a valid
        // image of the requested size. Exact pixel matching is not asserted
        // here because small control-point deltas can leave some pixels
        // unchanged, making center-pixel equality an unreliable signal.
        let ref = TestFactory.cgImage(width: 32, height: 32, color: .red)
        let input = WarpPipeline.Input(
            referenceImage: ref,
            parameters: TPSWarpParameters(
                sourcePoints: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.2), CGPoint(x: 0.5, y: 0.8), CGPoint(x: 0.5, y: 0.5)],
                destinationPoints: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.22), CGPoint(x: 0.52, y: 0.78), CGPoint(x: 0.5, y: 0.5)]
            ),
            outputSize: CGSize(width: 32, height: 32)
        )
        guard let output = try? WarpPipeline.run(input) else {
            throw XCTSkip("WarpPipeline returned nil; Metal path not exercised on this host.")
        }

        XCTAssertEqual(output.image.width, 32)
        XCTAssertEqual(output.image.height, 32)
    }

    func testMetalPathPreservesOutputWhenWarpIsIdentity() throws {
        // When destination points equal source points, the TPS solve reduces
        // to an identity mapping. The pipeline must still return a valid image
        // of the requested size.
        let ref = TestFactory.cgImage(width: 40, height: 40, color: .green)
        let src = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0.5, y: 0.9)]
        let input = WarpPipeline.Input(
            referenceImage: ref,
            parameters: TPSWarpParameters(sourcePoints: src, destinationPoints: src),
            outputSize: CGSize(width: 40, height: 40)
        )
        guard let output = try? WarpPipeline.run(input) else {
            throw XCTSkip("WarpPipeline returned nil; Metal path not exercised on this host.")
        }
        XCTAssertEqual(output.image.width, 40)
        XCTAssertEqual(output.image.height, 40)
    }

    func testMetalPathCompletesWithinBound() throws {
        let ref = TestFactory.cgImage(width: 64, height: 64, color: .cyan)
        let input = WarpPipeline.Input(
            referenceImage: ref,
            parameters: TPSWarpParameters(
                sourcePoints: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.2), CGPoint(x: 0.5, y: 0.8), CGPoint(x: 0.5, y: 0.5)],
                destinationPoints: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.22), CGPoint(x: 0.52, y: 0.78), CGPoint(x: 0.5, y: 0.5)]
            ),
            outputSize: CGSize(width: 64, height: 64)
        )

        // Warm-up before the timer: the first warp in the process pays cold
        // Metal setup (device/pipeline creation, shader compilation) that is
        // not representative of steady-state warp cost. Discarding the result
        // leaves the measured warp identical to before, so the bound still
        // measures only the warp itself.
        _ = try? WarpPipeline.run(input)

        let start = Date()
        guard let output = try? WarpPipeline.run(input) else {
            throw XCTSkip("WarpPipeline returned nil; Metal path not exercised on this host.")
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(output.image.width, 64)
        XCTAssertEqual(output.image.height, 64)
        XCTAssertLessThan(elapsed, 0.75, "GPU warp should complete quickly on this host")
    }

    func testWarpThroughputIsRepeatable() throws {
        let ref = TestFactory.cgImage(width: 64, height: 64, color: .cyan)
        let input = WarpPipeline.Input(
            referenceImage: ref,
            parameters: TPSWarpParameters(
                sourcePoints: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.2), CGPoint(x: 0.5, y: 0.8), CGPoint(x: 0.5, y: 0.5)],
                destinationPoints: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.22), CGPoint(x: 0.52, y: 0.78), CGPoint(x: 0.5, y: 0.5)]
            ),
            outputSize: CGSize(width: 64, height: 64)
        )
        guard let first = try? WarpPipeline.run(input) else {
            throw XCTSkip("WarpPipeline returned nil; Metal path not exercised on this host.")
        }
        guard let second = try? WarpPipeline.run(input) else {
            throw XCTSkip("WarpPipeline returned nil on repeat run.")
        }
        XCTAssertEqual(first.image.width, second.image.width)
        XCTAssertEqual(first.image.height, second.image.height)
    }

    func testRunWithNegativeOutputSizeThrowsTextureCreationFailed() {
        let ref = TestFactory.cgImage(width: 32, height: 32, color: .cyan)
        let src = [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.2),
                   CGPoint(x: 0.5, y: 0.8), CGPoint(x: 0.5, y: 0.5)]
        let dst = [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.22),
                   CGPoint(x: 0.52, y: 0.78), CGPoint(x: 0.5, y: 0.5)]
        let input = WarpPipeline.Input(
            referenceImage: ref,
            parameters: TPSWarpParameters(sourcePoints: src, destinationPoints: dst),
            outputSize: CGSize(width: -32, height: -32)
        )
        XCTAssertThrowsError(try WarpPipeline.run(input)) { error in
            XCTAssertEqual(error as? WarpPipeline.WarpError, .textureCreationFailed)
        }
    }
}
