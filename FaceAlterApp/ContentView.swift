import SwiftUI
import UniformTypeIdentifiers
import Vision

struct ContentView: View {
    @StateObject private var cameraModel = CameraModel()
    @StateObject private var referencePhotoStore = ReferencePhotoStore()
    @StateObject private var landmarkDetector = FaceLandmarkDetector()
    @State private var showWarpScreen = false

    var body: some View {
        ZStack {
            CameraView(session: cameraModel.session)
                .edgesIgnoringSafeArea(.all)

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

                    HStack {
                        Button {
                            landmarkDetector.takeReferencePhoto()
                        } label: {
                            Label("Take Reference", systemImage: "person.crop.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(landmarkDetector.currentObservation == nil)

                        Button {
                            choosePhoto()
                        } label: {
                            Label("Choose Photo...", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            showWarpScreen = true
                        } label: {
                            Label("Warp", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(referencePhotoStore.references.isEmpty)
                    }
                    .padding()
                }
            }

            if let points = landmarkDetector.landmarkPoints {
                LandmarkOverlay(points: points)
                    .edgesIgnoringSafeArea(.all)
                    .allowsHitTesting(false)
            }
        }
        .task {
            cameraModel.setLandmarkDetector(landmarkDetector)
            cameraModel.start()
            landmarkDetector.cameraModel = cameraModel
            landmarkDetector.referencePhotoStore = referencePhotoStore
            if let testPath = UserDefaults.standard.string(forKey: "testPhoto") {
                processSelectedPhoto(at: URL(fileURLWithPath: testPath))
                if UserDefaults.standard.bool(forKey: "autoWarp") {
                    showWarpScreen = true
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
        guard let nsImage = NSImage(contentsOf: url),
              let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }

        let store = self.referencePhotoStore
        DispatchQueue.global(qos: .userInitiated).async {
            self.detectLandmarks(in: cgImage, referencePhotoStore: store)
        }
    }

    nonisolated private func detectLandmarks(in cgImage: CGImage, referencePhotoStore: ReferencePhotoStore) {
        let request = VNDetectFaceLandmarksRequest { request, error in
            guard let observation = (request.results as? [VNFaceObservation])?.first else {
                Task { @MainActor in
                    referencePhotoStore.updateFallback(from: cgImage)
                }
                return
            }
            let sendableObservation = SendableFaceObservation(observation: observation)
            Task { @MainActor in
                referencePhotoStore.update(from: cgImage, observation: sendableObservation.observation)
            }
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
    }
}
