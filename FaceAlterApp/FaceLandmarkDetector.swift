import AVFoundation
import CoreImage
import Vision

@MainActor
final class FaceLandmarkDetector: ObservableObject {
    @Published var landmarkPoints: [CGPoint]?
    @Published var currentObservation: VNFaceObservation?
    @Published var lastSampleBuffer: CMSampleBuffer?
    @Published var currentYaw: Float = 0.0

    weak var cameraModel: CameraModel?
    weak var referencePhotoStore: ReferencePhotoStore?

    init(referencePhotoStore: ReferencePhotoStore? = nil) {
        self.referencePhotoStore = referencePhotoStore
    }

    private let ciContext = CIContext()
    private let visionQueue = DispatchQueue(label: "FaceAlterApp.vision.queue")

    nonisolated func detect(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])

        visionQueue.sync {
            try? handler.perform([request])
        }

        guard let observation = (request.results as? [VNFaceObservation])?.first else {
            Task { @MainActor in
                self.landmarkPoints = nil
                self.currentObservation = nil
                self.currentYaw = 0.0
            }
            return
        }

        var points: [CGPoint] = []
        if let allPoints = observation.landmarks?.allPoints {
            points = allPoints.normalizedPoints
        }

        let yaw = ReferencePhotoStore.calculateYaw(observation: observation)
        Task { @MainActor in
            self.currentObservation = observation
            self.landmarkPoints = points
            self.lastSampleBuffer = sampleBuffer
            self.currentYaw = yaw
        }
    }

    func takeReferencePhoto() {
        guard let observation = currentObservation, let sampleBuffer = lastSampleBuffer else { return }
        referencePhotoStore?.update(from: sampleBuffer, observation: observation)
    }
}
