import AVFoundation
import CoreImage
import Vision

protocol CameraSampleHandler: AnyObject {
    func handle(sampleBuffer: CMSampleBuffer)
}

final class CameraModel: NSObject, ObservableObject {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "FaceAlterApp.camera.session")
    private var hasConfigured = false
    private weak var sampleHandler: CameraSampleHandler?

    init(sampleHandler: CameraSampleHandler? = nil) {
        self.sampleHandler = sampleHandler
        super.init()
    }

    func start() {
        sessionQueue.async { [weak self] in
            self?.configureSession()
            self?.session.startRunning()
        }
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
        sampleHandler?.handle(sampleBuffer: sampleBuffer)
    }
}
