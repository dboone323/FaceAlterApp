import Foundation
import CoreGraphics

public struct TPSWarpParameters: Sendable {
    public let sourcePoints: [CGPoint]
    public let destinationPoints: [CGPoint]
}

public struct TPSCoefficients: Sendable {
    public let wX: [Double]
    public let aX: [Double]
    public let wY: [Double]
    public let aY: [Double]
    public let controlPoints: [CGPoint]
}

public enum TPSWarpError: Error {
    case insufficientPoints
    case solverFailed
}

/// Stateless TPS solver: no stored properties, so `Sendable` is trivially sound.
public struct TPSWarp: Sendable {
    public static func computeParameters(from sourcePoints: [CGPoint], to destinationPoints: [CGPoint]) throws -> TPSWarpParameters {
        guard sourcePoints.count == destinationPoints.count, sourcePoints.count >= 3 else {
            throw TPSWarpError.insufficientPoints
        }
        return TPSWarpParameters(sourcePoints: sourcePoints, destinationPoints: destinationPoints)
    }

    public static func computeCoefficients(from sourcePoints: [CGPoint], to destinationPoints: [CGPoint]) throws -> TPSCoefficients {
        let n = sourcePoints.count
        guard n == destinationPoints.count, n >= 3 else {
            throw TPSWarpError.insufficientPoints
        }
        
        let size = n + 3
        var matrix = [[Double]](repeating: [Double](repeating: 0.0, count: size), count: size)
        var vectorX = [Double](repeating: 0.0, count: size)
        var vectorY = [Double](repeating: 0.0, count: size)
        
        // Populate K and P matrices
        for i in 0..<n {
            let pi = destinationPoints[i]
            
            for j in 0..<n {
                let pj = destinationPoints[j]
                let dx = Double(pi.x - pj.x)
                let dy = Double(pi.y - pj.y)
                let r2 = dx * dx + dy * dy
                if r2 > 1e-9 {
                    matrix[i][j] = r2 * log(r2)
                } else {
                    matrix[i][j] = 0.0
                }
            }
            
            matrix[i][n] = 1.0
            matrix[i][n+1] = Double(pi.x)
            matrix[i][n+2] = Double(pi.y)
            
            matrix[n][i] = 1.0
            matrix[n+1][i] = Double(pi.x)
            matrix[n+2][i] = Double(pi.y)
            
            vectorX[i] = Double(sourcePoints[i].x)
            vectorY[i] = Double(sourcePoints[i].y)
        }
        
        // Solve linear system for X mapping
        var matrixCopyX = matrix
        guard let solX = solveLinearSystem(matrix: &matrixCopyX, vector: &vectorX) else {
            throw TPSWarpError.solverFailed
        }
        
        // Solve linear system for Y mapping
        var matrixCopyY = matrix
        guard let solY = solveLinearSystem(matrix: &matrixCopyY, vector: &vectorY) else {
            throw TPSWarpError.solverFailed
        }
        
        let wX = Array(solX[0..<n])
        let aX = Array(solX[n..<size])
        let wY = Array(solY[0..<n])
        let aY = Array(solY[n..<size])
        
        return TPSCoefficients(wX: wX, aX: aX, wY: wY, aY: aY, controlPoints: destinationPoints)
    }
    
    public static func evaluate(at targetPoint: CGPoint, coefficients: TPSCoefficients) -> CGPoint {
        let n = coefficients.controlPoints.count
        var sumX = coefficients.aX[0] + coefficients.aX[1] * Double(targetPoint.x) + coefficients.aX[2] * Double(targetPoint.y)
        var sumY = coefficients.aY[0] + coefficients.aY[1] * Double(targetPoint.x) + coefficients.aY[2] * Double(targetPoint.y)
        
        for i in 0..<n {
            let cp = coefficients.controlPoints[i]
            let dx = Double(targetPoint.x - cp.x)
            let dy = Double(targetPoint.y - cp.y)
            let r2 = dx * dx + dy * dy
            if r2 > 1e-9 {
                let u = r2 * log(r2)
                sumX += coefficients.wX[i] * u
                sumY += coefficients.wY[i] * u
            }
        }
        
        return CGPoint(x: sumX, y: sumY)
    }
    
    private static func solveLinearSystem(matrix: inout [[Double]], vector: inout [Double]) -> [Double]? {
        let n = vector.count
        for i in 0..<n {
            // Find pivot
            var maxRow = i
            var maxVal = abs(matrix[i][i])
            for r in (i + 1)..<n {
                let val = abs(matrix[r][i])
                if val > maxVal {
                    maxVal = val
                    maxRow = r
                }
            }
            
            if maxVal < 1e-9 {
                AppLogger.logWarning(AppLogger.warping, message: "Singular matrix detected during TPS solve at iteration \(i): pivot = \(maxVal)")
                return nil
            }
            
            // Swap rows
            if maxRow != i {
                matrix.swapAt(i, maxRow)
                vector.swapAt(i, maxRow)
            }
            
            // Eliminate
            let pivot = matrix[i][i]
            for r in (i + 1)..<n {
                let factor = matrix[r][i] / pivot
                matrix[r][i] = 0.0
                for c in (i + 1)..<n {
                    matrix[r][c] -= factor * matrix[i][c]
                }
                vector[r] -= factor * vector[i]
            }
        }
        
        // Back substitution
        var result = [Double](repeating: 0.0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = vector[i]
            for j in (i + 1)..<n {
                sum -= matrix[i][j] * result[j]
            }
            result[i] = sum / matrix[i][i]
        }
        return result
    }
}
