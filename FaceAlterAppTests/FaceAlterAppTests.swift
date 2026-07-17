import XCTest
@testable import FaceAlterApp
import CoreGraphics

final class TPSWarpTests: XCTestCase {
    
    // MARK: - Test Fixtures
    
    let epsilon: Double = 1e-9
    
    /// Simple 3-point configuration for testing
    func createSimplePointSet() -> (source: [CGPoint], dest: [CGPoint]) {
        let source = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 100, y: 0),
            CGPoint(x: 50, y: 100)
        ]
        let dest = [
            CGPoint(x: 10, y: 10),
            CGPoint(x: 110, y: 10),
            CGPoint(x: 60, y: 110)
        ]
        return (source, dest)
    }
    
    /// Identity transformation (source == dest)
    func createIdentityPointSet() -> (source: [CGPoint], dest: [CGPoint]) {
        let points = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 100, y: 0),
            CGPoint(x: 50, y: 100)
        ]
        return (points, points)
    }
    
    // MARK: - Parameter Computation Tests
    
    func testComputeParametersWithValidPoints() throws {
        let (source, dest) = createSimplePointSet()
        let params = try TPSWarp.computeParameters(from: source, to: dest)
        
        XCTAssertEqual(params.sourcePoints.count, source.count)
        XCTAssertEqual(params.destinationPoints.count, dest.count)
    }
    
    func testComputeParametersThrowsWithInsufficientPoints() {
        let twoPoints = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)]
        
        XCTAssertThrowsError(
            try TPSWarp.computeParameters(from: twoPoints, to: twoPoints)
        ) { error in
            XCTAssertEqual(error as? TPSWarpError, .insufficientPoints)
        }
    }
    
    func testComputeParametersThrowsWithMismatchedCounts() {
        let source = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 100, y: 0),
            CGPoint(x: 50, y: 100)
        ]
        let dest = [
            CGPoint(x: 10, y: 10),
            CGPoint(x: 110, y: 10)
        ]
        
        XCTAssertThrowsError(
            try TPSWarp.computeParameters(from: source, to: dest)
        ) { error in
            XCTAssertEqual(error as? TPSWarpError, .insufficientPoints)
        }
    }
    
    // MARK: - Coefficient Computation Tests
    
    func testComputeCoefficientsWithValidPoints() throws {
        let (source, dest) = createSimplePointSet()
        let coeffs = try TPSWarp.computeCoefficients(from: source, to: dest)
        
        XCTAssertEqual(coeffs.controlPoints.count, source.count)
        XCTAssertEqual(coeffs.wX.count, source.count)
        XCTAssertEqual(coeffs.wY.count, source.count)
        XCTAssertEqual(coeffs.aX.count, 3)
        XCTAssertEqual(coeffs.aY.count, 3)
    }
    
    func testComputeCoefficientsIdentityTransform() throws {
        let (source, dest) = createIdentityPointSet()
        let coeffs = try TPSWarp.computeCoefficients(from: source, to: dest)
        
        XCTAssertLessThan(abs(coeffs.aX[0]), 0.1)
        XCTAssertLessThan(abs(coeffs.aX[1] - 1.0), 0.1)
        XCTAssertLessThan(abs(coeffs.aX[2]), 0.1)
    }
    
    func testComputeCoefficientsThrowsWithSingularMatrix() {
        let source = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 100, y: 0),
            CGPoint(x: 200, y: 0)
        ]
        let dest = [
            CGPoint(x: 10, y: 10),
            CGPoint(x: 110, y: 10),
            CGPoint(x: 210, y: 10)
        ]
        
        XCTAssertThrowsError(
            try TPSWarp.computeCoefficients(from: source, to: dest)
        ) { error in
            XCTAssertEqual(error as? TPSWarpError, .solverFailed)
        }
    }
    
    // MARK: - Evaluation Tests
    
    func testEvaluateAtControlPoint() throws {
        let (source, dest) = createSimplePointSet()
        let coeffs = try TPSWarp.computeCoefficients(from: source, to: dest)
        
        for (i, destPoint) in dest.enumerated() {
            let evaluated = TPSWarp.evaluate(at: destPoint, coefficients: coeffs)
            let sourcePoint = source[i]
            
            let dx = evaluated.x - sourcePoint.x
            let dy = evaluated.y - sourcePoint.y
            let distance = sqrt(dx * dx + dy * dy)
            
            XCTAssertLessThan(distance, 0.1)
        }
    }
    
    func testEvaluateAtArbitraryPoint() throws {
        let (source, dest) = createSimplePointSet()
        let coeffs = try TPSWarp.computeCoefficients(from: source, to: dest)
        
        let point = CGPoint(x: 25, y: 50)
        let result = TPSWarp.evaluate(at: point, coefficients: coeffs)
        
        XCTAssertFalse(result.x.isNaN)
        XCTAssertFalse(result.y.isNaN)
        XCTAssertFalse(result.x.isInfinite)
        XCTAssertFalse(result.y.isInfinite)
    }
    
    // MARK: - Numerical Stability Tests
    
    func testLargeCoordinates() throws {
        let source = [
            CGPoint(x: 1000, y: 1000),
            CGPoint(x: 3000, y: 1000),
            CGPoint(x: 2000, y: 3000)
        ]
        let dest = [
            CGPoint(x: 1100, y: 1100),
            CGPoint(x: 3100, y: 1100),
            CGPoint(x: 2100, y: 3100)
        ]
        
        let coeffs = try TPSWarp.computeCoefficients(from: source, to: dest)
        
        for (i, wx) in coeffs.wX.enumerated() {
            XCTAssertFalse(wx.isNaN)
            XCTAssertFalse(wx.isInfinite)
        }
    }
    
    func testSmallDisplacements() throws {
        let source = [
            CGPoint(x: 100, y: 100),
            CGPoint(x: 200, y: 100),
            CGPoint(x: 150, y: 200)
        ]
        let dest = [
            CGPoint(x: 100.001, y: 100.001),
            CGPoint(x: 200.001, y: 100.001),
            CGPoint(x: 150.001, y: 200.001)
        ]
        
        let coeffs = try TPSWarp.computeCoefficients(from: source, to: dest)
        XCTAssertNotNil(coeffs)
    }
    
    // MARK: - Edge Cases
    
    func testMinimumPointCount() throws {
        let (source, dest) = createSimplePointSet()
        let coeffs = try TPSWarp.computeCoefficients(from: source, to: dest)
        XCTAssertEqual(coeffs.controlPoints.count, 3)
    }
}

// MARK: - FilterPipeline Tests

final class FilterPipelineTests: XCTestCase {
    
    func createTestImage(size: CGSize = CGSize(width: 100, height: 100)) -> NSImage? {
        let rect = CGRect(origin: .zero, size: size)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(size.width) * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        
        context.setFillColor(NSColor.red.cgColor)
        context.fill(rect)
        
        guard let cgImage = context.makeImage() else {
            return nil
        }
        
        return NSImage(cgImage: cgImage, size: size)
    }
    
    func testNoneFilter() {
        guard let image = createTestImage() else {
            XCTFail("Failed to create test image")
            return
        }
        
        let result = FilterPipeline.apply(filter: .none, to: image)
        XCTAssertNotNil(result)
    }
    
    func testBlurFilter() {
        guard let image = createTestImage() else {
            XCTFail("Failed to create test image")
            return
        }
        
        let result = FilterPipeline.apply(filter: .blur, to: image)
        XCTAssertNotNil(result)
    }
    
    func testAllFilters() {
        guard let image = createTestImage() else {
            XCTFail("Failed to create test image")
            return
        }
        
        for filterType in FilterType.allCases {
            let result = FilterPipeline.apply(filter: filterType, to: image)
            XCTAssertNotNil(result)
        }
    }
}

// MARK: - FilterType Tests

final class FilterTypeTests: XCTestCase {
    
    func testFilterTypeAllCases() {
        XCTAssertGreaterThan(FilterType.allCases.count, 0)
    }
    
    func testFilterTypeDisplayNames() {
        for filterType in FilterType.allCases {
            XCTAssertFalse(filterType.displayName.isEmpty)
        }
    }
}

// MARK: - ReferencePhotoStore Tests

final class ReferencePhotoStoreTests: XCTestCase {
    
    func testYawCalculation() {
        // Mock VNFaceObservation data for testing yaw calculation
        let yaw = ReferencePhotoStore.calculateYaw(observation: createMockFaceObservation())
        XCTAssertFalse(yaw.isNaN)
        XCTAssertFalse(yaw.isInfinite)
        XCTAssertGreaterThanOrEqual(yaw, -1.0)
        XCTAssertLessThanOrEqual(yaw, 1.0)
    }
    
    private func createMockFaceObservation() -> VNFaceObservation {
        // Create a minimal observation for testing
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: createTestCGImage(), options: [:])
        try? handler.perform([request])
        return (request.results?.first as? VNFaceObservation) ?? VNFaceObservation()
    }
    
    private func createTestCGImage() -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: nil,
            width: 100,
            height: 100,
            bitsPerComponent: 8,
            bytesPerRow: 400,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        return context.makeImage()!
    }
}
