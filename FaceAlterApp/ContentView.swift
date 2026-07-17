import SwiftUI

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
                    HStack {
                        Button {
                            landmarkDetector.takeReferencePhoto()
                        } label: {
                            Label("Take Reference", systemImage: "person.crop.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(landmarkDetector.currentObservation == nil)

                        Button {
                            showWarpScreen = true
                        } label: {
                            Label("Warp", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(referencePhotoStore.image == nil)
                    }
                    .padding()
                }
            }

            if let points = landmarkDetector.landmarkPoints {
                LandmarkOverlay(points: points)
                    .edgesIgnoringSafeArea(.all)
            }
        }
        .task {
            cameraModel.start()
            landmarkDetector.cameraModel = cameraModel
            landmarkDetector.referencePhotoStore = referencePhotoStore
        }
    }
}
