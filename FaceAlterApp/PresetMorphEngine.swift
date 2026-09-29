import Foundation
import CoreGraphics
import Vision

/// Morphing engine that mathematically deforms face landmark geometry to match
/// distinct preset archetypes (Male, Female, Alien, Dog, Cat).
///
/// Used in the Thin Plate Spline (TPS) warp pipeline to shift target control
/// points, driving real GPU pixel deformations.
public enum PresetMorphEngine {

    /// Deforms full-image normalized landmarks according to the active preset archetype.
    /// - Parameters:
    ///   - points: Landmarks in full-image normalized space ([0, 1], bottom-left).
    ///   - observation: Vision face observation for precise regional landmark indexing.
    ///   - preset: The target face preset archetype.
    ///   - intensity: Blend weight (0.0 = identity, 1.0 = full effect).
    /// - Returns: Shifted landmark points with unchanged array count.
    public static func deform(
        points: [CGPoint],
        observation: VNFaceObservation? = nil,
        preset: FacePresetType,
        intensity: CGFloat = 1.0
    ) -> [CGPoint] {
        guard preset != .none, !points.isEmpty, intensity > 0.001 else {
            return points
        }

        // Bounding box in full-image normalized space
        let bbox = observation?.boundingBox ?? boundingBox(of: points)
        let midX = bbox.midX
        let midY = bbox.midY
        let w = bbox.width
        let h = bbox.height

        guard w > 0.001, h > 0.001 else { return points }

        // Standard 68-point Vision landmark indices:
        // 0..<17: Face contour (0=right jaw/ear, 8=chin, 16=left jaw/ear)
        // 17..<22: Left eyebrow
        // 22..<27: Right eyebrow
        // 27..<36: Nose (27..30 bridge, 31..35 nostrils)
        // 36..<42: Left eye
        // 42..<48: Right eye
        // 48..<60: Outer lips
        // 60..<68: Inner lips
        let isStandard68 = points.count == 68

        return points.enumerated().map { idx, p in
            var offset = CGPoint.zero

            switch preset {
            case .none:
                break

            case .male:
                // Masculine chiseled: widen lower jaw contour, flatten chin, lower brow
                if isStandard68 {
                    if (idx >= 3 && idx <= 5) || (idx >= 11 && idx <= 13) {
                        // Flared gonial angle (mandibular width)
                        let sign: CGFloat = p.x < midX ? -1.0 : 1.0
                        offset.x += sign * 0.045 * w * intensity
                    } else if idx == 8 {
                        // Flatten/square chin
                        offset.y += 0.02 * h * intensity
                    } else if idx >= 17 && idx <= 26 {
                        // Lower brow ridge for chiseled look
                        offset.y -= 0.025 * h * intensity
                    }
                } else {
                    // Fallback generic morph
                    if p.y < midY {
                        let sign: CGFloat = p.x < midX ? -1.0 : 1.0
                        offset.x += sign * 0.03 * w * intensity
                    }
                }

            case .female:
                // Feminine glamour: taper jawline inward, lift cheeks, enlarge eye openness
                if isStandard68 {
                    if idx >= 4 && idx <= 12 {
                        // Narrow V-shape jaw
                        let towardCenter = (midX - p.x) * 0.16 * intensity
                        offset.x += towardCenter
                    } else if (idx >= 37 && idx <= 38) || (idx >= 43 && idx <= 44) {
                        // Lift upper eyelids
                        offset.y += 0.02 * h * intensity
                    } else if (idx >= 40 && idx <= 41) || (idx >= 46 && idx <= 47) {
                        // Lower bottom eyelids slightly for larger eyes
                        offset.y -= 0.015 * h * intensity
                    } else if idx >= 17 && idx <= 26 {
                        // Arched eyebrows
                        offset.y += 0.02 * h * intensity
                    }
                } else {
                    if p.y < midY {
                        let towardCenter = (midX - p.x) * 0.12 * intensity
                        offset.x += towardCenter
                    }
                }

            case .alien:
                // Extraterrestrial archetype:
                // - Huge magnified eyes scaled radially outward from eye centers
                // - Sharp chin taper (drastically compressed jaw contour towards center)
                // - Expanded forehead / temples
                if isStandard68 {
                    if idx >= 36 && idx <= 41 {
                        // Left eye radial expansion
                        let eyeCenter = centroid(points[36..<42])
                        let dir = CGPoint(x: p.x - eyeCenter.x, y: p.y - eyeCenter.y)
                        offset.x += dir.x * 0.65 * intensity
                        offset.y += dir.y * 0.65 * intensity
                    } else if idx >= 42 && idx <= 47 {
                        // Right eye radial expansion
                        let eyeCenter = centroid(points[42..<48])
                        let dir = CGPoint(x: p.x - eyeCenter.x, y: p.y - eyeCenter.y)
                        offset.x += dir.x * 0.65 * intensity
                        offset.y += dir.y * 0.65 * intensity
                    } else if idx >= 4 && idx <= 12 {
                        // Sharp chin V-taper
                        let taperFactor = (1.0 - abs(p.y - bbox.minY) / (h * 0.6))
                        let towardCenter = (midX - p.x) * 0.42 * max(0, taperFactor) * intensity
                        offset.x += towardCenter
                        // Pull chin downward slightly
                        if idx == 8 {
                            offset.y -= 0.035 * h * intensity
                        }
                    } else if idx == 0 || idx == 1 || idx == 15 || idx == 16 {
                        // Expand temples/cranium
                        let sign: CGFloat = p.x < midX ? -1.0 : 1.0
                        offset.x += sign * 0.06 * w * intensity
                    }
                } else {
                    // Generic alien morph
                    if p.y > midY {
                        let sign: CGFloat = p.x < midX ? -1.0 : 1.0
                        offset.x += sign * 0.05 * w * intensity
                    } else {
                        offset.x += (midX - p.x) * 0.35 * intensity
                    }
                }

            case .dog:
                // Puppy filter: widen lower face/muzzle, pull nose downward toward mouth
                if isStandard68 {
                    if idx >= 31 && idx <= 35 {
                        // Lower nose tip and nostrils towards mouth
                        offset.y -= 0.035 * h * intensity
                        // Widen nose wings
                        let sign: CGFloat = p.x < midX ? -1.0 : 1.0
                        offset.x += sign * 0.02 * w * intensity
                    } else if idx >= 48 && idx <= 59 {
                        // Widen mouth contour for cute puppy smile
                        let sign: CGFloat = p.x < midX ? -1.0 : 1.0
                        offset.x += sign * 0.035 * w * intensity
                    } else if idx >= 3 && idx <= 13 {
                        // Plump puppy cheeks
                        let sign: CGFloat = p.x < midX ? -1.0 : 1.0
                        offset.x += sign * 0.03 * w * intensity
                    }
                } else {
                    if p.y < midY {
                        let sign: CGFloat = p.x < midX ? -1.0 : 1.0
                        offset.x += sign * 0.025 * w * intensity
                    }
                }

            case .cat:
                // Kitty filter: cat-eye upward tilt on outer eye corners, delicate narrow chin
                if isStandard68 {
                    if idx == 36 || idx == 45 {
                        // Outer eye corners tilted up and out
                        let sign: CGFloat = idx == 36 ? -1.0 : 1.0
                        offset.x += sign * 0.03 * w * intensity
                        offset.y += 0.035 * h * intensity
                    } else if idx >= 5 && idx <= 11 {
                        // Taper lower jaw into small kitten chin
                        let towardCenter = (midX - p.x) * 0.22 * intensity
                        offset.x += towardCenter
                    } else if idx >= 31 && idx <= 35 {
                        // Small delicate cat nose
                        let towardMid = (midX - p.x) * 0.15 * intensity
                        offset.x += towardMid
                    }
                } else {
                    if p.y > midY {
                        offset.y += 0.02 * h * intensity
                    } else {
                        offset.x += (midX - p.x) * 0.15 * intensity
                    }
                }
            }

            return CGPoint(
                x: max(0.0, min(1.0, p.x + offset.x)),
                y: max(0.0, min(1.0, p.y + offset.y))
            )
        }
    }

    private static func boundingBox(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: max(0.01, maxX - minX), height: max(0.01, maxY - minY))
    }

    private static func centroid(_ points: ArraySlice<CGPoint>) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let sumX = points.reduce(0) { $0 + $1.x }
        let sumY = points.reduce(0) { $0 + $1.y }
        let count = CGFloat(points.count)
        return CGPoint(x: sumX / count, y: sumY / count)
    }
}
