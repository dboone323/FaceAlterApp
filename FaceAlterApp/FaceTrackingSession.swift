import Foundation
import AVFoundation
import CoreImage
import Vision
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

    private let visionQueue = DispatchQueue(label: "FaceAlterApp.tracking.queue")

    /// The active tracker. `nil` means we are between detections and the next
    /// frame will run a fresh `VNDetectFaceLandmarksRequest` to re-seed it.
    private var tracker: VNTrackObjectRequest?

    /// Detection-only request reused across re-seed frames.
    private let detectRequest = VNDetectFaceLandmarksRequest()

    private let minConfidenceToKeepTracking: Float = 0.5
    private let reacquireEveryNFrames = 30
    private var frameCounter = 0

    // MARK: - Frame ingestion

    /// Call from a background queue (e.g. the camera sample-buffer delegate).
    /// Vision work runs on `visionQueue`; only `Sendable` bridged values are
    /// published back to the main actor.
    nonisolated func ingest(sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let sendable = SendablePixelBuffer(value: pixelBuffer)
        visionQueue.async { [weak self] in
            guard let self, let pb = sendable.value else { return }
            Task { @MainActor in
                self.process(pixelBuffer: pb)
            }
        }
    }

    private func process(pixelBuffer: CVPixelBuffer) {
        frameCounter += 1
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])

        let observation: VNFaceObservation?
        var points: [CGPoint] = []

        // Re-seed with a full detection every N frames, or whenever the tracker
        // is missing / low-confidence. Otherwise advance the lightweight tracker.
        let shouldDetect = tracker == nil
            || trackingConfidence < minConfidenceToKeepTracking
            || frameCounter % reacquireEveryNFrames == 0

        if shouldDetect {
            do {
                try handler.perform([detectRequest])
                if let obs = detectRequest.results?.first as? VNFaceObservation {
                    observation = obs
                    tracker = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: obs.boundingBox))
                    trackingConfidence = 1.0
                } else {
                    observation = nil
                    tracker = nil
                    trackingConfidence = 0
                }
            } catch {
                AppLogger.arkit.error("[ERROR] face detection failed: \(error.localizedDescription)")
                observation = nil
                tracker = nil
                trackingConfidence = 0
            }
        } else if let tracker {
            do {
                try handler.perform([tracker])
                if let obs = tracker.results?.first as? VNFaceObservation {
                    observation = obs
                    // Confidence lives on the detected object observation that
                    // the tracker produced, not on the request itself.
                    if let detected = tracker.results?.first as? VNDetectedObjectObservation {
                        trackingConfidence = detected.confidence
                    } else {
                        trackingConfidence = 1.0
                    }
                } else {
                    observation = nil
                    trackingConfidence = 0
                }
            } catch {
                AppLogger.arkit.error("[ERROR] face tracking failed: \(error.localizedDescription)")
                observation = nil
                self.tracker = nil
                trackingConfidence = 0
            }
        } else {
            observation = nil
        }

        if let obs = observation,
           let raw = obs.landmarks?.allPoints?.normalizedPoints, !raw.isEmpty {
            let b = obs.boundingBox
            points = raw.map { CGPoint(x: b.minX + $0.x * b.width, y: b.minY + $0.y * b.height) }
        }

        let sendableObs = observation.map { SendableFaceObservation(observation: $0) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.trackedObservation = sendableObs?.observation
            self.landmarkPoints = points.isEmpty ? nil : points
        }
    }

    /// Reset tracking state (e.g. when the camera stops or the subject leaves).
    func reset() {
        tracker = nil
        trackingConfidence = 0
        frameCounter = 0
        Task { @MainActor [weak self] in
            self?.trackedObservation = nil
            self?.landmarkPoints = nil
        }
    }
}
