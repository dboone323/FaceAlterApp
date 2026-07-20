import Foundation
import CoreGraphics
import Vision

/// Estimates head pose (yaw, pitch, roll) from a Vision face observation.
///
/// Vision gives 2D landmarks only, so a full 3D pose can't be recovered. We
/// approximate it geometrically, which is enough to drive a *weak-perspective*
/// 3D transform of the reference landmarks so the overlaid face turns, nods and
/// tilts in response to the viewer's head instead of only sliding in 2D:
///
/// - **yaw** — sign of the difference between the nose tip's horizontal offset
///   from face centre and the eye-line midpoint; magnitude scaled by how shifted
///   the nose is relative to the eye span (robust, never produces a hard flip).
/// - **roll** — slope of the line through the two eye centroids (camera tilt).
/// - **pitch** — approximate from the vertical ratio of (eye-line → nose tip)
///   versus (nose tip → mouth); only a coarse proxy, used gently.
struct HeadPose {
    var yaw: Float = 0   // radians, + = turning right
    var pitch: Float = 0 // radians, + = looking up
    var roll: Float = 0  // radians, + = tilting right (clockwise)
}

enum HeadPoseEstimator {

    /// Pure estimator from raw landmark point sets (normalised, Vision's
    /// bottom-left / y-up convention). Kept free of Vision types so the geometry
    /// is unit-testable with synthetic points.
    static func estimate(leftEye: [CGPoint],
                         rightEye: [CGPoint],
                         nose: [CGPoint],
                         outerLips: [CGPoint]) -> HeadPose? {
        guard !leftEye.isEmpty, !rightEye.isEmpty,
              !nose.isEmpty, !outerLips.isEmpty else { return nil }

        let centroid: ([CGPoint]) -> CGPoint = { pts in
            let s = pts.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
            return CGPoint(x: s.x / CGFloat(pts.count), y: s.y / CGFloat(pts.count))
        }

        let le = centroid(leftEye)
        let re = centroid(rightEye)
        let noseTip = nose.first!
        let mouth = centroid(outerLips)

        // Roll: slope of the eye line (Vision y is bottom-left / y-up).
        let dxEye = re.x - le.x
        let dyEye = re.y - le.y
        let roll = Float(atan2(dyEye, dxEye)) // 0 when eyes level; + when right eye higher

        // Yaw: horizontal offset of the nose from the eye-line midpoint, scaled by
        // the eye span so the angle tracks how off-centre the nose is (never a
        // discontinuous flip). abs(yaw) <= ~1.2 rad (70°).
        let eyeMidX = (le.x + re.x) / 2
        let eyeSpan = max(1e-3, abs(dxEye))
        let noseOffset = (noseTip.x - eyeMidX) / eyeSpan
        let yaw = Float(max(-1.2, min(1.2, Double(noseOffset) * 0.9)))

        // Pitch: vertical distance from eye-line to nose vs nose to mouth. When
        // the person looks up, the nose sits higher relative to the mouth span.
        let eyeMidY = (le.y + re.y) / 2
        let eyeToNose = eyeMidY - noseTip.y        // + when nose below eye line
        let noseToMouth = noseTip.y - mouth.y      // + when mouth below nose
        let span = max(1e-3, eyeToNose + noseToMouth)
        let pitchRatio = (eyeToNose - noseToMouth) / span // + when eye-to-nose dominates (looking up)
        let pitch = Float(max(-0.7, min(0.7, Double(pitchRatio) * 0.8)))

        return HeadPose(yaw: yaw, pitch: pitch, roll: roll)
    }

    /// Convenience wrapper that extracts landmark point sets from a Vision
    /// observation and delegates to the pure estimator.
    static func estimate(_ obs: VNFaceObservation?) -> HeadPose? {
        guard let obs,
              let leftEye = obs.landmarks?.leftEye?.normalizedPoints, !leftEye.isEmpty,
              let rightEye = obs.landmarks?.rightEye?.normalizedPoints, !rightEye.isEmpty,
              let nose = obs.landmarks?.nose?.normalizedPoints, !nose.isEmpty,
              let outerLips = obs.landmarks?.outerLips?.normalizedPoints, !outerLips.isEmpty
        else { return nil }
        return estimate(leftEye: leftEye, rightEye: rightEye, nose: nose, outerLips: outerLips)
    }
}
