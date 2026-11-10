import SwiftUI
import UniformTypeIdentifiers
import Vision
import os.log
import CoreMedia
import AVFoundation
import AppKit

struct ContentView: View {
    @StateObject private var cameraModel = CameraModel()
    @StateObject private var referencePhotoStore = ReferencePhotoStore()
    @StateObject private var landmarkDetector = FaceLandmarkDetector()
    @State private var showWarpScreen = false
    @State private var show3DViewer = false
    @State private var selectedStyle: FilterType = .none
    @State private var selectedPreset: FacePresetType = .none
    @State private var errorAlert: (title: String, message: String)? = nil
    @State private var showErrorAlert = false

    /// True when the app is running under a test harness: the unit/UI test
    /// plans set the env flags, and UI tests may instead seed the
    /// `testPhoto` default. In test mode the camera stays off (see `.task`)
    /// and errors are recorded but never presented as modal alerts, so a
    /// suite run cannot pop production UI (issue #14).
    private var isTestEnvironment: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["FACEALTER_TEST_MODE"] == "1"
            || env["FACEALTER_UI_TEST"] == "1"
            || UserDefaults.standard.string(forKey: "testPhoto") != nil
    }

    /// Records an error for the alert, presenting the modal only outside
    /// test mode. Tests exercise the error paths for coverage and observe
    /// the recorded state; a modal sheet in the test host window helps no
    /// one and can stall a UI test (issue #14).
    private func presentError(title: String, message: String) {
        errorAlert = (title: title, message: message)
        showErrorAlert = !isTestEnvironment
    }

    /// Opens System Settings to the Privacy & Security > Camera pane, used
    /// when camera authorization is denied or restricted.
    private func openCameraSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") else { return }
        NSWorkspace.shared.open(url)
    }

    var body: some View {
        ZStack {
            if cameraModel.authorizationState == .authorized {
                CameraView(session: cameraModel.session)
                    .edgesIgnoringSafeArea(.all)
                    .accessibilityIdentifier(UIElementID.Main.cameraView)
            } else {
                VStack(spacing: 12) {
                    Text("Camera access is off.")
                        .font(.headline)
                        .foregroundColor(.white)
                    Text("FaceAlterApp needs the camera for live face tracking.")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.85))
                    Button {
                        openCameraSettings()
                    } label: {
                        Text("Open System Settings")
                            .font(.subheadline)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.2))
                            .foregroundColor(.white)
                            .cornerRadius(8)
                    }
                    .padding()
                }
                .edgesIgnoringSafeArea(.all)
            }


            if let styled = landmarkDetector.styledPreviewImage {
                Image(nsImage: styled)
                    .resizable()
                    .scaledToFill()
                    .edgesIgnoringSafeArea(.all)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier(UIElementID.Main.styledPreviewImage)
            }

            if let points = landmarkDetector.landmarkPoints {
                LandmarkOverlay(points: points,
                                observation: landmarkDetector.currentObservation)
                    .edgesIgnoringSafeArea(.all)
                    .allowsHitTesting(false)
            }

            if show3DViewer {
                Face3DViewerScreen(referencePhotoStore: referencePhotoStore,
                                   isPresented: $show3DViewer)
                    .background(Color(NSColor.windowBackgroundColor))
                    .transition(.opacity)
            } else if showWarpScreen {
                WarpScreen(
                    referencePhotoStore: referencePhotoStore,
                    landmarkDetector: landmarkDetector,
                    cameraModel: cameraModel,
                    isPresented: $showWarpScreen
                )
                .transition(.opacity)
            } else {
                VStack {
                    Spacer()

                    if !referencePhotoStore.references.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(referencePhotoStore.references) { ref in
                                    VStack {
                                        Image(nsImage: ref.image)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 60, height: 60)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 8)
                                                    .stroke(ref.image == referencePhotoStore.image ? Color.blue : Color.white.opacity(0.3), lineWidth: 2)
                                            )

                                        Text(String(format: "Yaw: %.2f", ref.yaw))
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Color.black.opacity(0.6))
                                            .cornerRadius(4)
                                    }
                                }
                            }
                            .padding(.horizontal)
                        }
                        .accessibilityIdentifier(UIElementID.Main.referencePhotoScrollView)
                        .frame(height: 90)
                        .padding(.bottom, 8)
                    }

                    VStack(spacing: 12) {
                        // Presets Strip
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Face Presets")
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.85))
                                .padding(.horizontal, 4)

                            PresetCarouselView(selectedPreset: $selectedPreset) { preset in
                                referencePhotoStore.applyPreset(preset)
                            }
                            .accessibilityIdentifier(UIElementID.Main.presetStrip)
                        }

                        Picker("Style", selection: $selectedStyle) {
                            ForEach(FilterType.allCases) { filter in
                                Text(filter.displayName).tag(filter)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier(UIElementID.Main.stylePicker)

                        HStack {
                            Button {
                                Task { await landmarkDetector.takeReferencePhoto() }
                            } label: {
                                Label("Take Reference", systemImage: "person.crop.circle")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(landmarkDetector.currentObservation == nil)
                            .accessibilityLabel("Take Reference Photo")
                            .accessibilityHint("Captures a reference photo from the camera feed for facial landmark tracking")
                            .accessibilityIdentifier(UIElementID.Main.takeReferenceButton)

                            Button {
                                choosePhoto()
                            } label: {
                                Label("Choose Photo...", systemImage: "photo.on.rectangle")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Choose Photo")
                            .accessibilityHint("Select a photo from disk to process for face warping")
                            .accessibilityIdentifier(UIElementID.Main.choosePhotoButton)

                            Button {
                                showWarpScreen = true
                            } label: {
                                Label("Warp", systemImage: "wand.and.stars")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(referencePhotoStore.references.isEmpty)
                            .accessibilityLabel("Start Warp")
                            .accessibilityHint("Apply face warping transformation to the camera feed")
                            .accessibilityIdentifier(UIElementID.Main.warpButton)

                            Button {
                                show3DViewer = true
                            } label: {
                                Label("3D Model", systemImage: "cube.transparent")
                            }
                            .buttonStyle(.bordered)
                            .disabled(referencePhotoStore.references.isEmpty)
                            .accessibilityLabel("View 3D Face Model")
                            .accessibilityHint("Shows the fitted face mesh in a rotatable, zoomable 3D viewer with glTF export")
                            .accessibilityIdentifier(UIElementID.Main.model3DButton)
                        }

                        Button {
                            toggleVideoRecording()
                        } label: {
                            if landmarkDetector.isRecordingVideo {
                                Label("Stop Recording", systemImage: "stop.circle.fill")
                                    .foregroundColor(.red)
                            } else {
                                Label("Record Video", systemImage: "video.badge.plus")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel(landmarkDetector.isRecordingVideo ? "Stop Video Recording" : "Start Video Recording")
                        .accessibilityHint(landmarkDetector.isRecordingVideo ? "Stops recording the video and prompts to save it" : "Starts recording the face warp video")
                        .accessibilityIdentifier(UIElementID.Main.recordVideoButton)

                        Button {
                            applyCurrentStyle()
                        } label: {
                            Label("Apply Style", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedStyle == .none)
                        .accessibilityLabel("Apply Style Filter")
                        .accessibilityHint("Applies the currently selected filter style as a live effect over the camera preview")
                        .accessibilityIdentifier(UIElementID.Main.applyStyleButton)
                    }
                    .padding()
                }
            }
        }
        .alert(isPresented: $showErrorAlert) {
            if let error = errorAlert {
                return Alert(
                    title: Text(error.title),
                    message: Text(error.message),
                    dismissButton: .default(Text("OK"))
                )
            }
            return Alert(title: Text("Error"), message: Text("Unknown error"))
        }
        .task {
            cameraModel.setLandmarkDetector(landmarkDetector)
            if !isTestEnvironment {
                cameraModel.prepareAndStart()
            }
            landmarkDetector.cameraModel = cameraModel
            landmarkDetector.referencePhotoStore = referencePhotoStore
            #if DEBUG
            // Test-only scaffolding (DEBUG builds only, never shipped):
            // ScreenRenderTests seeds UserDefaults "testPhoto"/"autoWarp" to
            // drive the photo-processing and warp-screen branches without a
            // camera or human interaction.
            if let testPath = UserDefaults.standard.string(forKey: "testPhoto") {
                let fileURL = URL(fileURLWithPath: testPath)
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    processSelectedPhoto(at: fileURL)
                    if UserDefaults.standard.bool(forKey: "autoWarp") {
                        showWarpScreen = true
                    }
                }
            }
            #endif
        }
        .onDisappear {
            // The capture session was never stopped, so the camera stayed hot
            // for the app's whole lifetime. CameraModel exposes no stop()
            // method of its own, so the session is stopped directly here.
            cameraModel.session.stopRunning()
        }
    }

    private func choosePhoto() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.image, .rawImage]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.begin { response in
            if response == .OK, let url = openPanel.url {
                processSelectedPhoto(at: url)
            }
        }
    }

    private func processSelectedPhoto(at url: URL) {
        let loadedImage: NSImage? = if RAW9Processor.isRAWFile(url) {
            RAW9Processor.processedImage(for: url) ?? NSImage(contentsOf: url)
        } else {
            NSImage(contentsOf: url)
        }
        guard let nsImage = loadedImage else {
            AppLogger.logError(AppLogger.photoProcessing, category: "loadImage", message: "Failed to load image from \(url.path)")
            presentError(title: "Load Error", message: "Could not load image from file")
            return
        }

        guard let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            AppLogger.logError(AppLogger.photoProcessing, category: "convertImage", message: "Failed to convert NSImage to CGImage from \(url.path)")
            presentError(title: "Format Error", message: "Could not convert image format")
            return
        }

        let store = self.referencePhotoStore
        DispatchQueue.global(qos: .userInitiated).async { [weak store] in
            guard let store else { return }
            self.detectLandmarks(in: cgImage, referencePhotoStore: store)
        }
    }

    nonisolated private func detectLandmarks(in cgImage: CGImage, referencePhotoStore: ReferencePhotoStore) {
        let request = VNDetectFaceLandmarksRequest { [self] request, error in
            if let error = error {
                AppLogger.logError(AppLogger.photoProcessing, category: "landmarkDetection", message: "Face landmark detection failed", error: error)
                Task { @MainActor in
                    self.reportUploadFailure(title: "Detection Error",
                                              message: "Face detection failed for this image: \(error.localizedDescription). Pick a clear, frontal, unobstructed face photo.")
                }
                return
            }

            guard let observation = (request.results as? [VNFaceObservation])?.first else {
                AppLogger.logWarning(AppLogger.photoProcessing, message: "No face detected in image")
                Task { @MainActor in
                    self.reportUploadFailure(title: "No Face Found",
                                              message: "No face was detected in that image. The upload was not added as a reference. Use a clear, well-lit, frontal photo with no obstructions (sunglasses, masks, heavy profile angles).")
                }
                return
            }
            let sendableObservation = SendableFaceObservation(observation: observation)
            Task { @MainActor in
                referencePhotoStore.update(from: cgImage, observation: sendableObservation.observation)
            }
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            AppLogger.photoProcessing.debug("Landmark detection request performed")
        } catch {
            AppLogger.logError(AppLogger.photoProcessing, category: "requestExecution", message: "Failed to execute landmark detection request", error: error)
        }
    }

    /// Surfaces a clear error when an uploaded reference photo can't be used, so
    /// the user is told instead of silently getting a garbage warp. Does NOT add
    /// a fallback reference (unlike the live-camera path, where a missing
    /// detection is acceptable).
    @MainActor private func reportUploadFailure(title: String, message: String) {
        presentError(title: title, message: message)
    }

    private func toggleVideoRecording() {
        if landmarkDetector.isRecordingVideo {
            Task {
                await landmarkDetector.stopVideoRecording()
                #if DEBUG
                if UserDefaults.standard.string(forKey: "testPhoto") != nil {
                    // UI tests run headless without interactive file panels
                    return
                }
                #endif
                if let url = landmarkDetector.savedVideoURL {
                    await MainActor.run {
                        saveRecordedVideoPrompt(from: url)
                    }
                }
            }
        } else {
            // Main-screen recording: frames are appended from the live camera
            // path (FaceLandmarkDetector.processCameraFrame) so the movie
            // contains real (optionally styled) frames.
            landmarkDetector.startVideoRecording(source: .camera)
        }
    }

    private func saveRecordedVideoPrompt(from tempURL: URL) {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "testPhoto") != nil {
            // UI tests run headless without interactive file panels
            return
        }
        #endif
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.mpeg4Movie]
        savePanel.nameFieldStringValue = "FaceWarp_\(Int(Date().timeIntervalSince1970)).mp4"

        savePanel.begin { response in
            if response == .OK, let destinationURL = savePanel.url {
                do {
                    if FileManager.default.fileExists(atPath: destinationURL.path) {
                        try FileManager.default.removeItem(at: destinationURL)
                    }
                    try FileManager.default.moveItem(at: tempURL, to: destinationURL)
                    landmarkDetector.savedVideoURL = destinationURL
                } catch {
                    presentError(title: "Save Failed",
                                 message: "Could not save the recording to \(destinationURL.path): \(error.localizedDescription)")
                }
            } else {
                do {
                    try FileManager.default.removeItem(at: tempURL)
                    landmarkDetector.savedVideoURL = nil
                } catch {
                    // Deleting a temp file failing is non-fatal, but don't hide it.
                    presentError(title: "Cleanup Failed",
                                 message: "Could not remove the temporary recording at \(tempURL.path): \(error.localizedDescription)")
                }
            }
        }
    }

    private func applyCurrentStyle() {
        guard selectedStyle != .none else { return }
        // The detector consumes `desiredStyle` per camera frame: it CIFilters
        // the frame and publishes `styledPreviewImage`, drawn over the raw
        // preview layer (which cannot be filtered directly). See
        // FaceLandmarkDetector.processCameraFrame().
        landmarkDetector.desiredStyle = selectedStyle
    }
}
