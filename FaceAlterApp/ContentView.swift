import SwiftUI

struct ContentView: View {
    @StateObject private var cameraModel = CameraModel()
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
        .task {
            cameraModel.start()
            landmarkDetector.cameraModel = cameraModel
        }
    }
}
