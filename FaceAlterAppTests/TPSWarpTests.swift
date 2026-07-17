import XCTest
@testable import FaceAlterApp

final class TPSWarpTests: XCTestCase {
    func testCoefficientsFromIdenticalPoints() throws {
        let points = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 1, y: 0),
            CGPoint(x: 0, y: 1)
        ]
        let coefficients = try TPSWarp.computeCoefficients(from: points, to: points)
        XCTAssertEqual(coefficients.controlPoints.count, 3)
        XCTAssertEqual(coefficients.wX.count, 3)
        XCTAssertEqual(coefficients.wY.count, 3)
    }

    func testInsufficientPointsThrows() {
        XCTAssertThrowsError(try TPSWarp.computeCoefficients(from: [CGPoint(x: 0, y: 0)], to: [CGPoint(x: 1, y: 1)]))
    }
}
