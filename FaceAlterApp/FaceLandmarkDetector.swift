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
    @Published var isMouthOpen: Bool = false
    @Published var isRecordingVideo = false
    @Published var savedVideoURL: URL?
    @Published var desiredStyle: FilterType = .none
    /// Most recent warp-pipeline failure, surfaced to the UI (WarpScreen shows
    /// a banner). Written by `FaceWarpCompositor.composeBlendedFrame` — set on
    /// warp failure, cleared on the next successful compose — this type only
    /// publishes it; the assignment intentionally lives in the compositor,
    /// next to the `WarpPipeline` call that can throw.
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

    // MARK: - Vision plumbing (findings 2b / 2e / 2f)

    /// Vision orientation for live camera buffers (finding 2f).
    ///
    /// `.up` is CORRECT here, not a placeholder: the app never configures
    /// rotation on the capture connection, so buffers arrive upright (row 0 =
    /// visual top) — which is exactly what `.up` tells Vision. Do NOT
    /// "derive" this from `connection.videoOrientation`: that property
    /// describes the rotation AVFoundation already applied, so mapping it to
    /// an EXIF orientation would double-rotate the image. Pinned by
    /// EmpiricalOrientationTests; revisit only with an on-device check.
    nonisolated static let liveBufferOrientation: CGImagePropertyOrientation = .up

    /// Mouth-open heuristic over Vision `innerLips` normalized points
    /// (finding 2e).
    ///
    /// Compares the mean y of the first three points against the mean y of the
    /// next three; a normalized gap wider than 0.022 reads as "open". The
    /// 0,1,2-vs-3,4,5 split is an EMPIRICAL assumption — tuned against real
    /// Vision output, where the inner-lip region's first points trace the
    /// upper lip and the next trace the lower lip — not a documented Apple
    /// contract. This is the single choke point (used by `detect` and by
    /// `FaceWarpCompositor`'s mouth-cavity cutout), so the assumption and its
    /// tests live in exactly one place.
    nonisolated static func isMouthOpen(innerLips: [CGPoint]?) -> Bool {
        guard let innerLips, innerLips.count >= 6 else { return false }
        let topY = (innerLips[0].y + innerLips[1].y + innerLips[2].y) / 3
        let bottomY = (innerLips[3].y + innerLips[4].y + innerLips[5].y) / 3
        return abs(topY - bottomY) > 0.022
    }

    /// Drop-when-busy + throttle gates (finding 2b). Main-actor state: only
    /// touched from `detect()` / `updatePersonSegmentation()`, which both run
    /// on the main actor and return in microseconds — the capture thread never
    /// blocks on Vision, and Vision never queues behind itself.
    private var detectionInFlight = false
    private var lastDetectionStart: CFTimeInterval = 0
    private var segmentationInFlight = false
    private var lastSegmentationStart: CFTimeInterval = 0

    /// Box for the reused segmentation request (finding 2b).
    ///
    /// `VNGeneratePersonSegmentationRequest` is a `VNStatefulRequest`: reusing
    /// ONE instance across frames is the documented way to get temporal
    /// stabilization — a fresh request per frame gets none. The box is built
    /// once and never mutated; the request itself is only ever `perform`ed
    /// inside the single in-flight segmentation task, and the drop-when-busy
    /// gate guarantees there is never more than one such task — which also
    /// serializes the non-thread-safe `perform`. The `@unchecked Sendable`
    /// documents that manual discipline.
    private struct SegmentationRequestBox: @unchecked Sendable {
        let request: VNGeneratePersonSegmentationRequest
    }
    private nonisolated let segmentationRequestBox = SegmentationRequestBox(request: {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .balanced
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return req
    }())

    /// Runs face-landmark detection for one camera frame.
    ///
    /// Called on the main actor (CameraModel hops here from the nonisolated
    /// capture delegate). The per-frame cost is a throttle check —
    /// microseconds — so neither the capture thread nor the main thread ever
    /// blocks on Vision. The blocking `perform` runs in a detached task;
    /// drop-when-busy + ~10fps throttle guarantee at most one in flight, so a
    /// slow Vision request can never queue up behind itself and stall the
    /// pipeline: excess frames are dropped and the last published landmarks
    /// stay on screen.
    func detect(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let now = CACurrentMediaTime()
        guard !detectionInFlight, now - lastDetectionStart >= 0.1 else { return }
        detectionInFlight = true
        lastDetectionStart = now

        // Both buffers are non-Sendable; wrap before crossing into the task.
        let sendablePixelBuffer = SendablePixelBuffer(value: pixelBuffer)
        let sendableSampleBuffer = SendableSampleBuffer(buffer: sampleBuffer)
        Task.detached(priority: .userInitiated) { [sendablePixelBuffer, sendableSampleBuffer] in
            var observation: VNFaceObservation?
            var points: [CGPoint] = []
            var yaw: Float = 0
            var mouthOpen = false
            autoreleasepool {
                guard let localPixelBuffer = sendablePixelBuffer.value else { return }

                // A fresh request per detection: landmarks are not stateful,
                // so reuse buys nothing and a local keeps the task self-contained.
                let request = VNDetectFaceLandmarksRequest()
                request.revision = VNDetectFaceLandmarksRequestRevision3
                let handler = VNImageRequestHandler(cvPixelBuffer: localPixelBuffer,
                                                   orientation: Self.liveBufferOrientation,
                                                   options: [:])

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
                    // Vision failures must not be swallowed silently.
                    AppLogger.arkit.error("[ERROR] face landmark detection failed: \(error.localizedDescription)")
                }
                mouthOpen = Self.isMouthOpen(innerLips: observation?.landmarks?.innerLips?.normalizedPoints)
            }
            let sendableObservation = observation.map { SendableFaceObservation(observation: $0) }

            // Bridge back: only Sendable values cross into the MainActor
            // closure. This hop always runs, so the in-flight gate is always
            // released.
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.detectionInFlight = false
                self.currentObservation = sendableObservation?.observation
                self.landmarkPoints = points.isEmpty ? nil : points
                self.smoothedLandmarks = self.smooth(points: points.isEmpty ? nil : points)
                self.lastSampleBuffer = sendableSampleBuffer.buffer
                self.currentYaw = yaw
                self.isMouthOpen = mouthOpen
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

    /// Most recent person-segmentation mask (grayscale 8-bit, white = person),
    /// full-frame normalized-space. Consumed by the blend mask so the overlay
    /// edge follows the real head/hair silhouette instead of a bbox ellipse.
    private var latestSegmentationMask: CGImage?

    /// Returns the current person-segmentation mask, if any.
    var personSegmentationMask: CGImage? { latestSegmentationMask }

    /// Runs person segmentation for one camera frame (finding 2b).
    ///
    /// Same shape as `detect`: main-actor throttle/drop-when-busy gate, the
    /// blocking Vision work in a detached task, the mask published on the
    /// main actor. Throttled to ~5fps — the silhouette changes slower than
    /// landmarks, and segmentation is the pricier request. Unlike landmarks,
    /// the request object is REUSED across frames (see
    /// `segmentationRequestBox`): that reuse is what gives Vision's temporal
    /// stabilization.
    func updatePersonSegmentation(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let now = CACurrentMediaTime()
        guard !segmentationInFlight, now - lastSegmentationStart >= 0.2 else { return }
        segmentationInFlight = true
        lastSegmentationStart = now

        let box = segmentationRequestBox
        let sendablePixelBuffer = SendablePixelBuffer(value: pixelBuffer)
        Task.detached(priority: .userInitiated) { [box, sendablePixelBuffer] in
            var maskImage: CGImage?
            autoreleasepool {
                guard let localPixelBuffer = sendablePixelBuffer.value else { return }
                let handler = VNImageRequestHandler(cvPixelBuffer: localPixelBuffer,
                                                   orientation: Self.liveBufferOrientation,
                                                   options: [:])
                do {
                    try handler.perform([box.request])
                    if let result = box.request.results?.first as? VNPixelBufferObservation {
                        let ciImage = CIImage(cvPixelBuffer: result.pixelBuffer)
                        maskImage = FaceBlendRenderer.sharedCIContext.createCGImage(ciImage, from: ciImage.extent)
                    }
                } catch {
                    AppLogger.arkit.error("[ERROR] person segmentation failed: \(error.localizedDescription)")
                }
            }
            // Always runs: releases the gate and publishes (or clears) the mask.
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.segmentationInFlight = false
                self.latestSegmentationMask = maskImage
            }
        }
    }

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
        guard videoRecorder == nil, !isRecordingVideo else { return }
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
        // Throttle the full-frame render: the styled preview only needs
        // ~20fps, so skip the render (and the CIFilter) on in-between frames
        // when we are not recording. Recording still renders every frame —
        // a movie needs them all.
        if !recordingFromCamera {
            let now = CACurrentMediaTime()
            guard now - lastStyledPreviewTime >= 1.0 / 20.0 else { return }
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
