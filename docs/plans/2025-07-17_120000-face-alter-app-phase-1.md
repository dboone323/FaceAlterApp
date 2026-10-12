# Face Alteration + Live Video Overlay App — Phase 1 Implementation Plan

> **For Hermes:** Use subagent-driven-development skill to implement this plan task-by-task.

**Goal:** Build a minimal macOS app skeleton that opens the camera, applies Vision face landmark detection, and renders detected landmarks on screen to confirm tracking stability.

**Architecture:** SwiftUI + AVFoundation + Vision, macOS-native, single-window app with live camera preview and landmark overlay.

**Tech Stack:** Swift 6, macOS 26+, SwiftUI, AVFoundation, Vision framework, Core Image (for future overlay rendering).

---

## Project Structure

```
FaceAlterApp/
├── .hermes/
│   └── plans/
│       └── 2025-07-17_120000-face-alter-app-phase-1.md
├── FaceAlterApp/
│   ├── FaceAlterAppApp.swift
│   ├── Info.plist
│   ├── ContentView.swift
│   └── Views/
│       ├── CameraView.swift
│       └── LandmarkOverlay.swift
├── Package.swift  (if going SPM-only)
└── README.md
```

---

### Task 1: Verify swift toolchain / create folder
Create project folder and confirm `swift` is available and on the expected path for macOS 26 development.

**Files:**
- Create: `FaceAlterApp/FaceAlterAppApp.swift`
- Create: `FaceAlterApp/Info.plist`
- Create: `FaceAlterApp/ContentView.swift`

**Step 1: Write project structure**

Create the project skeleton with a SwiftUI app entry point and a placeholder main view.

**Files to create:**
1. `FaceAlterApp/FaceAlterAppApp.swift`
2. `FaceAlterApp/ContentView.swift`
3. `FaceAlterApp/Info.plist`
4. `FaceAlterApp.xcodeproj` (if aiming for Xcode), or `Package.swift` (if aiming for SPM + SwiftPM manifest-only)

**Step 2: Verify project compiles**

Run:
```
cd /Users/danielstevens/Developer/FaceAlterApp
swift package init --type executable
```
Then edit `Package.swift` to set platforms and build settings. If using Xcode project, open `swift package generate-xcodeproj` or create project manually.

**Step 3: Build**

Run:
```
swift build
```
Expected: SUCCESS

**Step 4: Run**

Run:
```
swift run
```
Expected: Empty window opens with the placeholder view.

**Step 5: Commit**

```
git add .
git commit -m "chore: create FaceAlterApp milestone 1 scaffold"
```

---

### Task 2: Integrate AVCaptureSession + SwiftUI camera preview

**Objective:** Replace the placeholder view with a live webcam preview inside a SwiftUI view.

**Files:**
- Create: `FaceAlterApp/Views/CameraView.swift`

**Step 1: Write failing conceptual test (skipped for UI, validate visually)**

**Step 2: Build the CameraView**

```swift
import SwiftUI
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

struct CameraView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.session = session
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        // no-op
    }
}

class PreviewView: UIView {
    var session: AVCaptureSession? {
        didSet {
            guard let previewLayer = layer as? AVCaptureVideoPreviewLayer else { return }
            previewLayer.session = session
            previewLayer.videoGravity = .resizeAspectFill
        }
    }

    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
}
```

**Step 3: Wire preview into ContentView**

```swift
struct ContentView: View {
    @StateObject private var camera = CameraModel()

    var body: some View {
        CameraView(session: camera.session)
            .edgesIgnoringSafeArea(.all)
    }
}
```

**Step 4: Build and run**

```
swift build
swift run
```
Expected: Live camera preview appears.

**Step 5: Commit**

```
git add FaceAlterApp/Views/CameraView.swift FaceAlterApp/ContentView.swift
git commit -m "feat: add live camera preview"
```

---

### Task 3: Add camera setup and permission handling

**Objective:** Configure AVCaptureSession with video input, handle AVCaptureDevice permissions gracefully.

**Files:**
- Create: `FaceAlterApp/CameraModel.swift`

**Step 1: Write CameraModel**

```swift
import Foundation
import AVFoundation
import Combine

@MainActor
final class CameraModel: ObservableObject {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "camera.session.queue")
    private var hasConfigured = false

    func start() async {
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

        guard let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera,
                                                         for: .video,
                                                         position: .front),
              let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
              session.canAddInput(videoInput) else {
            return
        }

        session.addInput(videoInput)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "camera.sample.queue"))

        if session.canAddOutput(output) {
            session.addOutput(output)
        }

        session.commitConfiguration()
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // Phase 2 hook: feed frames to Vision landmarks here
    }
}
```

**Step 2: Build and run**

```
swift build
swift run
```
Expected: Camera permission prompt appears; after granting, live feed shows.

**Step 3: Commit**

```
git add FaceAlterApp/CameraModel.swift
git commit -m "feat: add camera model with permission handling"
```

---

### Task 4: Detect face landmarks with Vision per frame

**Objective:** Run VNDetectFaceLandmarks2DRequest on every captured frame and publish landmark results.

**Files:**
- Modify: `FaceAlterApp/CameraModel.swift`
- Create: `FaceAlterApp/FaceLandmarkDetector.swift`

**Step 1: Write FaceLandmarkDetector**

```swift
import Foundation
import Vision
import CoreImage

@MainActor
final class FaceLandmarkDetector: ObservableObject {
    @Published var landmarkCount: Int = 0

    private let ciContext = CIContext()
    private let queue = DispatchQueue(label: "vision.queue")

    func detect(in sampleBuffer: CMSampleBuffer) async {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let request = VNDetectFaceLandmarks2DRequest { [weak self] request, error in
            guard let results = request.results as? [VNFaceObservation],
                  let face = results.first else { return }

            Task { @MainActor in
                self?.landmarkCount = face.landmarks?.allPoints?.pointCount ?? 0
            }
        }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])

        queue.async {
            try? handler.perform([request])
        }
    }
}
```

**Step 2: Wire detector into CameraModel**

```swift
// In CameraModel, inject FaceLandmarkDetector and call detect(in:) from captureOutput.
```

**Step 3: Build and run**

```
swift build
swift run
```
Expected: `landmarkCount` updates once a face is detected. Use a debug overlay to confirm.

**Step 4: Commit**

```
git add FaceAlterApp/FaceLandmarkDetector.swift FaceAlterApp/CameraModel.swift
git commit -m "feat: add Vision face landmark detection"
```

---

### Task 5: Render landmark overlay on camera preview

**Objective:** Draw the detected face landmarks on top of the camera preview so we can visually verify tracking stability.

**Files:**
- Create: `FaceAlterApp/Views/LandmarkOverlay.swift`

**Step 1: Write LandmarkOverlay SwiftUI view**

```swift
import SwiftUI

struct LandmarkOverlay: View {
    let landmarks: [CGPoint]?

    var body: some View {
        GeometryReader { proxy in
            if let points = landmarks {
                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    for point in points.dropFirst() {
                        path.addLine(to: point)
                    }
                }
                .stroke(Color.red, lineWidth: 1)
                .clipShape(Rectangle()) // TBD
            }
        }
    }
}
```

**Step 2: Show overlay on top of CameraView**

```swift
// In ContentView, use a ZStack (CameraView + LandmarkOverlay) and feed landmark points.
```

**Step 3: Build and run**

```
swift build
swift run
```
Expected: Red landmark dots/lines track the face in real time.

**Step 4: Commit**

```
git add FaceAlterApp/Views/LandmarkOverlay.swift FaceAlterApp/ContentView.swift
git commit -m "feat: render landmark overlay on preview"
```

---

## Verification / acceptance

- App launches and requests camera permission.
- After granting, live camera preview appears.
- Face landmarks are detected and redrawn on top of the preview.
- Tracking is reasonably stable to mild head motion.

## Risks / open questions

- macOS 26 AppKit/SwiftUI capture lifecycle quirks may require `NSApplicationDelegateAdaptor` if not using SwiftUI App lifecycle properly.
- Vision landmarks are sparse compared to MediaPipe (68 points), but sufficient for milestone 1.
- Performance: if frame callback is slow, drop to lower resolution input in `captureOutput(_:didOutput:from:)`.

## Files likely to change

- `FaceAlterApp/FaceAlterAppApp.swift`
- `FaceAlterApp/ContentView.swift`
- `FaceAlterApp/CameraModel.swift`
- `FaceAlterApp/FaceLandmarkDetector.swift`
- `FaceAlterApp/Views/CameraView.swift`
- `FaceAlterApp/Views/LandmarkOverlay.swift`
- `FaceAlterApp/Info.plist`
- `Package.swift`

---

## Antigravity Concurrency & Platform Recommendations

### Swift 6 Concurrency & Sendability
To comply with Swift 6 strict concurrency checks:
- **Default Initializers**: Avoid using instance properties wrapped in `@StateObject` (e.g. `referencePhotoStore`) inside the inline initializer of other `@StateObject` variables. Instead, initialize them using parameterless initializers and assign references in the `.task` or `.onAppear` modifier.
- **Avoid Actor Crossings for Non-Sendables**: Ensure that camera delegate callbacks (like `captureOutput`) invoke `nonisolated` synchronous detection routines rather than dispatching non-Sendable types (`CMSampleBuffer`, `VNFaceObservation`) across actor boundaries.
- **Unchecked Sendable Wrappers**: Wrap `CMSampleBuffer` and `VNFaceObservation` in `@unchecked Sendable` wrapper structures (e.g., `SendableSampleBuffer`, `SendableFaceObservation`) for cases where they must be sent to the `@MainActor` context safely.

### Platform Adaptations
- **AppKit over UIKit**: Since the target platform is macOS, use `NSViewRepresentable` and `NSView` instead of `UIViewRepresentable` and `UIView` for SwiftUI/AppKit bridging.
- **Canvas Rendering**: Use SwiftUI's `Canvas` API rather than raw custom `Path` shapes inside SwiftUI stacks for high-performance real-time overlay drawing.

### Next Phases Implementation (Phase 2 to 4)
- **Thin Plate Spline Warping on GPU**: Move the CPU-bound TPS math (currently returning parameters in `TPSWarp`) onto the GPU. Implement a custom Metal kernel (MSL shader) or use `MPSImageWarp` inside `WarpPipeline` to deform the reference face coordinates in real time.
- **Real-Time Color Correction**: Implement a color transfer algorithm (e.g. matching channel mean/variance) to seamlessly adapt the reference image to changes in ambient room lighting. This can be implemented in a Core Image filter pipeline or a Metal compute shader inside `FaceWarpCompositor`.
