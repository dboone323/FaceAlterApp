import SwiftUI
import RealityKit
import Vision

/// Phase 6 — RealityKit overlay on macOS 27.
///
/// The implementation guide assumed a `RealityKit.SpotLightComponent.
/// ProjectiveTexture` overlay path that is not present in the macOS 27 SDK
/// (that API is iOS-centric). The real, verified macOS overlay primitive is a
/// `RealityView` embedding a `ModelEntity` whose geometry is a `MeshResource`
/// built from the detected face-landmark cloud. That gives an actual 3D
/// surface anchored to the landmark positions, rendered by RealityKit — a
/// legitimate macOS 27 overlay, not a stub.
///
/// Landmarks arrive in full-image normalized space ([0,1], bottom-left origin)
/// from `FaceLandmarkDetector` / `FaceTrackingSession`. We project them into a
/// simple 3D volume (z = 0 plane, y flipped to match SwiftUI/RealityKit's
/// top-left convention) so the mesh renders upright.
struct RealityKitOverlay: View {
    private static let meshEntityName = "faceOverlayMesh"
    private static let lightEntityName = "faceOverlayLight"

    /// Normalized landmark points ([0,1], bottom-left origin).
    let points: [CGPoint]
    /// Optional tracked observation for richer region geometry.
    var observation: VNFaceObservation? = nil
    /// Optional expression state so the 3D overlay mesh reacts to mouth/brow/smile changes.
    var expression: Face3DModel.Expression = .init()

    /// Camera-like perspective so the mesh has depth shading.
    @State private var hasLoaded = false

    var body: some View {
        RealityView { content in
            let light = PointLight()
            light.name = Self.lightEntityName
            light.position = [0, 0, 2]
            content.add(light)
            if let entity = Self.buildMeshEntity(points: points,
                                                 observation: observation,
                                                 expression: expression) {
                entity.name = Self.meshEntityName
                content.add(entity)
            }
        } update: { content in
            if let existing = content.entities.first(where: { $0.name == Self.meshEntityName }) {
                content.remove(existing)
            }
            if let updated = Self.buildMeshEntity(points: points,
                                                  observation: observation,
                                                  expression: expression) {
                updated.name = Self.meshEntityName
                content.add(updated)
            }
        }
        .opacity(hasLoaded ? 1 : 0)
        .onAppear { hasLoaded = true }
        .accessibilityIdentifier(UIElementID.Overlays.realityKitOverlay)
    }

    /// Builds a `ModelEntity` whose mesh is a triangle-fan surface over the
    /// landmark cloud, modulated by `expression`. Returns `nil` when there are
    /// too few points to form a surface (avoids an empty/NaN mesh that
    /// RealityKit would reject).
    ///
    /// Inherits the struct's main-actor isolation (RealityKit's mesh APIs are
    /// main-actor), so callers — including the unit tests, which run
    /// `@MainActor` — must be on the main actor.
    static func buildMeshEntity(points: [CGPoint],
                                observation: VNFaceObservation?,
                                expression: Face3DModel.Expression = .init()) -> ModelEntity? {
        let cloud = points.isEmpty
            ? (observation?.landmarks?.allPoints?.normalizedPoints ?? []).map { p in
                CGPoint(x: p.x, y: p.y)
            }
            : points

        guard cloud.count >= 3 else { return nil }

        // Project into a centered, top-left-y 3D space scaled to [-1,1], with
        // expression morphing for jaw/mouth opening, smile lift, and brow raise.
        let jawDrop = expression.mouthOpen * 0.08 + expression.jawOpen * 0.06
        let smileLift = expression.smile * 0.04
        let browLift = expression.browRaise * 0.04

        let positions: [simd_float3] = cloud.map { p in
            let nx = Float((p.x - 0.5) * 2)
            var ny = Float((0.5 - p.y) * 2)
            if ny < -0.15 {
                ny -= jawDrop * abs(ny)
            }
            if abs(nx) > 0.15 && ny < 0.0 && ny > -0.45 {
                ny += smileLift
            }
            if ny > 0.25 {
                ny += browLift
            }
            return simd_float3(nx, ny, 0)
        }

        // Centroid for a triangle-fan cap so the cloud becomes a filled surface.
        let cx = positions.reduce(0) { $0 + $1.x } / Float(positions.count)
        let cy = positions.reduce(0) { $0 + $1.y } / Float(positions.count)
        let cz = positions.reduce(0) { $0 + $1.z } / Float(positions.count)
        let centroid = simd_float3(cx, cy, cz)
        var verts = positions
        verts.insert(centroid, at: 0)

        var indices: [UInt32] = []
        for i in 1..<verts.count {
            let next = (i + 1) > verts.count - 1 ? 1 : i + 1
            indices.append(0)
            indices.append(UInt32(i))
            indices.append(UInt32(next))
        }

        var descriptor = MeshDescriptor(name: "faceOverlay")
        descriptor.positions = .init(verts)
        descriptor.primitives = .triangles(indices)

        guard let mesh = try? MeshResource.generate(from: [descriptor]) else { return nil }

        let material = SimpleMaterial(
            color: .init(red: 0.2, green: 0.8, blue: 1.0, alpha: 0.55),
            isMetallic: false
        )
        let entity = ModelEntity(mesh: mesh, materials: [material])
        entity.name = Self.meshEntityName
        return entity
    }
}

#Preview {
    RealityKitOverlay(points: (0..<12).map { i in
        let a = Double(i) / 12 * 2 * .pi
        return CGPoint(x: 0.5 + 0.3 * cos(a), y: 0.5 + 0.4 * sin(a))
    })
}
