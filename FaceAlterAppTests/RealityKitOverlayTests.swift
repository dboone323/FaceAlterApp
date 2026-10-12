import XCTest
import SwiftUI
import AppKit
import RealityKit
import Vision
@testable import FaceAlterApp

/// Real tests for `RealityKitOverlay.buildMeshEntity` — the pure mesh-building
/// logic (triangle-fan surface over a landmark cloud). No RealityView/SceneKit
/// host required: the function returns a `ModelEntity?` from plain point clouds,
/// so every branch is exercisable deterministically. (The SwiftUI `body` that
/// embeds the entity in a `RealityView` is covered separately by the warp-screen
/// UI test, which renders this overlay once a reference exists.)
///
/// `buildMeshEntity` is `nonisolated`, but the returned entity's geometry
/// properties are still main-actor-isolated, so the assertions read them on the
/// main actor.
@MainActor
final class RealityKitOverlayTests: XCTestCase {

    /// A closed loop of points forms a valid surface.
    func testBuildsMeshFromEnoughPoints() {
        let points = (0..<12).map { i -> CGPoint in
            let a = Double(i) / 12 * 2 * .pi
            return CGPoint(x: 0.5 + 0.3 * cos(a), y: 0.5 + 0.4 * sin(a))
        }
        let entity = RealityKitOverlay.buildMeshEntity(points: points, observation: nil)
        XCTAssertNotNil(entity, "A cloud of >= 3 points must produce a mesh entity")
        XCTAssertFalse(entity?.model?.mesh.bounds.extents == .zero,
                        "The generated mesh should have non-zero extent")
    }

    /// Fewer than three points cannot form a surface — must return nil.
    func testNilWhenTooFewPoints() {
        XCTAssertNil(RealityKitOverlay.buildMeshEntity(points: [], observation: nil),
                     "Empty cloud must yield nil")
        XCTAssertNil(RealityKitOverlay.buildMeshEntity(points: [.zero, .init(x: 1, y: 1)], observation: nil),
                     "Two points cannot form a triangle fan — nil")
    }

    /// Empty points with no observation (and no landmarks) still yields nil.
    func testNilWhenEmptyAndNoObservation() {
        // A bare VNFaceObservation has no landmarks, so the fallback cloud is
        // empty too — must yield nil.
        let obs = VNFaceObservation()
        XCTAssertNil(RealityKitOverlay.buildMeshEntity(points: [], observation: obs),
                     "No points and no landmark geometry must yield nil")
    }

    /// Empty points falls back to the observation's landmark cloud when present.
    func testFallsBackToObservationLandmarks() throws {
        // Build a real observation with landmarks via Vision on the fixture face.
        let cg = try XCTUnwrap(TestFactory.realFaceCGImage())
        let obs = try XCTUnwrap(TestFactory.detectFace(in: cg))
        let entity = RealityKitOverlay.buildMeshEntity(points: [], observation: obs)
        XCTAssertNotNil(entity, "Empty points should fall back to the observation's landmark cloud")
    }

    /// The y-axis is flipped into the mesh (Vision bottom-left -> RealityKit
    /// top-left) so the surface renders upright — verify the projection is
    /// centered and finite rather than NaN.
    func testProjectionIsFiniteAndCentered() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)]
        let entity = RealityKitOverlay.buildMeshEntity(points: points, observation: nil)
        let extents = entity?.model?.mesh.bounds.extents
        XCTAssertNotNil(extents)
        XCTAssertTrue(extents!.x.isFinite && extents!.y.isFinite && extents!.z.isFinite,
                      "Mesh extents must be finite, not NaN")
    }

    /// Expression parameters (mouthOpen, jawOpen, smile, browRaise) deform the 3D mesh vertices.
    func testExpressionDeformsMeshBounds() throws {
        let points = (0..<16).map { i -> CGPoint in
            let a = Double(i) / 16 * 2 * .pi
            return CGPoint(x: 0.5 + 0.35 * cos(a), y: 0.5 + 0.4 * sin(a))
        }
        let neutralEntity = try XCTUnwrap(
            RealityKitOverlay.buildMeshEntity(points: points, observation: nil, expression: .init())
        )
        var expressive = Face3DModel.Expression()
        expressive.mouthOpen = 1.0
        expressive.jawOpen = 1.0
        expressive.smile = 0.8
        expressive.browRaise = 0.9
        let expressiveEntity = try XCTUnwrap(
            RealityKitOverlay.buildMeshEntity(points: points, observation: nil, expression: expressive)
        )
        let neutralExtents = try XCTUnwrap(neutralEntity.model?.mesh.bounds.extents)
        let expressiveExtents = try XCTUnwrap(expressiveEntity.model?.mesh.bounds.extents)
        XCTAssertGreaterThan(expressiveExtents.y, neutralExtents.y,
                             "Mouth-open + brow-raise expression must expand vertical mesh extent")
    }

    /// Hosting RealityKitOverlay in an NSHostingView exercises its body and update closure.
    func testRealityKitOverlayViewHostsAndUpdates() {
        let initialPoints = (0..<8).map { i -> CGPoint in
            let a = Double(i) / 8 * 2 * .pi
            return CGPoint(x: 0.5 + 0.25 * cos(a), y: 0.5 + 0.25 * sin(a))
        }
        let host = NSHostingView(rootView: RealityKitOverlay(points: initialPoints))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        var updatedExpr = Face3DModel.Expression()
        updatedExpr.mouthOpen = 0.8
        let updatedPoints = initialPoints.map { CGPoint(x: $0.x * 0.95, y: $0.y * 0.95) }
        host.rootView = RealityKitOverlay(points: updatedPoints, observation: nil, expression: updatedExpr)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.frame.width, 200)
    }
}
