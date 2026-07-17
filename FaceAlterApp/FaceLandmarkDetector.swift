import AVFoundation
import CoreImage
import Vision

@MainActor
final class FaceLandmarkDetector: ObservableObject {
    @Published var landmarkPoints: [CGPoint]?
    @Published var currentObservation: VNFaceObservation?
    @Published var lastSampleBuffer: CMSampleBuffer?

    weak var cameraModel: CameraModel?
    weak var referencePhotoStore: ReferencePhotoStore?

    private let ciContext = CIContext()
    private let visionQueue = DispatchQueue(label: "FaceAlterApp.vision.queue")

    func detect(sampleBuffer: CMSampleBuffer) async {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectFaceLandmarksRequest { [weak self] request, _ in
            guard let self,
                  let observation = (request.results as? [VNFaceObservation])?.first else {
                Task { @MainActor in
                    self?.landmarkPoints = nil
                    self?.currentObservation = nil
                }
                return
            }

            var points: [CGPoint] = []
            if let allPoints = observation.landmarks?.allPoints {
                for i in 0..<allPoints.pointCount {
                    points.append(allPoints.point(at: i))
                }
            }

            Task { @MainActor in
                self.currentObservation = observation
                self.landmarkPoints = points
                self.lastSampleBuffer = sampleBuffer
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
