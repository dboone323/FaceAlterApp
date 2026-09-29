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
/// Wrapping it in `@unchecked Sendable` does NOT transfer exclusive
/// ownership: the capture pipeline may still hold a reference, and the
/// detector itself retains the buffer on the main actor (`lastSampleBuffer`),
/// so there is no single-owner handoff. Sharing is safe only because every
/// holder treats the buffer as read-only and never mutates it.
struct SendableSampleBuffer: @unchecked Sendable {
    let buffer: CMSampleBuffer

    init(buffer: CMSampleBuffer) {
        self.buffer = buffer
    }
}

/// Safe wrapper for crossing concurrency boundaries with a `CVPixelBuffer`.
///
/// `CVImageBuffer`/`CVPixelBuffer` is a Core Video reference type that is
/// not `Sendable`. Like the sample buffer it is extracted from, it may still
/// be referenced by the capture pipeline — there is no single-owner handoff.
/// The wrapper is safe to share only for read-only use, with no mutation
/// after crossing the queue boundary.
struct SendablePixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer?

    init(value: CVPixelBuffer?) {
        self.value = value
    }
}
