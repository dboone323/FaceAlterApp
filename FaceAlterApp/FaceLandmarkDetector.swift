import AppKit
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
    @Published var desiredStyle: FilterType = .none

    weak var cameraModel: CameraModel?
    weak var referencePhotoStore: ReferencePhotoStore?

    init(referencePhotoStore: ReferencePhotoStore? = nil) {
        self.referencePhotoStore = referencePhotoStore
    }

    private let visionQueue = DispatchQueue(label: "FaceAlterApp.vision.queue")

    /// Called from the nonisolated `AVCaptureVideoDataOutput` sample-buffer
    /// delegate on a background queue. Vision work runs synchronously on a
    /// serial queue, then only lightweight, `Sendable` values are bridged back
    /// to the main actor.
    nonisolated func detect(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])

        var localObservation: VNFaceObservation?
        var localPoints: [CGPoint] = []
        var localYaw: Float = 0

        visionQueue.sync {
            try? handler.perform([request])
            localObservation = request.results?.first as? VNFaceObservation
            // Vision `allPoints.normalizedPoints` are normalized to the face
            // bounding box. Convert to FULL-IMAGE normalized coordinates (still
            // bottom-left origin) so live and reference landmarks share one space
            // for full-frame warping.
            if let obs = localObservation,
               let raw = obs.landmarks?.allPoints?.normalizedPoints, !raw.isEmpty {
                let b = obs.boundingBox
                localPoints = raw.map { CGPoint(x: b.minX + $0.x * b.width,
                                                y: b.minY + $0.y * b.height) }
            } else {
                localPoints = []
            }
            localYaw = ReferencePhotoStore.calculateYaw(observation: localObservation)
        }

        let sendable = localObservation.map { SendableFaceObservation(observation: $0) }
        let sendableBuffer = SendableSampleBuffer(buffer: sampleBuffer)
        let points = localPoints
        let yaw = localYaw

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.currentObservation = sendable?.observation
            self.landmarkPoints = points.isEmpty ? nil : points
            self.lastSampleBuffer = sendableBuffer.buffer
            self.currentYaw = yaw
        }
    }

    func takeReferencePhoto() async {
        guard let observation = currentObservation,
              let sampleBuffer = lastSampleBuffer else { return }
        referencePhotoStore?.update(from: sampleBuffer, observation: observation)
    }

    private var videoRecorder: VideoRecorder?
    private var recordStartTime: CMTime?

    func startVideoRecording() {
        guard videoRecorder == nil else { return }
        let recorder = VideoRecorder()
        self.recordStartTime = CMTime(
            value: CMTimeValue(Date().timeIntervalSince1970 * 1_000_000_000),
            timescale: 1_000_000_000
        )
        self.videoRecorder = recorder
        self.isRecordingVideo = true
        Task {
            await recorder.start(
                outputURL: FileManager.default.temporaryDirectory.appendingPathComponent("FaceWarp_\(UUID().uuidString).mp4"),
                size: CGSize(width: 640, height: 480)
            )
        }
    }

    func recordFrame(_ image: NSImage) async {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let time: CMTime
        if let start = recordStartTime {
            time = CMTime(
                value: CMTimeValue(Date().timeIntervalSince1970 * 1_000_000_000),
                timescale: 1_000_000_000
            ) - start
        } else {
            recordStartTime = CMTime(
                value: CMTimeValue(Date().timeIntervalSince1970 * 1_000_000_000),
                timescale: 1_000_000_000
            )
            time = .zero
        }
        guard let recorder = videoRecorder else { return }
        await recorder.append(image: cgImage, at: time)
    }

    func stopVideoRecording() async {
        guard let recorder = videoRecorder else { return }
        self.videoRecorder = nil
        self.isRecordingVideo = false
        await recorder.stop()
    }
}
