import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics
import AppKit
import UniformTypeIdentifiers
import Vision

struct VisualEffectView: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct WarpScreen: View {
    @ObservedObject var referencePhotoStore: ReferencePhotoStore
    @ObservedObject var landmarkDetector: FaceLandmarkDetector
    @ObservedObject var cameraModel: CameraModel
    @Binding var isPresented: Bool

    @State private var selectedFilter: FilterType = .none
    @State private var selectedPreset: FacePresetType = .none
    @State private var settings = FaceBlendSettings()
    @State private var blendedImage: NSImage?
    @State private var currentTelemetry = WarpExecutionTelemetry()
    @State private var isProcessing = false
    @State private var pendingUpdate = false
    @State private var showUploadError = false
    @State private var uploadError: (title: String, message: String)? = nil
    /// Panel drag offset so the Blend Settings popup can be moved out of the way
    /// of the live overlay (it otherwise sits over the face region).
    @State private var panelOffset = CGSize.zero
    /// Offset captured when a panel drag begins. DragGesture.translation is
    /// relative to the drag START, so adding it to the running offset on every
    /// onChanged event compounds and the panel runs away. Instead each event's
    /// translation is added to this drag-start snapshot, which is persisted
    /// when the drag ends.
    @State private var panelDragStartOffset = CGSize.zero
    /// Throttle for the per-frame warp: the live camera fires landmark updates
    /// ~30x/sec; re-warping every one is what caused the laggy refresh. We cap
    /// the automatic re-warp to ~20fps and let manual control changes bypass it.
    @State private var lastWarpTime: CFTimeInterval = 0
    private let warpInterval: CFTimeInterval = 1.0 / 20.0

    // Phase 3 toggles & comparison slider
    @State private var splitPosition: CGFloat = 0.5
    @State private var isSplitViewEnabled = false
    @State private var showLandmarks = true
    @State private var show3DMesh = true

    var body: some View {
        ZStack {
            if isSplitViewEnabled {
                BeforeAfterSplitView(splitPosition: $splitPosition) {
                    CameraView(session: cameraModel.session)
                        .edgesIgnoringSafeArea(.all)
                } altered: {
                    if let image = blendedImage {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .edgesIgnoringSafeArea(.all)
                            .accessibilityIdentifier(UIElementID.Warp.blendedImage)
                            .accessibilityValue(currentTelemetry.accessibilitySummary)
                    } else {
                        CameraView(session: cameraModel.session)
                            .edgesIgnoringSafeArea(.all)
                    }
                }
                .edgesIgnoringSafeArea(.all)
            } else {
                CameraView(session: cameraModel.session)
                    .edgesIgnoringSafeArea(.all)

                if let image = blendedImage {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .edgesIgnoringSafeArea(.all)
                        .accessibilityIdentifier(UIElementID.Warp.blendedImage)
                        .accessibilityValue(currentTelemetry.accessibilitySummary)
                }
            }

            if showLandmarks, let points = landmarkDetector.landmarkPoints {
                LandmarkOverlay(points: points,
                                observation: landmarkDetector.currentObservation)
                    .edgesIgnoringSafeArea(.all)
                    .allowsHitTesting(false)
            }

            if show3DMesh, let points = landmarkDetector.landmarkPoints {
                RealityKitOverlay(points: points,
                                  observation: landmarkDetector.currentObservation)
                    .edgesIgnoringSafeArea(.all)
                    .allowsHitTesting(false)
            }

            // Real error surface: when the Metal warp pipeline fails, show the
            // failure instead of silently pretending the un-warped reference is
            // a successful warp (WarpPipeline now throws; the compositor
            // publishes the message here).
            if let warpError = landmarkDetector.warpError {
                VStack {
                    Label(warpError, systemImage: "exclamationmark.triangle.fill")
                        .padding(10)
                        .background(Color.red.opacity(0.85))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                        .padding(.top, 48)
                        .accessibilityLabel("Warp Error")
                        .accessibilityHint("The face warp failed; the live camera frame is shown unmodified")
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Button {
                        isPresented = false
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Back")
                    .accessibilityHint("Close the warp screen and return to the camera view")
                    .accessibilityIdentifier(UIElementID.Warp.backButton)

                    Button {
                        chooseReferencePhoto()
                    } label: {
                        Label("Upload Reference", systemImage: "photo.on.rectangle")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Upload Reference Photo")
                    .accessibilityHint("Select a photo from disk to use as the warp reference on this screen")
                    .accessibilityIdentifier(UIElementID.Warp.uploadReferenceButton)

                    // Overlay & Comparison Toggles
                    Button {
                        isSplitViewEnabled.toggle()
                    } label: {
                        Image(systemName: isSplitViewEnabled ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Toggle Before After Split")
                    .accessibilityIdentifier(UIElementID.Warp.toggleSplitButton)

                    Button {
                        showLandmarks.toggle()
                    } label: {
                        Image(systemName: showLandmarks ? "point.3.filled.connected.trianglepath.dotted" : "point.3.connected.trianglepath.dotted")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Toggle Landmarks")
                    .accessibilityIdentifier(UIElementID.Warp.toggleLandmarksButton)

                    Button {
                        show3DMesh.toggle()
                    } label: {
                        Image(systemName: show3DMesh ? "cube.transparent.fill" : "cube.transparent")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Toggle 3D Mesh")
                    .accessibilityIdentifier(UIElementID.Warp.toggleMeshButton)

                    // Live Telemetry HUD Badge
                    Text(currentTelemetry.displayBadgeText)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.65))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                        .accessibilityIdentifier(UIElementID.Warp.telemetryBadge)

                    Spacer()

                    if let url = landmarkDetector.savedVideoURL {
                        Button {
                            openURL(url)
                        } label: {
                            Label("Open Last Recording", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Open Last Recording")
                        .accessibilityHint("Open the directory containing the last recorded video")
                        .accessibilityIdentifier(UIElementID.Warp.openRecordingButton)
                    }
                }
                .padding(.horizontal)

                Spacer()

                VStack(spacing: 12) {
                    // Drag handle: lets the user move the whole panel so it
                    // stops blocking the live overlay / face region.
                    HStack {
                        Image(systemName: "line.horizontal.3")
                            .foregroundColor(.secondary)
                        Text("Blend Settings")
                            .font(.headline)
                        Spacer()
                    }
                    .padding(.top, 4)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Blend Settings Panel")
                    .accessibilityHint("Drag to move this panel out of the way")
                    .accessibilityIdentifier(UIElementID.Warp.blendSettingsPanel)
                    .gesture(DragGesture()
                        .onChanged { value in
                            panelOffset = CGSize(width: panelDragStartOffset.width + value.translation.width,
                                                 height: panelDragStartOffset.height + value.translation.height)
                        }
                        .onEnded { _ in
                            panelDragStartOffset = panelOffset
                        }
                    )

                    // Presets Shelf
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Presets")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        PresetCarouselView(selectedPreset: $selectedPreset)
                            .accessibilityIdentifier(UIElementID.Warp.presetStrip)
                    }

                    Picker("Filter", selection: $selectedFilter) {
                        ForEach(FilterType.allCases) { filter in
                            Text(filter.displayName).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Filter Selection")
                    .accessibilityHint("Choose the image filter to apply")
                    .accessibilityIdentifier(UIElementID.Warp.filterPicker)

                    Picker("Blend Mode", selection: $settings.mode) {
                        ForEach(FaceBlendMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .accessibilityLabel("Blend Mode Selection")
                    .accessibilityHint("Choose how to blend the warped face with the background")
                    .accessibilityIdentifier(UIElementID.Warp.blendModePicker)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Strength")
                            Spacer()
                            Text(String(format: "%.2f", settings.strength))
                        }
                        Slider(value: $settings.strength, in: 0.0...1.0)
                            .accessibilityLabel("Blend Strength")
                            .accessibilityValue(String(format: "%.2f", settings.strength))
                            .accessibilityHint("Adjust the blend strength from 0 to 1")
                            .accessibilityIdentifier(UIElementID.Warp.strengthSlider)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Feather")
                            Spacer()
                            Text(String(format: "%.0f px", settings.edgeFeather))
                        }
                        Slider(value: $settings.edgeFeather, in: 0.0...50.0)
                            .accessibilityLabel("Edge Feather")
                            .accessibilityValue(String(format: "%.0f pixels", settings.edgeFeather))
                            .accessibilityHint("Adjust edge feathering from 0 to 50 pixels")
                            .accessibilityIdentifier(UIElementID.Warp.edgeFeatherSlider)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Brightness")
                            Spacer()
                            Text(String(format: "%+.2f", settings.brightness))
                        }
                        Slider(value: $settings.brightness, in: -0.5...0.5)
                            .accessibilityLabel("Image Brightness")
                            .accessibilityValue(String(format: "%+.2f", settings.brightness))
                            .accessibilityHint("Adjust brightness from -0.5 to 0.5")
                            .accessibilityIdentifier(UIElementID.Warp.brightnessSlider)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Contrast")
                            Spacer()
                            Text(String(format: "%.2f", settings.contrast))
                        }
                        Slider(value: $settings.contrast, in: 0.5...1.5)
                            .accessibilityLabel("Image Contrast")
                            .accessibilityValue(String(format: "%.2f", settings.contrast))
                            .accessibilityHint("Adjust contrast from 0.5 to 1.5")
                            .accessibilityIdentifier(UIElementID.Warp.contrastSlider)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Temperature")
                            Spacer()
                            Text(String(format: "%+.2f", settings.temperature))
                        }
                        Slider(value: $settings.temperature, in: -1.0...1.0)
                            .accessibilityLabel("Color Temperature")
                            .accessibilityValue(String(format: "%+.2f", settings.temperature))
                            .accessibilityHint("Adjust color temperature from -1 (cool) to 1 (warm)")
                            .accessibilityIdentifier(UIElementID.Warp.temperatureSlider)
                    }

                    Divider()

                    Button {
                        captureStill()
                    } label: {
                        Label("Capture Still", systemImage: "camera")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(blendedImage == nil)
                    .accessibilityLabel("Capture Still Photo")
                    .accessibilityHint("Save the current blended face image as a photo")
                    .accessibilityIdentifier(UIElementID.Warp.captureStillButton)

                    Button {
                        if landmarkDetector.isRecordingVideo {
                            Task { await landmarkDetector.stopVideoRecording() }
                        } else {
                            // Warp-screen recording: the blend loop below feeds
                            // composed frames via recordFrame.
                            landmarkDetector.startVideoRecording(source: .warp)
                        }
                    } label: {
                        if landmarkDetector.isRecordingVideo {
                            Label("Stop Recording", systemImage: "stop.circle.fill")
                                .foregroundColor(.red)
                        } else {
                            Label("Record Video", systemImage: "video.badge.plus")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityLabel(landmarkDetector.isRecordingVideo ? "Stop Video Recording" : "Start Video Recording")
                    .accessibilityHint(landmarkDetector.isRecordingVideo ? "Stop recording video of the warped face" : "Start recording video of the warped face")
                    .accessibilityIdentifier(UIElementID.Warp.recordVideoButton)
                }
                .padding()
                .frame(width: 260)
                .background(
                    VisualEffectView(material: .hudWindow, blendingMode: .withinWindow)
                        .cornerRadius(16)
                )
                .shadow(radius: 10)
                .offset(panelOffset)
                .padding()
            }
        }
        .alert(isPresented: $showUploadError) {
            if let error = uploadError {
                return Alert(title: Text(error.title),
                             message: Text(error.message),
                             dismissButton: .default(Text("OK")))
            }
            return Alert(title: Text("Error"), message: Text("Unknown error"))
        }
        .task {
            if selectedPreset == .none && referencePhotoStore.activePreset != .none {
                selectedPreset = referencePhotoStore.activePreset
            } else if selectedPreset != .none {
                referencePhotoStore.applyPreset(selectedPreset)
            }
            await updateBlend()
        }
        .onChange(of: selectedFilter) {
            Task { await updateBlend() }
        }
        .onChange(of: selectedPreset) {
            referencePhotoStore.applyPreset(selectedPreset)
            Task { await updateBlend() }
        }
        .onChange(of: landmarkDetector.landmarkPoints) {
            // High-frequency (per-camera-frame) trigger: throttle to ~20fps.
            let now = CACurrentMediaTime()
            if now - lastWarpTime >= warpInterval {
                lastWarpTime = now
                Task { await updateBlend() }
            }
        }
        .onChange(of: referencePhotoStore.image) {
            Task { await updateBlend() }
        }
        .onChange(of: settings.mode) {
            Task { await updateBlend() }
        }
        .onChange(of: settings.strength) {
            Task { await updateBlend() }
        }
        .onChange(of: settings.edgeFeather) {
            Task { await updateBlend() }
        }
        .onChange(of: settings.brightness) {
            Task { await updateBlend() }
        }
        .onChange(of: settings.contrast) {
            Task { await updateBlend() }
        }
        .onChange(of: settings.temperature) {
            Task { await updateBlend() }
        }
    }

    private func openURL(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func updateBlend() async {
        if isProcessing {
            pendingUpdate = true
            return
        }
        isProcessing = true
        repeat {
            pendingUpdate = false
            let (image, telemetry) = await FaceWarpCompositor.composeBlendedFrame(
                referencePhotoStore: referencePhotoStore,
                landmarkDetector: landmarkDetector,
                settings: settings,
                filter: selectedFilter,
                preset: selectedPreset
            )
            self.blendedImage = image
            self.currentTelemetry = telemetry
            if let image = image {
                await processNewFrame(image)
            }
        } while pendingUpdate
        isProcessing = false
    }

    private func processNewFrame(_ image: NSImage) async {
        // Only append when THIS screen owns the recording; the main screen's
        // camera path appends its own frames when it started the recording.
        if landmarkDetector.isRecordingVideo && landmarkDetector.recordingSource == .warp {
            await landmarkDetector.recordFrame(image)
        }
    }

    private func captureStill() {
        guard let blendedImage = blendedImage else { return }

        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png, .jpeg]
        savePanel.nameFieldStringValue = "FaceWarp_\(Int(Date().timeIntervalSince1970)).png"

        savePanel.begin { response in
            if response == .OK, let url = savePanel.url {
                guard let tiffData = blendedImage.tiffRepresentation,
                      let bitmapRep = NSBitmapImageRep(data: tiffData) else {
                    uploadError = (title: "Save Failed",
                                   message: "Could not encode the current image for saving.")
                    showUploadError = true
                    return
                }
                // Honor the format the user picked in the panel: write JPEG
                // when the chosen name/type is .jpg/.jpeg, PNG otherwise.
                let ext = url.pathExtension.lowercased()
                let isJPEG = ext == "jpg" || ext == "jpeg"
                let fileType: NSBitmapImageRep.FileType = isJPEG ? .jpeg : .png
                let props: [NSBitmapImageRep.PropertyKey: Any] = isJPEG ? [.compressionFactor: 0.92] : [:]
                guard let data = bitmapRep.representation(using: fileType, properties: props) else {
                    uploadError = (title: "Save Failed",
                                   message: "Could not encode the image as \(isJPEG ? "JPEG" : "PNG").")
                    showUploadError = true
                    return
                }
                do {
                    try data.write(to: url)
                } catch {
                    uploadError = (title: "Save Failed",
                                   message: "Could not write the image to \(url.path): \(error.localizedDescription)")
                    showUploadError = true
                }
            }
        }
    }

    private func chooseReferencePhoto() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.image, .rawImage]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.begin { response in
            if response == .OK, let url = openPanel.url {
                self.processReferencePhoto(at: url)
            }
        }
    }

    private func processReferencePhoto(at url: URL) {
        let loadedImage: NSImage? = if RAW9Processor.isRAWFile(url) {
            RAW9Processor.processedImage(for: url) ?? NSImage(contentsOf: url)
        } else {
            NSImage(contentsOf: url)
        }
        guard let nsImage = loadedImage,
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            uploadError = (title: "Load Error",
                           message: "Could not load that image file. Use a standard PNG, JPEG, or RAW photo.")
            showUploadError = true
            return
        }

        Task.detached(priority: .userInitiated) {
            let request = VNDetectFaceLandmarksRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                await MainActor.run {
                    self.uploadError = (title: "Detection Error",
                                        message: "Face detection failed for this image: \(error.localizedDescription).")
                    self.showUploadError = true
                }
                return
            }

            guard let observation = request.results?.first else {
                await MainActor.run {
                    self.uploadError = (title: "No Face Found",
                                        message: "No face was detected in that image, so it was not added as a reference. Use a clear, well-lit, frontal photo with no obstructions (sunglasses, masks, heavy profile angles).")
                    self.showUploadError = true
                }
                return
            }

            let sendableObservation = SendableFaceObservation(observation: observation)
            await MainActor.run {
                self.referencePhotoStore.update(from: cgImage, observation: sendableObservation.observation)
            }
        }
    }
}
