import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics
import AppKit
import UniformTypeIdentifiers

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
    @State private var settings = FaceBlendSettings()
    @State private var blendedImage: NSImage?
    @State private var isProcessing = false
    @State private var pendingUpdate = false

    @State private var isRecordingVideo = false
    @State private var tempVideoURL: URL?
    private let videoRecorder = VideoRecorder()

    var body: some View {
        ZStack {
            if let image = blendedImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .edgesIgnoringSafeArea(.all)
            } else {
                CameraView(session: cameraModel.session)
                    .edgesIgnoringSafeArea(.all)
            }

            if let points = landmarkDetector.landmarkPoints {
                LandmarkOverlay(points: points)
                    .edgesIgnoringSafeArea(.all)
                    .allowsHitTesting(false)
            }

            // Floating Controls Panel (Glassmorphism)
            HStack {
                VStack {
                    HStack {
                        Button {
                            if isRecordingVideo {
                                toggleVideoRecording()
                            }
                            isPresented = false
                        } label: {
                            Label("Back", systemImage: "chevron.left")
                        }
                        .buttonStyle(.bordered)
                        .padding()
                        .accessibilityLabel("Back")
                        .accessibilityHint("Close the warp screen and return to the camera view")
                        Spacer()
                    }
                    Spacer()
                }

                Spacer()

                VStack(spacing: 12) {
                    Text("Blend Settings")
                        .font(.headline)
                        .padding(.top, 4)
                        .accessibilityLabel("Blend Settings Panel")

                    Picker("Filter", selection: $selectedFilter) {
                        ForEach(FilterType.allCases) { filter in
                            Text(filter.displayName).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Filter Selection")
                    .accessibilityHint("Choose the image filter to apply")

                    Picker("Blend Mode", selection: $settings.mode) {
                        ForEach(FaceBlendMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .accessibilityLabel("Blend Mode Selection")
                    .accessibilityHint("Choose how to blend the warped face with the background")

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Strength")
                            Spacer()
                            Text(String(format: "%.2f", settings.strength))
                        }
                        Slider(value: $settings.strength, in: 0...1)
                            .accessibilityLabel("Blend Strength")
                            .accessibilityValue(String(format: "%.2f", settings.strength))
                            .accessibilityHint("Adjust the blend strength from 0 to 1")
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Feather")
                            Spacer()
                            Text(String(format: "%.0f px", settings.edgeFeather))
                        }
                        Slider(value: $settings.edgeFeather, in: 0...50)
                            .accessibilityLabel("Edge Feather")
                            .accessibilityValue(String(format: "%.0f pixels", settings.edgeFeather))
                            .accessibilityHint("Adjust edge feathering from 0 to 50 pixels")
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
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Temperature")
                            Spacer()
                            Text(String(format: "%+.2f", settings.temperature))
                        }
                        Slider(value: $settings.temperature, in: -1...1)
                            .accessibilityLabel("Color Temperature")
                            .accessibilityValue(String(format: "%+.2f", settings.temperature))
                            .accessibilityHint("Adjust color temperature from -1 (cool) to 1 (warm)")
                    }

                    Divider()

                    Button {
                        captureStill()
                    } label: {
                        Label("Capture Still", systemImage: "camera")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(blendedImage == nil)
                    .accessibilityLabel("Capture Still Photo")
                    .accessibilityHint("Save the current blended face image as a photo")

                    Button {
                        toggleVideoRecording()
                    } label: {
                        if isRecordingVideo {
                            Label("Stop Recording", systemImage: "stop.circle.fill")
                                .foregroundColor(.red)
                                .frame(maxWidth: .infinity)
                        } else {
                            Label("Record Video", systemImage: "video.badge.plus")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityLabel(isRecordingVideo ? "Stop Video Recording" : "Start Video Recording")
                    .accessibilityHint(isRecordingVideo ? "Stop recording video of the warped face" : "Start recording video of the warped face")
                }
                .padding()
                .frame(width: 260)
                .background(
                    VisualEffectView(material: .hudWindow, blendingMode: .withinWindow)
                        .cornerRadius(16)
                )
                .shadow(radius: 10)
                .padding()
            }
        }
        .task {
            await updateBlend()
        }
        .onChange(of: selectedFilter) {
            Task { await updateBlend() }
        }
        .onChange(of: landmarkDetector.lastSampleBuffer) {
            Task { await updateBlend() }
        }
        .onChange(of: landmarkDetector.landmarkPoints) {
            Task { await updateBlend() }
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

    private func updateBlend() async {
        if isProcessing {
            pendingUpdate = true
            return
        }
        isProcessing = true
        repeat {
            pendingUpdate = false
            let image = await FaceWarpCompositor.composeBlendedImage(
                referencePhotoStore: referencePhotoStore,
                landmarkDetector: landmarkDetector,
                settings: settings,
                filter: selectedFilter
            )
            self.blendedImage = image
            if let image = image {
                await processNewFrame(image)
            }
        } while pendingUpdate
        isProcessing = false
    }

    private func processNewFrame(_ image: NSImage) async {
        guard isRecordingVideo,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let now = CMTime(value: Int64(Date().timeIntervalSince1970 * 1000), timescale: 1000)
        await videoRecorder.append(image: cgImage, at: now)
    }

    private func captureStill() {
        guard let blendedImage = blendedImage else { return }
        
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png, .jpeg]
        savePanel.nameFieldStringValue = "FaceWarp_\(Int(Date().timeIntervalSince1970)).png"
        
        savePanel.begin { response in
            if response == .OK, let url = savePanel.url {
                guard let tiffData = blendedImage.tiffRepresentation,
                      let bitmapRep = NSBitmapImageRep(data: tiffData),
                      let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
                    return
                }
                try? pngData.write(to: url)
            }
        }
    }

    private func toggleVideoRecording() {
        if isRecordingVideo {
            isRecordingVideo = false
            Task {
                await videoRecorder.stop()
                if let tempURL = tempVideoURL {
                    saveRecordedVideo(from: tempURL)
                }
            }
        } else {
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("temp_video_\(UUID().uuidString).mp4")
            self.tempVideoURL = tempURL
            
            let size = blendedImage?.size ?? CGSize(width: 640, height: 480)
            
            Task {
                await videoRecorder.start(outputURL: tempURL, size: size)
                isRecordingVideo = true
            }
        }
    }

    private func saveRecordedVideo(from tempURL: URL) {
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
}
