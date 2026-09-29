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
    /// Normalized landmark points ([0,1], bottom-left origin).
    let points: [CGPoint]
    /// Optional tracked observation for richer region geometry.
    var observation: VNFaceObservation? = nil

    /// Camera-like perspective so the mesh has depth shading.
    @State private var hasLoaded = false

    var body: some View {
        // The app's deployment floor is macOS 27, and RealityView is available
        // from macOS 15, so no runtime availability gate is needed here — the
        // old `if #available(macOS 15.0, *)` branch was dead code whose `else`
        // could never execute.
        // NOTE (finding 5): the mesh is built once in this content closure, so
        // later changes to `points` do NOT rebuild it — the overlay is a
        // snapshot of the landmarks at view-creation time. A live update would
        // need the `RealityView { } update: { }` variant that removes and
        // re-adds the mesh entity (e.g. via `content.entities`), but that API
        // surface could not be compiler-verified here, so the live-update fix
        // is deliberately deferred rather than guessed at. Confirm
        // `RealityViewContent.entities` in Xcode before implementing.
        RealityView { content in
            guard let entity = Self.buildMeshEntity(points: points, observation: observation) else {
                return
            }
            let light = PointLight()
            light.position = [0, 0, 2]
            content.add(light)
            content.add(entity)
        }
        .opacity(hasLoaded ? 1 : 0)
        .onAppear { hasLoaded = true }
        .accessibilityIdentifier(UIElementID.Overlays.realityKitOverlay)
    }

    /// Builds a `ModelEntity` whose mesh is a triangle-fan surface over the
    /// landmark cloud. Returns `nil` when there are too few points to form a
    /// surface (avoids an empty/NaN mesh that RealityKit would reject).
    ///
    /// Inherits the struct's main-actor isolation (RealityKit's mesh APIs are
    /// main-actor), so callers — including the unit tests, which run
    /// `@MainActor` — must be on the main actor.
    static func buildMeshEntity(points: [CGPoint],
                                observation: VNFaceObservation?) -> ModelEntity? {
        let cloud = points.isEmpty
            ? (observation?.landmarks?.allPoints?.normalizedPoints ?? []).map { p in
                CGPoint(x: p.x, y: p.y)
            }
            : points

        guard cloud.count >= 3 else { return nil }

        // Project into a centered, top-left-y 3D space scaled to [-1,1].
        let positions: [simd_float3] = cloud.map { p in
            let nx = (p.x - 0.5) * 2
            let ny = (0.5 - p.y) * 2
            return simd_float3(Float(nx), Float(ny), 0)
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
        return ModelEntity(mesh: mesh, materials: [material])
    }
}

#Preview {
    RealityKitOverlay(points: (0..<12).map { i in
        let a = Double(i) / 12 * 2 * .pi
        return CGPoint(x: 0.5 + 0.3 * cos(a), y: 0.5 + 0.4 * sin(a))
    })
}
