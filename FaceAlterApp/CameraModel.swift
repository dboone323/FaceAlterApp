import AVFoundation
import CoreImage
import Vision

final class CameraModel: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "FaceAlterApp.camera.session")
    private var hasConfigured = false
    private nonisolated(unsafe) weak var landmarkDetector: FaceLandmarkDetector?

    func start() {
        sessionQueue.async { [weak self] in
            self?.configureSession()
            self?.session.startRunning()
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

        guard let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
              session.canAddInput(videoInput) else {
            session.commitConfiguration()
            return
        }

        session.addInput(videoInput)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "FaceAlterApp.camera.sample"))

        if session.canAddOutput(output) {
            session.addOutput(output)
        }

        session.sessionPreset = .vga640x480
        session.commitConfiguration()
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let detector = landmarkDetector else { return }
        Task { @MainActor in
            await detector.detect(sampleBuffer: sampleBuffer)
        }
    }
}
