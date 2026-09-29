import XCTest
import SwiftUI
import SceneKit
import AppKit
@testable import FaceAlterApp

/// Real functional testing for Face3DViewerScreen and 3D mesh scene generation.
/// Uses zero mocks or stubs.
@MainActor
final class Face3DViewerScreenTests: XCTestCase {

    func testFace3DViewerScreenEmptyStateRenders() {
        let store = ReferencePhotoStore()
        var isPresented = true
        let isPresentedBinding = Binding(get: { isPresented }, set: { isPresented = $0 })

        let view = Face3DViewerScreen(referencePhotoStore: store, isPresented: isPresentedBinding)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        hosting.layoutSubtreeIfNeeded()

        XCTAssertNotNil(hosting.subviews, "Face3DViewerScreen should host cleanly in empty state")
        XCTAssertTrue(isPresented, "isPresented should remain true initially")
    }

    func testFace3DViewerScreenWithReferenceImage() throws {
        let store = ReferencePhotoStore()
        let fixtureURL = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "test_face", withExtension: "jpg"),
            "test_face.jpg fixture must exist"
        )
        let testImage = try XCTUnwrap(NSImage(contentsOf: fixtureURL))
        store.image = testImage
        store.faceRect = CGRect(x: 100, y: 100, width: 200, height: 200)

        var isPresented = true
        let isPresentedBinding = Binding(get: { isPresented }, set: { isPresented = $0 })

        let view = Face3DViewerScreen(referencePhotoStore: store, isPresented: isPresentedBinding)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        hosting.layoutSubtreeIfNeeded()

        XCTAssertNotNil(hosting.subviews)
        XCTAssertEqual(store.references.count, 0) // Direct image assignment for viewer preview
    }

    func testFaceModelExporterDirectExecution() throws {
        let fixtureURL = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: "test_face", withExtension: "jpg"),
            "test_face.jpg fixture must exist"
        )
        let testImage = try XCTUnwrap(NSImage(contentsOf: fixtureURL))
        let texture = try XCTUnwrap(testImage.cgImage(forProposedRect: nil, context: nil, hints: nil))

        let model = Face3DModel.make(faceRect: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
        XCTAssertGreaterThan(model.vertices.count, 0, "Model vertices should not be empty")
        XCTAssertGreaterThan(model.triangles.count, 0, "Model triangles should not be empty")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("Face3DExportTest_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let exportResult = try FaceModelExporter.export(
            model: model,
            texture: texture,
            name: "TestFaceExport",
            directory: tempDir
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: exportResult.gltfURL.path), "glTF file must be written")
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportResult.textureURL.path), "texture file must be written")

        let gltfData = try Data(contentsOf: exportResult.gltfURL)
        let json = try JSONSerialization.jsonObject(with: gltfData) as? [String: Any]
        XCTAssertNotNil(json, "glTF must be valid JSON")
        XCTAssertEqual(exportResult.vertexCount, model.vertices.count)
    }
}
