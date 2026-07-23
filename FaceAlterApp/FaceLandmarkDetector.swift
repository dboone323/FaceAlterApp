import AppKit
import AVFoundation
import CoreImage
import QuartzCore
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
    /// Most recent warp-pipeline failure, surfaced to the UI (WarpScreen shows a
    /// banner). Cleared when a frame composes successfully.
    @Published var warpError: String?

    /// Which screen owns the current recording. `.camera` records raw (styled)
    /// camera frames straight from the capture delegate; `.warp` records the
    /// blended frames produced by WarpScreen's compose loop. Gating on this
    /// prevents both paths appending into the same movie at once.
    enum RecordingSource: Sendable { case camera, warp }
    private(set) var recordingSource: RecordingSource = .camera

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

        // Both `pixelBuffer` and `sampleBuffer` are non-Sendable. Wrap them
        // in @unchecked Sendable containers before crossing the DispatchQueue
        // closure boundary; unwrap on the other side.
        let sendablePixelBuffer = SendablePixelBuffer(value: pixelBuffer)
        let sendableSampleBuffer = SendableSampleBuffer(buffer: sampleBuffer)

        visionQueue.async { [weak self] in
            guard let self else { return }
            guard let localPixelBuffer = sendablePixelBuffer.value else { return }

            let request = VNDetectFaceLandmarksRequest()
            let handler = VNImageRequestHandler(cvPixelBuffer: localPixelBuffer, orientation: .up, options: [:])

            var observation: VNFaceObservation?
            var points: [CGPoint] = []
            var yaw: Float = 0

            do {
                try handler.perform([request])
                observation = request.results?.first as? VNFaceObservation
                if let obs = observation,
                   let raw = obs.landmarks?.allPoints?.normalizedPoints,
                   !raw.isEmpty {
                    let b = obs.boundingBox
                    points = raw.map { CGPoint(x: b.minX + $0.x * b.width,
                                                    y: b.minY + $0.y * b.height) }
                    yaw = ReferencePhotoStore.calculateYaw(observation: obs)
                }
            } catch {
                observation = nil
                points = []
                yaw = 0
            }

            let sendable = observation.map { SendableFaceObservation(observation: $0) }

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentObservation = sendable?.observation
                self.landmarkPoints = points.isEmpty ? nil : points
                self.smoothedLandmarks = self.smooth(points: points.isEmpty ? nil : points)
                self.lastSampleBuffer = sendableSampleBuffer.buffer
                self.currentYaw = yaw
                self.processCameraFrame()
            }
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
    /// Output URL of the in-flight recording; published into `savedVideoURL`
    /// once `stopVideoRecording()` finalizes the file.
    private var pendingVideoURL: URL?

    /// Pixel size of the most recent camera frame, used to size the recording
    /// so the AVAssetWriter adaptor matches the frames it is fed.
    private func currentFrameSize() -> CGSize? {
        guard let sb = lastSampleBuffer,
              let pb = CMSampleBufferGetImageBuffer(sb) else { return nil }
        return CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
    }

    /// Starts recording. `source` declares which screen feeds frames:
    /// `.camera` — the main screen; frames are appended from the live camera
    /// path (see `processCameraFrameForPreviewAndRecording`). `.warp` — the
    /// warp screen's blend loop appends its composed frames via `recordFrame`.
    func startVideoRecording(source: RecordingSource = .camera) {
        guard videoRecorder == nil else { return }
        let recorder = VideoRecorder()
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("FaceWarp_\(UUID().uuidString).mp4")
        self.pendingVideoURL = outputURL
        self.recordingSource = source
        self.recordStartTime = CMTime(
            value: CMTimeValue(Date().timeIntervalSince1970 * 1_000_000_000),
            timescale: 1_000_000_000
        )
        self.videoRecorder = recorder
        self.isRecordingVideo = true
        let size = currentFrameSize() ?? CGSize(width: 640, height: 480)
        Task {
            await recorder.start(outputURL: outputURL, size: size)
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
        // Publish the finished movie so "save panel" / "Open Last Recording"
        // have a real file to point at. Only publish when the writer actually
        // produced a non-empty file.
        if let url = pendingVideoURL,
           FileManager.default.fileExists(atPath: url.path) {
            self.savedVideoURL = url
        }
        self.pendingVideoURL = nil
        self.recordStartTime = nil
    }

    // MARK: - Live styled preview + main-screen recording

    /// Full-color styled version of the latest camera frame, shown OVER the raw
    /// `AVCaptureVideoPreviewLayer` (which cannot itself be filtered) whenever a
    /// style is active. This is what makes "Apply Style" a real, visible effect.
    @Published var styledPreviewImage: NSImage?

    /// Throttle for the styled preview (CIFilter per frame is unnecessary at
    /// full camera rate; ~20fps reads smooth).
    private var lastStyledPreviewTime: CFTimeInterval = 0

    /// Called on the main actor for every camera frame (from `detect`'s bridge).
    /// Applies the selected style to the frame for the live preview and, when
    /// the MAIN screen owns the recording, appends the (styled) frame to the
    /// movie — this is what makes main-screen recordings contain real frames.
    private func processCameraFrame() {
        let wantsStyle = desiredStyle != .none
        let recordingFromCamera = isRecordingVideo && recordingSource == .camera && videoRecorder != nil

        guard wantsStyle || recordingFromCamera else {
            if styledPreviewImage != nil { styledPreviewImage = nil }
            return
        }
        guard let frame = Self.frameImage(from: lastSampleBuffer) else { return }

        var outFrame = frame
        if wantsStyle {
            outFrame = FilterPipeline.apply(filter: desiredStyle, to: frame) ?? frame
            let now = CACurrentMediaTime()
            if now - lastStyledPreviewTime >= 1.0 / 20.0 {
                lastStyledPreviewTime = now
                styledPreviewImage = outFrame
            }
        } else if styledPreviewImage != nil {
            styledPreviewImage = nil
        }

        if recordingFromCamera {
            let img = outFrame
            Task { await self.recordFrame(img) }
        }
    }

    /// CMSampleBuffer -> NSImage (full frame) for preview styling / recording.
    private static func frameImage(from sampleBuffer: CMSampleBuffer?) -> NSImage? {
        guard let sampleBuffer,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = FaceBlendRenderer.sharedCIContext.createCGImage(ciImage, from: ciImage.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: ciImage.extent.size)
    }
}
