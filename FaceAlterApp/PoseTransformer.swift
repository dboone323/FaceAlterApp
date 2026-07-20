import Foundation
import CoreGraphics

/// Applies a weak-perspective 3D rotation to a set of 2D landmarks (in
/// normalised, image-centred coordinates) so the overlaid face appears to turn
/// in depth rather than merely sliding in 2D.
///
/// We rotate the reference's landmarks by the *difference* between the live pose
/// and the reference pose. Because the reference photo was (usually) captured
/// near-frontal, subtracting its pose cancels the reference's own orientation
/// and leaves the live head motion as the only 3D deformation — which the
/// subsequent 2D TPS warp then fits to the live landmarks.
enum PoseTransformer {

    /// Rotate `points` (normalised, centred so (0,0) is the face centre, y-up)
    /// by `yaw` around Y, `pitch` around X, `roll` around Z (all radians).
    /// Returns points in the same centred, normalised space.
    static func rotate(points: [CGPoint], yaw: Float, pitch: Float, roll: Float) -> [CGPoint] {
        let y = Double(yaw), p = Double(pitch), r = Double(roll)
        let (sY, cY) = (sin(y), cos(y))
        let (sX, cX) = (sin(p), cos(p))
        let (sZ, cZ) = (sin(r), cos(r))

        return points.map { pt in
            let x = Double(pt.x), yc = Double(pt.y), z = 0.0
            // Yaw (around Y): x,z plane — z is synthetic.
            let x1 = cY * x + sY * z
            let z1 = -sY * x + cY * z
            // Pitch (around X): y,z plane.
            let y2 = cX * yc - sX * z1
            let z2 = sX * yc + cX * z1
            // Roll (around Z): x,y plane.
            let x3 = cZ * x1 - sZ * y2
            let y3 = sZ * x1 + cZ * y2
            // Weak-perspective foreshortening: points rotated "toward" the camera
            // (z2 > 0) shrink slightly, points rotated "away" grow slightly. This
            // is the 2.5D cue that sells the turn.
            let scale = 1.0 + z2 * 0.25
            return CGPoint(x: x3 / scale, y: y3 / scale)
        }
    }
}
