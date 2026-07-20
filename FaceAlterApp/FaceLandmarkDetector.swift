import AppKit
import AVFoundation
import CoreImage
import Vision

@MainActor
final class FaceLandmarkDetector: ObservableObject {
    @Published var landmarkPoints: [CGPoint]?
    /// Temporally-smoothed landmarks (exponential moving average across frames).
    /// Consuming these instead of the raw `landmarkPoints` for the warp removes
    /// the per-frame jitter that made the overlay wobble / "laggy refresh".
    @Published var smoothedLandmarks: [CGPoint]?
    private var _smoothed: [CGPoint]?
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
            self.smoothedLandmarks = self.smooth(points: points.isEmpty ? nil : points)
            self.lastSampleBuffer = sendableBuffer.buffer
            self.currentYaw = yaw
        }
    }

    /// Exponential moving average over consecutive frames. New detection is
    /// blended with the previous smoothed value at `alpha` (higher = snappier,
    /// lower = smoother). Returns nil when no face is present so the overlay can
    /// fall back cleanly, and re-seeds when the point count changes.
    ///
    /// The math is factored into the pure `ema(prev:next:alpha:)` so it can be
    /// unit-tested deterministically (see FaceLandmarkDetectorTests).
    private func smooth(points: [CGPoint]?) -> [CGPoint]? {
        guard let points, !points.isEmpty else {
            _smoothed = nil
            return nil
        }
        guard let prev = _smoothed, prev.count == points.count else {
            _smoothed = points
            return points
        }
        _smoothed = Self.ema(prev: prev, next: points, alpha: 0.4)
        return _smoothed
    }

    /// Pure exponential moving average: `out = prev + alpha * (next - prev)`.
    static func ema(prev: [CGPoint], next: [CGPoint], alpha: CGFloat) -> [CGPoint] {
        zip(prev, next).map { p, q in
            CGPoint(x: p.x + alpha * (q.x - p.x),
                    y: p.y + alpha * (q.y - p.y))
        }
    }

    // MARK: - Person segmentation (real head silhouette for the blend mask)

    /// On-device person-segmentation request (Vision, macOS 12+). The request is
    /// created per call (it is non-Sendable and main-actor-bound) and driven from
    /// the nonisolated camera delegate; `VNStatefulRequest` keeps temporal
    /// stabilization by reusing the cached observation in the detector.
    private let segmentationQueue = DispatchQueue(label: "FaceAlterApp.segmentation.queue")

    /// Most recent person-segmentation mask (grayscale 8-bit, white = person),
    /// full-frame normalized-space. Consumed by the blend mask so the overlay
    /// edge follows the real head/hair silhouette instead of a bbox ellipse.
    private var latestSegmentationMask: CGImage?

    /// Runs person segmentation on the given sample buffer. Cheap when called
    /// every frame but skips work when no buffer is available.
    nonisolated func updatePersonSegmentation(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .balanced
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        var maskImage: CGImage?
        segmentationQueue.sync {
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
            try? handler.perform([req])
            if let obs = req.results?.first as? VNPixelBufferObservation {
                maskImage = FaceBlendRenderer.sharedCIContext.createCGImage(
                    CIImage(cvPixelBuffer: obs.pixelBuffer),
                    from: CIImage(cvPixelBuffer: obs.pixelBuffer).extent
                )
            }
        }
        Task { @MainActor [weak self] in
            self?.latestSegmentationMask = maskImage
        }
    }

    /// Returns the current person-segmentation mask, if any.
    var personSegmentationMask: CGImage? { latestSegmentationMask }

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
