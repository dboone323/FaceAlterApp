import Foundation
import CoreGraphics

struct TPSWarpParameters: Sendable {
    let sourcePoints: [CGPoint]
    let destinationPoints: [CGPoint]
}

enum TPSWarpError: Error {
    case insufficientPoints
}

struct TPSWarp {
    static func computeParameters(from sourcePoints: [CGPoint], to destinationPoints: [CGPoint]) throws -> TPSWarpParameters {
        guard sourcePoints.count == destinationPoints, sourcePoints.count >= 3 else {
            throw TPSWarpError.insufficientPoints
        }
        return TPSWarpParameters(sourcePoints: sourcePoints, destinationPoints: destinationPoints)
    }
}
