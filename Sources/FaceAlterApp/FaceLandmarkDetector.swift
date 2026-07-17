import AVFoundation
import CoreImage
import Vision

@MainActor
final class FaceLandmarkDetector: ObservableObject, CameraSampleHandler {
    @Published var landmarkPoints: [CGPoint]?

    private let ciContext = CIContext()
    private let visionQueue = DispatchQueue(label: "FaceAlterApp.vision.queue")

    func detect(sampleBuffer: CMSampleBuffer) async {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectFaceLandmarksRequest { request, _ in
            guard let self,
                  let observation = (request.results as? [VNFaceObservation])?.first,
                  let points = observation.landmarks?.allPoints?.allPoints else {
                Task { @MainActor in
                    self?.landmarkPoints = nil
                }
                return
            }

            Task { @MainActor in
                self.landmarkPoints = points.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            }
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])

        visionQueue.async {
            try? handler.perform([request])
        }
    }

    nonisolated func handle(sampleBuffer: CMSampleBuffer) {
        Task { @MainActor in
            await detect(sampleBuffer: sampleBuffer)
        }
    }
}
