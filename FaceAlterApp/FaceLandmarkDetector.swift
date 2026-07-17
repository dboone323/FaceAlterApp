import AVFoundation
import CoreImage
import Vision

@MainActor
final class FaceLandmarkDetector: ObservableObject {
    @Published var landmarkPoints: [CGPoint]?
    @Published var currentObservation: VNFaceObservation?
    @Published var lastSampleBuffer: CMSampleBuffer?
    @Published var currentYaw: Float = 0
    @Published var isRecordingVideo = false
    @Published var savedVideoURL: URL?

    weak var cameraModel: CameraModel?
    weak var referencePhotoStore: ReferencePhotoStore?

    init(referencePhotoStore: ReferencePhotoStore? = nil) {
        self.referencePhotoStore = referencePhotoStore
    }

    private let visionQueue = DispatchQueue(label: "FaceAlterApp.vision.queue")

    nonisolated func detect(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])

        visionQueue.sync {
            try? handler.perform([request])
        }

        guard let observation = request.results?.first as? VNFaceObservation else {
            Task { @MainActor in
                self.landmarkPoints = nil
                self.currentObservation = nil
                self.currentYaw = 0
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

    private var videoRecorder: VideoRecorder?
    private var recordStartTime: CMTime?

    func startVideoRecording() {
        guard videoRecorder == nil else { return }
        let recorder = VideoRecorder()
        self.recordStartTime = CMTime(value: Date().timeIntervalSince1970 * 1000, timescale: 1000)
        self.videoRecorder = recorder
        Task {
            await recorder.start(
                outputURL: FileManager.default.temporaryDirectory.appendingPathComponent("FaceWarp_\(UUID().uuidString).mp4"),
                size: CGSize(width: 640, height: 480)
            )
        }
    }

    func recordFrame(_ image: NSImage) async {
        guard let recorder = videoRecorder,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let time = recordStartTime.map { CMTime(value: Date().timeIntervalSince1970 * 1000, timescale: 1000) } ?? .zero
        await recorder.append(image: cgImage, at: time)
    }

    func stopVideoRecording() async {
        guard let recorder = videoRecorder else { return }
        self.videoRecorder = nil
        await recorder.stop()
    }
}
