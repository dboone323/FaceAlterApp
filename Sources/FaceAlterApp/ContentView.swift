import SwiftUI

struct ContentView: View {
    @State private var cameraModel = CameraModel()
    @StateObject private var landmarkDetector = FaceLandmarkDetector()

    var body: some View {
        ZStack {
            CameraView(session: cameraModel.session)
                .edgesIgnoringSafeArea(.all)

            if let points = landmarkDetector.landmarkPoints {
                LandmarkOverlay(points: points)
                    .edgesIgnoringSafeArea(.all)
            }
        }
        .onAppear {
            cameraModel = CameraModel(sampleHandler: landmarkDetector)
            cameraModel.start()
        }
    }
}
