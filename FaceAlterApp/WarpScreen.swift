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

/// Pure math and state model for the Blend Settings panel dragging, clamping, and collapse toggle.
/// Decoupled from UI views for full testability with real functional tests.
public struct BlendPanelDragState: Equatable, Sendable {
    public static let panelWidth: CGFloat = 260
    public static let headerHeight: CGFloat = 44
    public static let defaultExpandedHeight: CGFloat = 480
    public static let defaultCollapsedHeight: CGFloat = 50
    public static let defaultMargin: CGFloat = 12

    /// Persisted offset committed after drag gestures complete.
    public var committedOffset: CGSize

    /// Whether the panel is collapsed to only its header bar.
    public var isCollapsed: Bool

    public init(committedOffset: CGSize = .zero, isCollapsed: Bool = false) {
        self.committedOffset = committedOffset
        self.isCollapsed = isCollapsed
    }

    /// Combines committed offset with active gesture translation.
    public static func combinedOffset(committed: CGSize, translation: CGSize) -> CGSize {
        CGSize(
            width: committed.width + translation.width,
            height: committed.height + translation.height
        )
    }

    /// Height of the panel given its collapsed or expanded state.
    public static func panelHeight(isCollapsed: Bool) -> CGFloat {
        isCollapsed ? defaultCollapsedHeight : defaultExpandedHeight
    }

    /// Computes the valid clamped offset such that the panel header always
    /// remains reachable within the container bounds (never dragged off-screen).
    public static func clampedOffset(
        committed: CGSize,
        translation: CGSize,
        containerSize: CGSize,
        panelWidth: CGFloat = panelWidth,
        panelHeight: CGFloat = defaultExpandedHeight,
        headerHeight: CGFloat = headerHeight,
        margin: CGFloat = defaultMargin
    ) -> CGSize {
        let raw = combinedOffset(committed: committed, translation: translation)
        if raw == .zero {
            return .zero
        }

        guard containerSize.width > 0, containerSize.height > 0 else {
            return raw
        }

        // Horizontal clamping: keep the panel (and header) within [margin, containerWidth - margin]
        let unoffsetMinX = (containerSize.width - panelWidth) / 2.0
        let unoffsetMaxX = unoffsetMinX + panelWidth

        let minDx = margin - unoffsetMinX
        let maxDx = containerSize.width - margin - unoffsetMaxX

        let clampedX: CGFloat
        if minDx <= maxDx {
            clampedX = min(max(raw.width, minDx), maxDx)
        } else {
            clampedX = (minDx + maxDx) / 2.0
        }

        // Vertical clamping:
        // Un-offset, the panel is placed at the bottom with outer padding (~16pt).
        let unoffsetBottom = max(0, containerSize.height - 16.0)
        let unoffsetHeaderTop = max(0, unoffsetBottom - panelHeight)

        // Upward drag limit: header top must not go above margin
        let minDy = margin - unoffsetHeaderTop

        // Downward drag limit: header must not go below containerHeight - margin
        // (header top + headerHeight <= containerHeight - margin)
        let maxDy = containerSize.height - margin - headerHeight - unoffsetHeaderTop

        let clampedY: CGFloat
        if minDy <= maxDy {
            clampedY = min(max(raw.height, minDy), maxDy)
        } else {
            clampedY = (minDy + maxDy) / 2.0
        }

        return CGSize(width: clampedX, height: clampedY)
    }

    /// Mutates committed offset by applying and clamping the finished gesture translation.
    public mutating func commitGesture(
        translation: CGSize,
        containerSize: CGSize,
        panelHeight: CGFloat = defaultExpandedHeight,
        margin: CGFloat = defaultMargin
    ) {
        committedOffset = Self.clampedOffset(
            committed: committedOffset,
            translation: translation,
            containerSize: containerSize,
            panelWidth: Self.panelWidth,
            panelHeight: panelHeight,
            headerHeight: Self.headerHeight,
            margin: margin
        )
    }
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
    /// Committed panel offset persisted after drag gestures end.
    @State private var committedOffset = CGSize.zero
    /// Transient drag gesture translation, reset automatically on gesture completion.
    @GestureState private var dragTranslation = CGSize.zero
    /// Collapse state: shrinks the panel to just its reachable header bar.
    @State private var isPanelCollapsed = false
    /// Dynamically measured container size used for drag clamping.
    @State private var containerSize = CGSize(width: 800, height: 600)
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

                let panelHeight = BlendPanelDragState.panelHeight(isCollapsed: isPanelCollapsed)
                let effectiveOffset = BlendPanelDragState.clampedOffset(
                    committed: committedOffset,
                    translation: dragTranslation,
                    containerSize: containerSize,
                    panelHeight: panelHeight
                )

                VStack(spacing: 12) {
                    // Header bar: drag handle, title, and collapse toggle
                    HStack {
                        Image(systemName: "line.horizontal.3")
                            .foregroundColor(.secondary)
                        Text("Blend Settings")
                            .font(.headline)
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isPanelCollapsed.toggle()
                            }
                        } label: {
                            Image(systemName: isPanelCollapsed ? "chevron.down" : "chevron.up")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isPanelCollapsed ? "Expand Blend Settings" : "Collapse Blend Settings")
                        .accessibilityHint("Toggle Blend Settings panel between collapsed header and full controls")
                        .accessibilityIdentifier(UIElementID.Warp.collapseButton)
                    }
                    .padding(.top, 4)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Blend Settings Panel")
                    .accessibilityHint("Drag to move this panel out of the way")
                    .accessibilityIdentifier(UIElementID.Warp.blendSettingsPanel)
                    .gesture(
                        DragGesture()
                            .updating($dragTranslation) { value, state, _ in
                                state = value.translation
                            }
                            .onEnded { value in
                                committedOffset = BlendPanelDragState.clampedOffset(
                                    committed: committedOffset,
                                    translation: value.translation,
                                    containerSize: containerSize,
                                    panelHeight: panelHeight
                                )
                            }
                    )

                    if !isPanelCollapsed {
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
                }
                .padding()
                .frame(width: BlendPanelDragState.panelWidth)
                .background(
                    VisualEffectView(material: .hudWindow, blendingMode: .withinWindow)
                        .cornerRadius(16)
                )
                .shadow(radius: 10)
                .offset(effectiveOffset)
                .padding()
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        if proxy.size.width > 0 && proxy.size.height > 0 {
                            containerSize = proxy.size
                        }
                    }
                    .onChange(of: proxy.size) { _, newSize in
                        if newSize.width > 0 && newSize.height > 0 {
                            containerSize = newSize
                        }
                    }
            }
        )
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
