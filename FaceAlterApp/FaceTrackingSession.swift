import Foundation
import AVFoundation
import CoreImage
import Vision
import QuartzCore
import os.log

/// Phase 5 — Face tracking on macOS 27.
///
/// The original implementation guide assumed `ARKit.ARFaceAnchor`, which does
/// NOT exist on macOS (ARKit on the Mac only offers world/room tracking, hand
/// tracking, and barcode detection — no face anchor). The real, verified macOS
/// API surface for face tracking is Vision:
///
///   - `VNDetectFaceLandmarksRequest`  — per-frame detection
///   - `VNTrackObjectRequest`         — temporal tracking of the detected
///                                      bounding box across frames
///   - `VNImageRequestHandler`        — drives both from a pixel buffer
///
/// This type owns a `VNTrackObjectRequest` that is (re)seeded by detection
/// whenever tracking confidence drops, giving a stable per-frame
/// `VNFaceObservation` without ARKit. It is fed from the same
/// `AVCaptureVideoDataOutput` sample-buffer delegate that drives
/// `FaceLandmarkDetector`, so no extra camera plumbing is required.
@MainActor
final class FaceTrackingSession: ObservableObject {

    /// Most recent tracked face observation (normalized coordinates).
    @Published private(set) var trackedObservation: VNFaceObservation?

    /// Mirror of the detection's smoothed landmarks for consumers that want
    /// points directly (e.g. the overlay).
    @Published private(set) var landmarkPoints: [CGPoint]?

    /// Tracking health: 1.0 = locked, 0.0 = lost (will re-detect next frame).
    @Published private(set) var trackingConfidence: Float = 0

    /// Serial queue for the Vision requests. `nonisolated` — `DispatchQueue`
    /// is `Sendable`, so the nonisolated `ingest` entry point can reach it
    /// without dragging the whole session off the main actor.
    private nonisolated let visionQueue = DispatchQueue(label: "FaceAlterApp.tracking.queue")

    /// Mutable Vision pipeline state. Kept OUTSIDE the `@MainActor`-isolated
    /// session so `VisionPipeline.run(pixelBuffer:)` can execute on
    /// `visionQueue` instead of the main thread. Every value in here is only
    /// ever touched on `visionQueue` (serial), which also serializes the
    /// non-thread-safe `VNRequest.perform` calls — the `@unchecked Sendable`
    /// is sound under that single-queue discipline. `nonisolated` so the
    /// nonisolated `ingest` can hand it to the background queue.
    private nonisolated let pipeline = VisionPipeline()

    /// Drop-when-busy + throttle gate state for `ingestGated`, mirroring
    /// `FaceLandmarkDetector.detect()` (0.1s, ~10fps). Main-actor isolated
    /// like the detector's: the check itself stays on the main actor, so it
    /// costs microseconds and never blocks the capture thread.
    private var trackingInFlight = false
    private var lastTrackingStart: CFTimeInterval = 0

    // MARK: - Frame ingestion

    /// Call from a background queue (e.g. the camera sample-buffer delegate).
    /// The frame hops to the main actor, where the gate decides whether it
    /// runs at all; accepted frames do their Vision work on `visionQueue` —
    /// never on the main thread. Only lightweight `Sendable` results are
    /// published back to the main actor.
    nonisolated func ingest(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let sendable = SendablePixelBuffer(value: pixelBuffer)
        Task { @MainActor [weak self] in
            self?.ingestGated(sendable)
        }
    }

    /// The ingest gate, mirroring `FaceLandmarkDetector.detect()`: drop the
    /// frame when a Vision pass is already in flight or the 0.1s throttle
    /// window has not elapsed, so `visionQueue` can never accumulate a
    /// backlog when Vision runs slower than the camera feed.
    private func ingestGated(_ sendable: SendablePixelBuffer) {
        let now = CACurrentMediaTime()
        guard !trackingInFlight, now - lastTrackingStart >= 0.1 else { return }
        trackingInFlight = true
        lastTrackingStart = now
        // `pipeline` and `visionQueue` are both `nonisolated` `Sendable` lets,
        // so they can be captured directly — no `self` (non-Sendable) crosses
        // the `@Sendable` closure boundary.
        visionQueue.async { [sendable, pipeline] in
            guard let pb = sendable.value else {
                // No frame to process — still release the gate, or the
                // pipeline would stay shut forever.
                Task { @MainActor in self.trackingInFlight = false }
                return
            }
            // Heavy Vision work happens HERE on `visionQueue`. Only the
            // `Sendable` result hops back to the main actor for publishing.
            let result = pipeline.run(pixelBuffer: pb)
            // Deliberately strong: this is a one-shot closure — the queue
            // block already holds `self` until the frame is processed, and
            // both captures release when this publish completes, so there
            // is no retain cycle. (Fixes the ImplicitStrongCapture warning
            // from the previous weak/strong mismatch.)
            Task { @MainActor in
                if let errorMessage = result.errorMessage {
                    AppLogger.arkit.error("\(errorMessage)")
                }
                self.trackedObservation = result.observation?.observation
                self.landmarkPoints = result.points.isEmpty ? nil : result.points
                self.trackingConfidence = result.confidence
                self.trackingInFlight = false
            }
        }
    }

    /// Reset tracking state (e.g. when the camera stops or the subject leaves).
    func reset() {
        let pipeline = self.pipeline
        // Serialize against in-flight frames on `visionQueue`. `visionQueue`
        // never hops back to the main actor synchronously, so this cannot
        // deadlock.
        visionQueue.sync { pipeline.resetState() }
        trackedObservation = nil
        landmarkPoints = nil
        trackingConfidence = 0
    }
}

/// One frame of tracking-pipeline output. Everything in here is `Sendable`,
/// so it can hop from `visionQueue` back to the main actor.
private struct TrackedFrame: Sendable {
    var observation: SendableFaceObservation?
    var points: [CGPoint]
    var confidence: Float
    /// Vision failure message, if any — logged on the main actor by the
    /// caller (kept out of the pipeline so the pipeline never has to reason
    /// about `AppLogger`'s isolation).
    var errorMessage: String?
}

/// The Vision half of `FaceTrackingSession`.
///
/// Holds the `VNTrackObjectRequest`, the reused detection request, and the
/// re-seed counters off the main actor so `run(pixelBuffer:)` can execute on
/// a background queue. Callers MUST only invoke it from `visionQueue`
/// (serial): Vision requests are not thread-safe, and the `@unchecked
/// Sendable` conformance is sound only under that single-queue discipline.
private final class VisionPipeline: @unchecked Sendable {

    /// The active tracker. `nil` means we are between detections and the next
    /// frame will run a fresh detection to re-seed it.
    private var tracker: VNTrackObjectRequest?

    /// Detection request reused across frames (re-seed frames AND the
    /// per-frame landmark pass inside the tracked region).
    private let detectRequest = VNDetectFaceLandmarksRequest()

    private let minConfidenceToKeepTracking: Float = 0.5
    private let reacquireEveryNFrames = 30
    private var frameCounter = 0

    /// Last tracking confidence; drives the detect-vs-track decision.
    private var trackingConfidence: Float = 0

    /// Runs one frame through detect-or-track. MUST be called on `visionQueue`.
    func run(pixelBuffer: CVPixelBuffer) -> TrackedFrame {
        frameCounter += 1
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        let fullFrame = CGRect(x: 0, y: 0, width: 1, height: 1)

        var observation: VNFaceObservation?
        var errorMessage: String?

        // Re-seed with a full detection every N frames, or whenever the tracker
        // is missing / low-confidence. Otherwise advance the lightweight tracker.
        let shouldDetect = tracker == nil
            || trackingConfidence < minConfidenceToKeepTracking
            || frameCounter % reacquireEveryNFrames == 0

        if shouldDetect {
            do {
                detectRequest.regionOfInterest = fullFrame
                try handler.perform([detectRequest])
                if let obs = detectRequest.results?.first {
                    observation = obs
                    tracker = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: obs.boundingBox))
                    trackingConfidence = 1.0
                } else {
                    observation = nil
                    tracker = nil
                    trackingConfidence = 0
                }
            } catch {
                errorMessage = "[ERROR] face detection failed: \(error.localizedDescription)"
                observation = nil
                tracker = nil
                trackingConfidence = 0
            }
        } else if let tracker {
            do {
                try handler.perform([tracker])
                // NOTE: `VNTrackObjectRequest.results` are
                // `VNDetectedObjectObservation` — never `VNFaceObservation` —
                // so the tracker alone cannot yield landmarks. Take the tracked
                // box + confidence, then re-run the landmark detector inside
                // that region for a real per-frame `VNFaceObservation`.
                if let detected = tracker.results?.first as? VNDetectedObjectObservation {
                    trackingConfidence = detected.confidence
                    detectRequest.regionOfInterest = detected.boundingBox
                    try handler.perform([detectRequest])
                    detectRequest.regionOfInterest = fullFrame
                    if let obs = detectRequest.results?.first {
                        observation = obs
                    } else {
                        // Tracked box no longer contains a face — drop the
                        // tracker so the next frame re-seeds with a full
                        // detection instead of drifting.
                        observation = nil
                        self.tracker = nil
                        trackingConfidence = 0
                    }
                } else {
                    observation = nil
                    self.tracker = nil
                    trackingConfidence = 0
                }
            } catch {
                errorMessage = "[ERROR] face tracking failed: \(error.localizedDescription)"
                observation = nil
                self.tracker = nil
                trackingConfidence = 0
                detectRequest.regionOfInterest = fullFrame
            }
        }

        var points: [CGPoint] = []
        if let obs = observation,
           let raw = obs.landmarks?.allPoints?.normalizedPoints, !raw.isEmpty {
            let b = obs.boundingBox
            points = raw.map { CGPoint(x: b.minX + $0.x * b.width, y: b.minY + $0.y * b.height) }
        }

        return TrackedFrame(
            observation: observation.map { SendableFaceObservation(observation: $0) },
            points: points,
            confidence: trackingConfidence,
            errorMessage: errorMessage
        )
    }

    /// Clears tracker state. MUST be called on `visionQueue` (see `reset()`).
    func resetState() {
        tracker = nil
        trackingConfidence = 0
        frameCounter = 0
        detectRequest.regionOfInterest = CGRect(x: 0, y: 0, width: 1, height: 1)
    }
}
