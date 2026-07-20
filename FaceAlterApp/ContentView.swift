import SwiftUI
import UniformTypeIdentifiers
import Vision
import os.log
import CoreMedia
import AVFoundation

struct ContentView: View {
    @StateObject private var cameraModel = CameraModel()
    @StateObject private var referencePhotoStore = ReferencePhotoStore()
    @StateObject private var landmarkDetector = FaceLandmarkDetector()
    @State private var showWarpScreen = false
    @State private var selectedStyle: FilterType = .none
    @State private var errorAlert: (title: String, message: String)? = nil
    @State private var showErrorAlert = false

    var body: some View {
        ZStack {
            CameraView(session: cameraModel.session)
                .edgesIgnoringSafeArea(.all)

            if let points = landmarkDetector.landmarkPoints {
                LandmarkOverlay(points: points)
                    .edgesIgnoringSafeArea(.all)
                    .allowsHitTesting(false)
            }

            if showWarpScreen {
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
                        .frame(height: 90)
                        .padding(.bottom, 8)
                    }

                    VStack(spacing: 12) {
                        Picker("Style", selection: $selectedStyle) {
                            ForEach(FilterType.allCases) { filter in
                                Text(filter.displayName).tag(filter)
                            }
                        }
                        .pickerStyle(.segmented)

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

                            Button {
                                choosePhoto()
                            } label: {
                                Label("Choose Photo...", systemImage: "photo.on.rectangle")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Choose Photo")
                            .accessibilityHint("Select a photo from disk to process for face warping")

                            Button {
                                showWarpScreen = true
                            } label: {
                                Label("Warp", systemImage: "wand.and.stars")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(referencePhotoStore.references.isEmpty)
                            .accessibilityLabel("Start Warp")
                            .accessibilityHint("Apply face warping transformation to the camera feed")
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

                        Button {
                            applyCurrentStyle()
                        } label: {
                            Label("Apply Style", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedStyle == .none)
                        .accessibilityLabel("Apply Style Filter")
                        .accessibilityHint("Applies the currently selected filter style to the camera preview")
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
            cameraModel.start()
            landmarkDetector.cameraModel = cameraModel
            landmarkDetector.referencePhotoStore = referencePhotoStore
            if let testPath = UserDefaults.standard.string(forKey: "testPhoto") {
                let fileURL = URL(fileURLWithPath: testPath)
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    processSelectedPhoto(at: fileURL)
                    if UserDefaults.standard.bool(forKey: "autoWarp") {
                        showWarpScreen = true
                    }
                }
            }
        }
    }

    private func choosePhoto() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.image]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.begin { response in
            if response == .OK, let url = openPanel.url {
                processSelectedPhoto(at: url)
            }
        }
    }

    private func processSelectedPhoto(at url: URL) {
        guard let nsImage = NSImage(contentsOf: url) else {
            AppLogger.logError(AppLogger.photoProcessing, category: "loadImage", message: "Failed to load image from \(url.path)")
            errorAlert = (title: "Load Error", message: "Could not load image from file")
            showErrorAlert = true
            return
        }
        
        guard let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            AppLogger.logError(AppLogger.photoProcessing, category: "convertImage", message: "Failed to convert NSImage to CGImage from \(url.path)")
            errorAlert = (title: "Format Error", message: "Could not convert image format")
            showErrorAlert = true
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
        self.errorAlert = (title: title, message: message)
        self.showErrorAlert = true
    }

    private func toggleVideoRecording() {
        if landmarkDetector.isRecordingVideo {
            Task {
                await landmarkDetector.stopVideoRecording()
                if let url = landmarkDetector.savedVideoURL {
                    await MainActor.run {
                        saveRecordedVideoPrompt(from: url)
                    }
                }
            }
        } else {
            landmarkDetector.startVideoRecording()
        }
    }

    private func saveRecordedVideoPrompt(from tempURL: URL) {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.mpeg4Movie]
        savePanel.nameFieldStringValue = "FaceWarp_\(Int(Date().timeIntervalSince1970)).mp4"
        
        savePanel.begin { response in
            if response == .OK, let destinationURL = savePanel.url {
                try? FileManager.default.moveItem(at: tempURL, to: destinationURL)
            } else {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
    }

    private func applyCurrentStyle() {
        guard selectedStyle != .none else { return }
        landmarkDetector.desiredStyle = selectedStyle
    }
}
