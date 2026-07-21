import CoreMedia
import Vision

/// Safe wrapper for crossing concurrency boundaries with a `VNFaceObservation`.
///
/// `VNFaceObservation` is a reference type that is not `Sendable`, but Vision
/// produces it on a background queue and the result is only ever read (never
/// mutated) once handed off to the main actor. Wrapping it in an
/// `@unchecked Sendable` value lets us move the observation across the
/// nonisolated detection boundary into `@MainActor`-isolated state without
/// copying, while documenting the read-only invariant that makes it safe.
struct SendableFaceObservation: @unchecked Sendable {
    let observation: VNFaceObservation

    init(observation: VNFaceObservation) {
        self.observation = observation
    }
}

/// Safe wrapper for crossing concurrency boundaries with a `CMSampleBuffer`.
///
/// `CMSampleBuffer` is a Core Media reference type that is not `Sendable`.
/// Vision produces frames on the capture output's serial queue and hands the
/// buffer off to the main actor for read-only display/compositing. Wrapping it
/// documents the single-owner handoff invariant that makes the transfer safe.
struct SendableSampleBuffer: @unchecked Sendable {
    let buffer: CMSampleBuffer

    init(buffer: CMSampleBuffer) {
        self.buffer = buffer
    }
}

/// Safe wrapper for crossing concurrency boundaries with a `CVPixelBuffer`.
///
/// `CVImageBuffer`/`CVPixelBuffer` is a Core Video reference type that is
/// not `Sendable`. It is created outside the DispatchQueue closure and only
/// consumed read-only on Vision, so wrapping it in `@unchecked Sendable`
/// documents that single-owner handoff.
struct SendablePixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer?

    init(value: CVPixelBuffer?) {
        self.value = value
    }
}
