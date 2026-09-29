import SwiftUI
import SceneKit
import AppKit
import UniformTypeIdentifiers

/// REAL 3D viewer: shows the fitted face mesh (Face3DModel built from the
/// DETECTED reference face rect, textured with the actual reference photo) in a
/// SceneKit `SceneView` with full rotate/zoom camera control, and exports it as
/// a real glTF (.gltf + .bin + .png) via `FaceModelExporter.export`.
struct Face3DViewerScreen: View {
    @ObservedObject var referencePhotoStore: ReferencePhotoStore
    @Binding var isPresented: Bool

    @State private var exportMessage: (title: String, message: String)? = nil
    @State private var showExportAlert = false
    /// Scene + model cache: makeScene() rebuilds the vertex/normal/UV buffers
    /// and recomputes vertexNormals on every call, so calling it from body
    /// rebuilt everything on EVERY body evaluation. The scene is now built
    /// once per reference (image identity + detected face rect) and cached;
    /// refreshSceneCache() also memoizes the fitted model so the export path
    /// reuses it instead of calling fittedModel() a second time.
    @State private var cachedScene: SCNScene? = nil
    @State private var cachedModel: Face3DModel? = nil
    @State private var sceneCacheKey: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    isPresented = false
                } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Close 3D Viewer")
                .accessibilityIdentifier(UIElementID.Viewer3D.closeButton)

                Spacer()

                Text("3D Face Model")
                    .font(.headline)
                    .accessibilityIdentifier(UIElementID.Viewer3D.titleLabel)

                Spacer()

                Button {
                    exportModel()
                } label: {
                    Label("Export 3D Model", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .disabled(referencePhotoStore.image == nil)
                .accessibilityLabel("Export 3D Model")
                .accessibilityHint("Exports the fitted face mesh and texture as a glTF file")
                .accessibilityIdentifier(UIElementID.Viewer3D.exportButton)
            }
            .padding()

            if let scene = cachedScene {
                SceneView(scene: scene,
                          options: [.allowsCameraControl, .autoenablesDefaultLighting])
                    .accessibilityLabel("3D face mesh viewer")
                    .accessibilityHint("Drag to rotate, pinch or scroll to zoom the fitted face mesh")
                    .accessibilityIdentifier("face3DViewerSceneView")
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "person.crop.square.badge.camera")
                        .font(.system(size: 40))
                    Text("Take or upload a reference photo with a detected face to see its 3D model.")
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundColor(.secondary)
                .accessibilityIdentifier("face3DViewerEmptyState")
            }
        }
        .alert(isPresented: $showExportAlert) {
            if let m = exportMessage {
                return Alert(title: Text(m.title), message: Text(m.message),
                             dismissButton: .default(Text("OK")))
            }
            return Alert(title: Text("Export"), message: Text("Unknown result"))
        }
        .onAppear { refreshSceneCache() }
        .onChange(of: referenceFingerprint) { refreshSceneCache() }
    }

    // MARK: - Fitted mesh

    /// The fitted face model: mesh UVs laid out from the store's DETECTED face
    /// rect so the reference photo's actual face pixels texture the mesh.
    private func fittedModel() -> Face3DModel? {
        guard let img = referencePhotoStore.image,
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        var rect = CGRect(x: 0.15, y: 0.15, width: 0.7, height: 0.7)
        if let fr = referencePhotoStore.faceRect, w > 0, h > 0, fr.width > 0, fr.height > 0 {
            rect = CGRect(x: fr.minX / w, y: fr.minY / h,
                          width: fr.width / w, height: fr.height / h)
        }
        return Face3DModel.make(faceRect: rect)
    }

    /// Fingerprint of everything the scene depends on: the reference image
    /// instance (identity, not pixels) plus the detected face rect. It only
    /// changes when the reference actually changes, so per-frame body
    /// re-evaluations (e.g. from landmark updates) don't rebuild the scene.
    private var referenceFingerprint: String {
        let imageID = referencePhotoStore.image.map { String(ObjectIdentifier($0).hashValue) } ?? "none"
        if let r = referencePhotoStore.faceRect {
            return "\(imageID)|\(r.minX),\(r.minY),\(r.width),\(r.height)"
        }
        return "\(imageID)|default"
    }

    /// Rebuilds the cached scene (and fitted model) only when the reference
    /// fingerprint changed since the last build. Called from onAppear /
    /// onChange -- never from body, since mutating @State during body
    /// evaluation would re-trigger evaluation.
    private func refreshSceneCache() {
        let key = referenceFingerprint
        guard key != sceneCacheKey else { return }
        sceneCacheKey = key
        guard let model = fittedModel() else {
            cachedModel = nil
            cachedScene = nil
            return
        }
        cachedModel = model
        cachedScene = buildScene(from: model)
    }

    /// Builds the SceneKit scene: SCNGeometry straight from the model's real
    /// vertex/normal/UV/triangle buffers, textured with the reference photo.
    private func buildScene(from model: Face3DModel) -> SCNScene? {
        guard let image = referencePhotoStore.image else { return nil }

        let vertices = model.vertices.map { SCNVector3($0.x, $0.y, $0.z) }
        let vertexSource = SCNGeometrySource(vertices: vertices)

        let normals = Face3DModel.vertexNormals(vertices: model.vertices, triangles: model.triangles)
            .map { SCNVector3($0.x, $0.y, $0.z) }
        let normalSource = SCNGeometrySource(normals: normals)

        // Model UVs are top-left (Core Graphics); SceneKit samples bottom-left.
        let uvs = model.uvs.map { CGPoint(x: $0.x, y: 1 - $0.y) }
        let uvSource = SCNGeometrySource(textureCoordinates: uvs)

        let indexData = model.triangles.withUnsafeBufferPointer { Data(buffer: $0) }
        let element = SCNGeometryElement(data: indexData,
                                         primitiveType: .triangles,
                                         primitiveCount: model.triangles.count / 3,
                                         bytesPerIndex: MemoryLayout<UInt16>.size)

        let geometry = SCNGeometry(sources: [vertexSource, normalSource, uvSource],
                                   elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.isDoubleSided = true
        material.lightingModel = .physicallyBased
        material.roughness.contents = 0.85
        material.metalness.contents = 0.0
        geometry.materials = [material]

        let scene = SCNScene()
        scene.background.contents = NSColor.windowBackgroundColor
        let node = SCNNode(geometry: geometry)
        scene.rootNode.addChildNode(node)

        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.position = SCNVector3(0, 0, 3.2)
        scene.rootNode.addChildNode(cameraNode)
        return scene
    }

    // MARK: - Export

    /// Exports the fitted mesh + reference texture as a real glTF 2.0 triple
    /// (.gltf JSON, .bin buffers, .png texture) into a user-chosen directory.
    private func exportModel() {
        // Warm the cache first (e.g. export pressed before onAppear ran), then
        // reuse the memoized fitted model instead of calling fittedModel() again.
        refreshSceneCache()
        guard let model = cachedModel,
              let img = referencePhotoStore.image,
              let texture = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            exportMessage = (title: "Export Failed",
                             message: "No fitted face model available. Add a reference photo first.")
            showExportAlert = true
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose a folder for the glTF export (.gltf + .bin + .png)"
        panel.begin { response in
            guard response == .OK, let dir = panel.url else { return }
            let name = "FaceAlterFace_\(Int(Date().timeIntervalSince1970))"
            do {
                let result = try FaceModelExporter.export(model: model, texture: texture,
                                                          name: name, directory: dir)
                exportMessage = (title: "Export Complete",
                                 message: "Wrote \(result.gltfURL.lastPathComponent) (\(result.vertexCount) vertices, \(result.triangleCount) triangles) with texture \(result.textureURL.lastPathComponent) to \(dir.path).")
                showExportAlert = true
                NSWorkspace.shared.activateFileViewerSelecting([result.gltfURL])
            } catch {
                exportMessage = (title: "Export Failed", message: error.localizedDescription)
                showExportAlert = true
            }
        }
    }
}
