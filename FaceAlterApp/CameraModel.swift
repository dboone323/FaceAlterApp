import AVFoundation
import CoreImage
import Vision
import os.log

final class CameraModel: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "FaceAlterApp.camera.session")
    private var hasConfigured = false
    private nonisolated(unsafe) weak var landmarkDetector: FaceLandmarkDetector?

    func start() {
        let queue = sessionQueue
        queue.async { [weak self] in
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

        guard let videoDevice = AVCaptureDevice.default(for: .video) else {
            AppLogger.logError(AppLogger.camera, category: "configureSession", message: "No video device found")
            session.commitConfiguration()
            return
        }
        
        do {
            let videoInput = try AVCaptureDeviceInput(device: videoDevice)
            guard session.canAddInput(videoInput) else {
                AppLogger.logWarning(AppLogger.camera, message: "Cannot add video input to session")
                session.commitConfiguration()
                return
            }
            session.addInput(videoInput)
            AppLogger.camera.debug("Video input added successfully")
        } catch {
            AppLogger.logError(AppLogger.camera, category: "configureSession", message: "Failed to create video input", error: error)
            session.commitConfiguration()
            return
        }

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "FaceAlterApp.camera.sample"))

        if session.canAddOutput(output) {
            session.addOutput(output)
            AppLogger.camera.debug("Video output added successfully")
        } else {
            AppLogger.logWarning(AppLogger.camera, message: "Cannot add video output to session")
        }

        session.sessionPreset = .vga640x480
        session.commitConfiguration()
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let detector = landmarkDetector else { return }
        detector.detect(sampleBuffer: sampleBuffer)
    }
}
