import SwiftUI
import AVFoundation
import CoreImage
import CoreGraphics

struct WarpScreen: View {
    @ObservedObject var referencePhotoStore: ReferencePhotoStore
    @ObservedObject var landmarkDetector: FaceLandmarkDetector
    @ObservedObject var cameraModel: CameraModel
    @Binding var isPresented: Bool

    @State private var selectedFilter: FilterType = .none
    @State private var blendedImage: NSImage?
    @State private var isProcessing = false

    var body: some View {
        ZStack {
            CameraView(session: cameraModel.session)
                .edgesIgnoringSafeArea(.all)

            if let points = landmarkDetector.landmarkPoints {
                LandmarkOverlay(points: points)
                    .edgesIgnoringSafeArea(.all)
            }

            VStack {
                HStack {
                    Picker("Filter", selection: $selectedFilter) {
                        ForEach(FilterType.allCases) { filter in
                            Text(filter.displayName).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)

                    Spacer()
                }

                Spacer()

                if let image = blendedImage {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 200)
                        .cornerRadius(12)
                        .shadow(radius: 8)
                }

                HStack {
                    Button {
                        isPresented = false
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .buttonStyle(.bordered)

                    Spacer()
                }
                .padding()
            }
        }
        .task {
            guard !isProcessing else { return }
            isProcessing = true
            blendedImage = await FaceWarpCompositor.composeBlendedImage(
                referencePhotoStore: referencePhotoStore,
                landmarkDetector: landmarkDetector,
                filter: selectedFilter
            )
            isProcessing = false
        }
        .onChange(of: selectedFilter) { _ in
            Task { await updateBlend() }
        }
    }

    private func updateBlend() async {
        guard !isProcessing else { return }
        isProcessing = true
        blendedImage = await FaceWarpCompositor.composeBlendedImage(
            referencePhotoStore: referencePhotoStore,
            landmarkDetector: landmarkDetector,
            filter: selectedFilter
        )
        isProcessing = false
    }
}
