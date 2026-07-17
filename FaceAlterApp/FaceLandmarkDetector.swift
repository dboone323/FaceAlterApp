import AVFoundation
import CoreImage
import Vision

struct SendableSampleBuffer: @unchecked Sendable {
    let buffer: CMSampleBuffer
}

struct SendableFaceObservation: @unchecked Sendable {
    let observation: VNFaceObservation
}

@MainActor
final class FaceLandmarkDetector: ObservableObject {
    @Published var landmarkPoints: [CGPoint]?
    @Published var currentObservation: VNFaceObservation?
    @Published var lastSampleBuffer: CMSampleBuffer?

    weak var cameraModel: CameraModel?
    weak var referencePhotoStore: ReferencePhotoStore?

    init(referencePhotoStore: ReferencePhotoStore? = nil) {
        self.referencePhotoStore = referencePhotoStore
    }

    private let ciContext = CIContext()
    private let visionQueue = DispatchQueue(label: "FaceAlterApp.vision.queue")

    nonisolated func detect(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let sendableBuffer = SendableSampleBuffer(buffer: sampleBuffer)

        let request = VNDetectFaceLandmarksRequest { [weak self] request, _ in
            guard let self else { return }
            guard let observation = (request.results as? [VNFaceObservation])?.first else {
                Task { @MainActor in
                    self.landmarkPoints = nil
                    self.currentObservation = nil
                }
                return
            }

            var points: [CGPoint] = []
            if let allPoints = observation.landmarks?.allPoints {
                points = allPoints.normalizedPoints
            }

            let sendableObservation = SendableFaceObservation(observation: observation)
            Task { @MainActor in
                self.currentObservation = sendableObservation.observation
                self.landmarkPoints = points
                self.lastSampleBuffer = sendableBuffer.buffer
            }
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])

        visionQueue.async {
            try? handler.perform([request])
        }
    }

    func takeReferencePhoto() {
        guard let observation = currentObservation, let sampleBuffer = lastSampleBuffer else { return }
        referencePhotoStore?.update(from: sampleBuffer, observation: observation)
    }
}
