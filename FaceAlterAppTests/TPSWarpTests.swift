import XCTest
import CoreGraphics
@testable import FaceAlterApp

/// Real tests for the Thin-Plate-Spline warp math. No mocks: every case feeds
/// concrete point sets through the actual Gaussian-elimination solver and
/// asserts on the numerical results.
final class TPSWarpTests: XCTestCase {

    // MARK: Fixtures

    private func triangle() -> (src: [CGPoint], dst: [CGPoint]) {
        let src = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 50, y: 100)]
        let dst = [CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 10), CGPoint(x: 60, y: 110)]
        return (src, dst)
    }

    // MARK: computeParameters

    func testComputeParametersReturnsBothPointSets() throws {
        let (src, dst) = triangle()
        let params = try TPSWarp.computeParameters(from: src, to: dst)
        XCTAssertEqual(params.sourcePoints, src)
        XCTAssertEqual(params.destinationPoints, dst)
    }

    func testComputeParametersThrowsOnTooFewPoints() {
        let two = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)]
        XCTAssertThrowsError(try TPSWarp.computeParameters(from: two, to: two)) { error in
            XCTAssertEqual(error as? TPSWarpError, .insufficientPoints)
        }
    }

    func testComputeParametersThrowsOnMismatchedCounts() {
        let src = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)]
        let dst = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0)]
        XCTAssertThrowsError(try TPSWarp.computeParameters(from: src, to: dst)) { error in
            XCTAssertEqual(error as? TPSWarpError, .insufficientPoints)
        }
    }

    // MARK: computeCoefficients

    func testComputeCoefficientsShapes() throws {
        let (src, dst) = triangle()
        let c = try TPSWarp.computeCoefficients(from: src, to: dst)
        XCTAssertEqual(c.controlPoints.count, 3)
        XCTAssertEqual(c.wX.count, 3)
        XCTAssertEqual(c.wY.count, 3)
        XCTAssertEqual(c.aX.count, 3)
        XCTAssertEqual(c.aY.count, 3)
        XCTAssertEqual(c.controlPoints, dst)
    }

    func testComputeCoefficientsThrowsOnInsufficientPoints() {
        let one = [CGPoint(x: 0, y: 0)]
        XCTAssertThrowsError(try TPSWarp.computeCoefficients(from: one, to: one)) { error in
            XCTAssertEqual(error as? TPSWarpError, .insufficientPoints)
        }
    }

    func testComputeCoefficientsThrowsOnMismatchedCounts() {
        let src = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)]
        let dst = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0)]
        XCTAssertThrowsError(try TPSWarp.computeCoefficients(from: src, to: dst)) { error in
            XCTAssertEqual(error as? TPSWarpError, .insufficientPoints)
        }
    }

    func testComputeCoefficientsThrowsOnSingularMatrix() {
        // Colinear destination points -> singular system -> solver must fail.
        let src = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 200, y: 0)]
        let dst = [CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 10), CGPoint(x: 210, y: 10)]
        XCTAssertThrowsError(try TPSWarp.computeCoefficients(from: src, to: dst)) { error in
            XCTAssertEqual(error as? TPSWarpError, .solverFailed)
        }
    }

    func testIdentityTransformAffineIsIdentity() throws {
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 50, y: 100)]
        let c = try TPSWarp.computeCoefficients(from: pts, to: pts)
        // Affine part should be ~ [0, 1, 0]: no translation, unit x-scale, no shear.
        XCTAssertEqual(c.aX[0], 0, accuracy: 0.1)
        XCTAssertEqual(c.aX[1], 1.0, accuracy: 0.1)
        XCTAssertEqual(c.aX[2], 0, accuracy: 0.1)
        // Bending weights should be ~0 for a pure affine (identity) mapping.
        for w in c.wX { XCTAssertEqual(w, 0, accuracy: 1e-6) }
        for w in c.wY { XCTAssertEqual(w, 0, accuracy: 1e-6) }
    }

    // MARK: evaluate

    func testEvaluateReproducesControlPoints() throws {
        let (src, dst) = triangle()
        let c = try TPSWarp.computeCoefficients(from: src, to: dst)
        // Evaluating at each destination control point returns its source point.
        for (i, d) in dst.enumerated() {
            let mapped = TPSWarp.evaluate(at: d, coefficients: c)
            XCTAssertEqual(mapped.x, src[i].x, accuracy: 0.01)
            XCTAssertEqual(mapped.y, src[i].y, accuracy: 0.01)
        }
    }

    func testEvaluatePureTranslationEverywhere() throws {
        // dst = src + (10, -5) for a non-degenerate triangle -> mapping is exact translation.
        let src = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 50, y: 100)]
        let dst = src.map { CGPoint(x: $0.x + 10, y: $0.y - 5) }
        let c = try TPSWarp.computeCoefficients(from: src, to: dst)
        let probe = CGPoint(x: 40, y: 30)
        let mapped = TPSWarp.evaluate(at: probe, coefficients: c)
        XCTAssertEqual(mapped.x, probe.x - 10, accuracy: 0.5)
        XCTAssertEqual(mapped.y, probe.y + 5, accuracy: 0.5)
    }

    func testEvaluateArbitraryPointIsFinite() throws {
        let (src, dst) = triangle()
        let c = try TPSWarp.computeCoefficients(from: src, to: dst)
        let r = TPSWarp.evaluate(at: CGPoint(x: 25, y: 50), coefficients: c)
        XCTAssertFalse(r.x.isNaN); XCTAssertFalse(r.y.isNaN)
        XCTAssertFalse(r.x.isInfinite); XCTAssertFalse(r.y.isInfinite)
    }

    // MARK: Numerical stability

    func testLargeCoordinatesStayFinite() throws {
        let src = [CGPoint(x: 1000, y: 1000), CGPoint(x: 3000, y: 1000), CGPoint(x: 2000, y: 3000)]
        let dst = src.map { CGPoint(x: $0.x + 100, y: $0.y + 100) }
        let c = try TPSWarp.computeCoefficients(from: src, to: dst)
        for w in c.wX { XCTAssertTrue(w.isFinite) }
        for w in c.wY { XCTAssertTrue(w.isFinite) }
    }

    func testSmallDisplacementsSolve() throws {
        let src = [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), CGPoint(x: 150, y: 200)]
        let dst = src.map { CGPoint(x: $0.x + 0.001, y: $0.y + 0.001) }
        let c = try TPSWarp.computeCoefficients(from: src, to: dst)
        XCTAssertEqual(c.controlPoints.count, 3)
    }

    func testManyControlPointsSolve() throws {
        // 9-point non-degenerate grid warp exercises the O(n^3) solver at size n+3=12.
        var src: [CGPoint] = []
        for gx in 0..<3 { for gy in 0..<3 { src.append(CGPoint(x: Double(gx) * 50, y: Double(gy) * 50)) } }
        let dst = src.map { CGPoint(x: $0.x * 1.2 + 5, y: $0.y * 0.9 - 3) }
        let c = try TPSWarp.computeCoefficients(from: src, to: dst)
        XCTAssertEqual(c.controlPoints.count, 9)
        for (i, d) in dst.enumerated() {
            let mapped = TPSWarp.evaluate(at: d, coefficients: c)
            XCTAssertEqual(mapped.x, src[i].x, accuracy: 0.05)
            XCTAssertEqual(mapped.y, src[i].y, accuracy: 0.05)
        }
    }
}
