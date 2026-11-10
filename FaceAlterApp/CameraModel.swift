import AVFoundation
import CoreImage
import Vision
import Combine
import os.log

/// AVCapture session owner. Thread-safety is managed explicitly: session
/// configuration/start runs on the serial `sessionQueue`, and the video
/// sample-buffer delegate runs on its own dedicated queue. Given this
/// self-managed synchronization, the type is safe to hand to `@Sendable`
/// closures (e.g. `DispatchQueue.async`), hence `@unchecked Sendable`.
final class CameraModel: NSObject, ObservableObject, @unchecked Sendable {

    let session = AVCaptureSession()
    let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.facealtapp.camera.session")
    private var hasConfigured = false
    private nonisolated(unsafe) weak var landmarkDetector: FaceLandmarkDetector?

    // Deferred start / capture readiness — observed via KVO, not a closure.
    var captureReadiness: AVCapturePhotoOutput.CaptureReadiness? = nil
    var captureReadinessDescription: String { captureReadiness.map { "\($0)" } ?? "<readyness-unavailable>" }
    private var readinessObservation: NSKeyValueObservation?

    /// UI-visible configuration error for SwiftUI to surface (so a failed
    /// setup shows a message instead of a silently black preview). `nil`
    /// while healthy. Always mutated on the main actor; configuration itself
    /// runs on `sessionQueue`.
    @Published private(set) var lastError: String?

    /// Records a configuration failure for the UI. Hops to the main actor
    /// because `@Published` mutations must reach SwiftUI on the main thread.
    /// A `String` (not `Error`) keeps the published value trivially Sendable.
    private func reportError(_ message: String) {
        Task { @MainActor in self.lastError = message }
    }

    /// Clears a previous error, e.g. when (re)starting the session.
    private func clearError() {
        Task { @MainActor in self.lastError = nil }
    }

    /// The authorization state surfaced to the UI.
    enum CameraAuthorizationState {
        case notDetermined, authorized, denied, restricted
    }

    @Published private(set) var authorizationState: CameraAuthorizationState = .notDetermined

    /// Asks the system for camera authorization, delivering the result to
    /// `completion`. Wired to `AVCaptureDevice.requestAccess(for:)` in the
    /// production override init.
    private func requestAccessForVideo(completion: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            completion(granted)
        }
    }

    /// Drive the authorization flow, then start the capture session when
    /// authorized.
    func prepareAndStart() {
        switch self.authorizationState {
        case .authorized:
            start()
        case .notDetermined:
            // One-shot publish closure: `prepareAndStart` is called from
            // ContentView's `.task`, which holds `cameraModel` strongly until
            // the user responds to the system prompt, so a strong capture
            // here is safe and avoids the cost of a weak-reference lookup.
            self.accessRequester { [self] granted in
                Task { @MainActor in
                    if granted {
                        self.authorizationState = .authorized
                        self.start()
                    } else {
                        self.authorizationState = .denied
                    }
                }
            }
        case .denied, .restricted:
            // Already decided: do not request again and never start an
            // unauthorized capture session (a denied device leaves a dead
            // preview with no explanation for the user).
            break
        }
    }

    // Maps an `AVAuthorizationStatus` onto the UI-facing state.
    private func authorizationStatusToState(_ status: AVAuthorizationStatus) -> CameraAuthorizationState {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .notDetermined
        }
    }

    /// Supplies the capture device for session configuration. Production
    /// uses the system default camera; tests inject a provider returning
    /// `nil` so configuration runs the no-device path without touching real
    /// hardware — creating an `AVCaptureDeviceInput` is what triggers the
    /// macOS camera permission prompt inside whatever process hosts the
    /// session (issue #13).
    private let videoDeviceProvider: () -> AVCaptureDevice?

    /// Reads the current macOS camera authorization status. Injected as a
    /// seam so the authorization flow can be driven without a real device
    /// or the real TCC (issue #15).
    private let authorizationStatusProvider: () -> AVAuthorizationStatus

    /// Asks the system for camera authorization. Injected as a seam so the
    /// authorization flow can be driven without a real device or the real
    /// TCC (issue #15).
    private let accessRequester: (@escaping (Bool) -> Void) -> Void

    override init() {
        self.videoDeviceProvider = { AVCaptureDevice.default(for: .video) }
        self.authorizationStatusProvider = { AVCaptureDevice.authorizationStatus(for: .video) }
        self.accessRequester = { completion in
            AVCaptureDevice.requestAccess(for: .video) { granted in
                completion(granted)
            }
        }
        super.init()
        self.authorizationState = authorizationStatusToState(self.authorizationStatusProvider())
    }

    /// Internal seam: inject all three providers so tests can drive every
    /// authorization transition without a real device or the real TCC.
    init(videoDeviceProvider: @escaping () -> AVCaptureDevice?,
         authorizationStatusProvider: @escaping () -> AVAuthorizationStatus = {
             AVCaptureDevice.authorizationStatus(for: .video)
         },
         accessRequester: @escaping (@escaping (Bool) -> Void) -> Void = { completion in
             AVCaptureDevice.requestAccess(for: .video) { granted in
                 completion(granted)
             }
         }) {
        self.videoDeviceProvider = videoDeviceProvider
        self.authorizationStatusProvider = authorizationStatusProvider
        self.accessRequester = accessRequester
        super.init()
        self.authorizationState = authorizationStatusToState(self.authorizationStatusProvider())
    }

    func start() {
        clearError()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureSession()
            self.session.startRunning()
            AppLogger.camera.debug("Camera session started")
        }
    }

    func setLandmarkDetector(_ detector: FaceLandmarkDetector) {
        self.landmarkDetector = detector
    }

    private func configureSession() {
        guard !hasConfigured else { return }
        hasConfigured = true

        session.beginConfiguration()
        session.sessionPreset = .high

        guard let videoDevice = videoDeviceProvider() else {
            AppLogger.logError(AppLogger.camera, category: "configureSession", message: "No video device found")
            reportError("No camera found on this Mac.")
            session.commitConfiguration()
            return
        }

        do {
            let videoInput = try AVCaptureDeviceInput(device: videoDevice)
            guard session.canAddInput(videoInput) else {
                AppLogger.logWarning(AppLogger.camera, message: "Cannot add video input to session")
                reportError("Could not attach the camera to the capture session.")
                session.commitConfiguration()
                return
            }
            session.addInput(videoInput)
            AppLogger.camera.debug("Video input added successfully")
        } catch {
            AppLogger.logError(AppLogger.camera, category: "configureSession", message: "Failed to create video input", error: error)
            reportError("Could not open the camera: \(error.localizedDescription)")
            session.commitConfiguration()
            return
        }

        // Video output — preferred for live face detection/warp path.
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.setSampleBufferDelegate(self, queue: DispatchQueue(label: "FaceAlterApp.camera.sample"))
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
            AppLogger.camera.debug("Video output added successfully")
        } else {
            AppLogger.logWarning(AppLogger.camera, message: "Cannot add video output to session")
            reportError("Could not add the live video output to the capture session.")
        }

        // Photo output — high-res stills for reference-photo path.
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
            if let largest = videoDevice.activeFormat.supportedMaxPhotoDimensions.max(by: {
                Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
            }) {
                photoOutput.maxPhotoDimensions = largest
            }
            if photoOutput.isResponsiveCaptureSupported {
                photoOutput.isResponsiveCaptureEnabled = true
            }
            if photoOutput.isFastCapturePrioritizationSupported {
                photoOutput.isFastCapturePrioritizationEnabled = true
            }
            if photoOutput.isZeroShutterLagSupported {
                photoOutput.isZeroShutterLagEnabled = true
            }
            AppLogger.camera.debug("Photo output added successfully")
        } else {
            AppLogger.logWarning(AppLogger.camera, message: "Cannot add photo output to session")
            reportError("Could not add the photo output to the capture session.")
        }

        // Deferred start lives on AVCaptureSession, not on individual outputs.
        // The protocol-backed delegate path is not compile-time available on
        // this host SDK, so we observe readiness via KVO and leave deferred
        // start behavior as best-effort rather than crashing the build.
        startObservingReadiness()

        session.commitConfiguration()
    }

    private func startObservingReadiness() {
        readinessObservation = photoOutput.observe(\.captureReadiness, options: [.new]) { [weak self] _, change in
            guard let self, let readiness = change.newValue else { return }
            Task { @MainActor in self.captureReadiness = readiness }
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate
extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let detector = landmarkDetector else { return }
        // The detector's entry points are main-actor-isolated but return in
        // microseconds (throttle check + task spawn), so hop there instead of
        // blocking this high-frequency delegate on Vision work. The buffer is
        // wrapped before crossing the Task boundary (CMSampleBuffer is not
        // Sendable).
        let sendableBuffer = SendableSampleBuffer(buffer: sampleBuffer)
        Task { @MainActor [weak detector] in
            guard let detector else { return }
            detector.detect(sampleBuffer: sendableBuffer.buffer)
            detector.updatePersonSegmentation(sampleBuffer: sendableBuffer.buffer)
        }
    }
}
