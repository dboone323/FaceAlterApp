import SwiftUI
import Vision

/// Draws the detected face landmarks over the camera preview.
///
/// `points` are FULL-IMAGE NORMALIZED coordinates ([0,1], bottom-left origin —
/// see FaceLandmarkDetector.detect). They are scaled to the view's size and
/// flipped to SwiftUI's top-left space before stroking; drawing them raw as
/// pixels (the old behavior) collapsed the whole face into a ~1pt scribble in
/// the corner.
///
/// When the full `VNFaceObservation` is available we stroke each landmark
/// REGION as its own path (face contour, eyes, brows, nose, lips) instead of
/// one polyline through all points, which is what makes the overlay read as a
/// face. Without an observation we fall back to per-point dots.
struct LandmarkOverlay: View {
    let points: [CGPoint]
    var observation: VNFaceObservation? = nil

    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                if let obs = observation, let lm = obs.landmarks {
                    let b = obs.boundingBox

                    func viewPoints(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
                        guard let pts = region?.normalizedPoints, !pts.isEmpty else { return [] }
                        return pts.map { p in
                            // face-local (bottom-left) -> full-image normalized -> view px (top-left)
                            let nx = b.minX + p.x * b.width
                            let ny = b.minY + p.y * b.height
                            return CGPoint(x: nx * size.width, y: (1 - ny) * size.height)
                        }
                    }

                    func stroke(_ region: VNFaceLandmarkRegion2D?, closed: Bool, color: Color) {
                        let pts = viewPoints(region)
                        guard pts.count > 1 else { return }
                        var path = Path()
                        path.move(to: pts[0])
                        for p in pts.dropFirst() { path.addLine(to: p) }
                        if closed { path.closeSubpath() }
                        context.stroke(path, with: .color(color), lineWidth: 1.5)
                    }

                    stroke(lm.faceContour, closed: false, color: .green)
                    stroke(lm.leftEye, closed: true, color: .cyan)
                    stroke(lm.rightEye, closed: true, color: .cyan)
                    stroke(lm.leftEyebrow, closed: false, color: .yellow)
                    stroke(lm.rightEyebrow, closed: false, color: .yellow)
                    stroke(lm.nose, closed: false, color: .orange)
                    stroke(lm.noseCrest, closed: false, color: .orange)
                    stroke(lm.medianLine, closed: false, color: .orange)
                    stroke(lm.outerLips, closed: true, color: .red)
                    stroke(lm.innerLips, closed: true, color: .pink)
                } else {
                    // No region info: draw each normalized landmark as a dot,
                    // scaled to the view so the points are actually visible.
                    for p in points {
                        let c = CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height)
                        let r: CGFloat = 2
                        context.fill(
                            Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                            with: .color(.red)
                        )
                    }
                }
            }
        }
    }
}
