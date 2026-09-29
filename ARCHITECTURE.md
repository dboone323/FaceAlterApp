# FaceAlterApp Architecture

## Overview

FaceAlterApp is designed as a modular pipeline that processes video input through several stages of vision processing, warping, and rendering. The architecture emphasizes:

- **Separation of Concerns**: Each component has a single, well-defined responsibility
- **Concurrent Processing**: Leverages Swift 6 structured concurrency for smooth UI
- **GPU Acceleration**: Metal compute shaders for performance-critical operations
- **Memory Efficiency**: Careful resource management for sustained operations

## High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                      USER INTERFACE (SwiftUI)                   │
│  ContentView (Main)  │  WarpScreen (Editor)  │  LandmarkOverlay │
└────────────┬──────────────────────────────────────────────┬─────┘
             │                                              │
    ┌────────▼────────────────────────────────────┬─────────▼──────┐
    │           CAMERA INPUT PIPELINE             │   IMAGE INPUT  │
    ├──────────────────────────────────────────────┼────────────────┤
    │  AVCaptureSession                           │   Photo Picker │
    │        │                                     │        │        │
    │        ▼                                     │        ▼        │
    │  CameraModel (Session Management)           │  Vision Request │
    │        │                                     │        │        │
    │        ▼                                     │        ▼        │
    │  CMSampleBuffer (Video Frames)              │  CGImage        │
    └────────┬────────────────────────────────────┴────────┬────────┘
             │                                             │
             ▼                                             ▼
    ┌─────────────────────────────────────────────────────────┐
    │         FACIAL LANDMARK DETECTION (Vision)             │
    │     FaceLandmarkDetector + VNDetectFaceLandmarks       │
    └────────────────┬────────────────────────────┬──────────┘
                     │                            │
         ┌───────────▼──────────┐    ┌──────────▼───────────┐
         │  [CGPoint] landmarks │    │ VNFaceObservation    │
         │  + yaw angle         │    │ (face bounds, etc.)  │
         └───────────┬──────────┘    └──────────┬───────────┘
                     │                          │
                     ▼                          ▼
         ┌──────────────────────────────────────────────┐
         │  ReferencePhotoStore (Yaw-Based Selection)  │
         │  • Stores multi-angle reference photos      │
         │  • Selects best match for live head angle   │
         └────────┬─────────────────────────┬──────────┘
                  │                         │
      ┌───────────▼──────┐    ┌────────────▼──────┐
      │  Selected Photo  │    │ Live Landmarks    │
      │  (CGImage)       │    │ (for warping)     │
      └────────┬─────────┘    └────────┬──────────┘
               │                       │
               ▼                       ▼
    ┌──────────────────────────────────────────────┐
    │      FACE WARPING PIPELINE (GPU)             │
    ├──────────────────────────────────────────────┤
    │  1. TPSWarp.computeCoefficients()            │
    │     • Thin Plate Spline algorithm            │
    │     • Gaussian elimination solver            │
    │     • Outputs: transformation coefficients   │
    │                                              │
    │  2. WarpPipeline.run()                       │
    │     • Metal compute kernel execution         │
    │     • GPU texture operations                 │
    │     • Output: warped CGImage                 │
    └────────┬──────────────────────────┬──────────┘
             │                          │
      ┌──────▼──────┐          ┌───────▼──────┐
      │ Coefficients│          │Warped Image  │
      │ (w, a)      │          │ (CGImage)    │
      └──────┬──────┘          └───────┬──────┘
             │                        │
             └───────────┬────────────┘
                         │
                         ▼
    ┌──────────────────────────────────────────────┐
    │   IMAGE PROCESSING & FILTERING (CoreImage)   │
    ├──────────────────────────────────────────────┤
    │  FilterPipeline.apply()                      │
    │  • Gaussian Blur                             │
    │  • Temperature & Tint adjustment             │
    │  • Color controls (contrast, saturation)     │
    │  • Sepia tone blending                       │
    │  Output: filtered NSImage                    │
    └────────┬─────────────────────────┬──────────┘
             │                         │
             ▼                         ▼
    ┌──────────────────────────────────────────────┐
    │   FACE BLENDING & COMPOSITION (Custom)       │
    ├──────────────────────────────────────────────┤
    │  FaceBlendRenderer.render()                  │
    │  FaceWarpCompositor.composite()              │
    │  • Alpha compositing                         │
    │  • Blend mode selection                      │
    │  • Output: final blended NSImage             │
    └────────┬──────────────────────────┬──────────┘
             │                         │
             ▼                         ▼
    ┌──────────────────────────────────────────────┐
    │          VIDEO RECORDING (AVFoundation)      │
    ├──────────────────────────────────────────────┤
    │  VideoRecorder (actor-based)                 │
    │  • H.264 encoding                            │
    │  • Real-time pixel buffer receiver           │
    │    (macOS 27 AVFoundation API)               │
    │  • Output: MP4 file                          │
    └────────┬──────────────────────────┬──────────┘
             │                         │
             ▼                         ▼
    ┌──────────────────────────────────────────────┐
    │         UI DISPLAY & PREVIEW                 │
    ├──────────────────────────────────────────────┤
    │  WarpScreen displays:                        │
    │  • Blended image                             │
    │  • Landmark overlay                          │
    │  • Recording indicator                       │
    │  • Control panel                             │
    └──────────────────────────────────────────────┘
```

## Data Flow Model

### Main Loop (ContentView → WarpScreen)

```
1. Camera Input
   CMSampleBuffer → FaceLandmarkDetector
   
2. Landmark Detection
   → Detected landmarks [CGPoint]
   → Face observation (bounds, orientation, yaw)
   
3. Reference Selection
   → User captures reference photos
   → ReferencePhotoStore caches them
   → Yaw calculation selects best match
   
4. Warp Processing
   → TPSWarp computes transformation matrix
   → WarpPipeline runs GPU kernel
   → Output: warped CGImage
   
5. Filtering & Blending
   → FilterPipeline applies selected filter
   → FaceBlendRenderer composites layers
   → Output: final NSImage
   
6. Display & Recording
   → NSImage → Display in WarpScreen
   → Optional: VideoRecorder → MP4 file
```

## Component Deep Dive

### 1. **FaceLandmarkDetector** (`@MainActor` class)

**Responsibility**: Detect facial landmarks in video frames

**Key Methods**:
- `detect(sampleBuffer:)` - Process video frame, extract landmarks
- `takeReferencePhoto()` - Capture current frame as reference

**Concurrency Model**:
```swift
@MainActor          // UI updates on main thread
final class FaceLandmarkDetector {
    nonisolated func detect()  // Can run on any thread
    // Uses Sendable wrappers to cross actor boundaries
}
```

**Thread Flow**:
```
Main Thread: detect() called
    ↓
Vision Queue (nonisolated): VNDetectFaceLandmarksRequest
    ↓
Main Thread: Update @Published properties
```

### 2. **CameraModel** (NSObject, ObservableObject)

**Responsibility**: Manage AVCaptureSession and video input

**Key Components**:
- `session: AVCaptureSession` - Core capture session
- `sessionQueue: DispatchQueue` - Serial queue for session operations
- `AVCaptureVideoDataOutput` - Receives video frames
- Delegate: `AVCaptureVideoDataOutputSampleBufferDelegate`

**Setup Flow**:
```
start()
  ├─ configureSession() [on sessionQueue]
  │   ├─ Request video input device
  │   ├─ Create AVCaptureVideoDataOutput
  │   ├─ Set pixel format to 32BGRA
  │   └─ Start running
  └─ Delivers CMSampleBuffer to landmarkDetector
```

### 3. **ReferencePhotoStore** (`@MainActor` class)

**Responsibility**: Store and manage reference photos at different angles

**Data Structure**:
```swift
struct ReferenceAngle {
    let image: NSImage          // The photo
    let faceRect: CGRect        // Face bounds
    let landmarks: [CGPoint]    // Detected landmarks
    let yaw: Float              // Head rotation angle
}
```

**Selection Algorithm**:
```swift
updateActiveReference(forLiveYaw:)
  ├─ For each reference photo
  │   └─ Calculate |reference.yaw - liveYaw|
  └─ Select reference with minimum difference
```

**Yaw Calculation** (from face observation):
```swift
calculateYaw(observation:) -> Float
  ├─ Extract: medianLine, leftEye, rightEye
  ├─ Calculate: dxLeft, dxRight
  └─ Return: (dxLeft - dxRight) / (dxLeft + dxRight)
```

### 4. **TPSWarp** (Thin Plate Spline)

**Responsibility**: Compute transformation coefficients for face warping

**Algorithm Overview**:
```
TPS Math:
  Given: source points S, destination points D
  Find: coefficients w, a such that:
    f(x) = Σ(w_i * U(|x - c_i|)) + a₀ + a₁x + a₂y
  Where: U(r) = r² ln(r)  (RBF basis function)

Solution Method:
  1. Build augmented matrix L from all points
  2. Construct vectors b from source coordinates
  3. Solve L * coefficients = b using Gaussian elimination
```

**Key Functions**:
```swift
computeCoefficients(from:to:) throws → TPSCoefficients
  ├─ Build K matrix (control point interactions)
  ├─ Build P matrix (polynomial terms)
  ├─ Solve via Gaussian elimination
  └─ Return: w (RBF weights), a (polynomial terms)

solveLinearSystem(matrix:vector:) → [Double]
  ├─ Partial pivoting
  ├─ Forward elimination
  └─ Back substitution
```

**Stability**: epsilon = 1e-9 for singular matrix detection

### 5. **WarpPipeline** (GPU Processing)

**Responsibility**: Execute TPS warp on GPU using Metal compute shaders

**Metal Kernel** (pseudo-code):
```metal
kernel tps_warp_kernel(
    in: reference texture,
    out: warped texture,
    control_points: device buffer,
    coefficients: device buffer
) {
    for each output pixel (x, y):
        1. Calculate TPS transformation
        2. Map to source coordinate
        3. Sample reference texture
        4. Write to output
}
```

**GPU Flow**:
```
1. Convert CGImage → MTLTexture (RGBA8Unorm)
2. Create output texture (destination size)
3. Create compute pipeline from Metal library
4. Set buffer bindings (control points, coefficients)
5. Dispatch threads (one per output pixel)
6. Wait for completion
7. Read back MTLTexture → CGImage
```

**Performance**: ~50-100ms for 640×480 image

### 6. **FilterPipeline** (Image Filtering)

**Responsibility**: Apply CIImage-based filters

**Available Filters**:
| Filter | Effect | Parameters |
|--------|--------|------------|
| None | No-op | — |
| Blur | Gaussian blur | radius = 6 |
| Warmth | Color temperature | shift toward warm |
| Cool | Color temperature | shift toward cool |
| Contrast | Tonal adjustment | contrast = 1.25 |
| Fade | Vintage effect | sepia + desaturation |

**Implementation**:
```swift
FilterPipeline.apply(filter:to:) -> NSImage?
  ├─ Convert NSImage → CIImage
  ├─ Apply selected filter chain
  ├─ Use CIContext for rendering
  └─ Convert back to NSImage
```

### 7. **FaceBlendRenderer** & **FaceWarpCompositor**

**Responsibility**: Composite warped face onto background

**Blending Settings**:
```swift
struct FaceBlendSettings {
    var blendMode: CGBlendMode          // Multiply, Screen, Overlay, etc.
    var opacity: Double                 // 0.0 - 1.0
    var offsetX, offsetY: Double        // Position adjustment
    var scaleX, scaleY: Double          // Size adjustment
}
```

**Composition Algorithm**:
```
1. Get warped face image
2. Apply blend settings transform
3. Create background from original/camera
4. Composite using selected blend mode
5. Output final image
```

### 8. **VideoRecorder** (Actor)

**Responsibility**: Encode video in H.264 MP4 format (real-time)

**Architecture** (macOS 27 AVFoundation API):
```swift
public actor VideoRecorder {
    private var assetWriter: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var pixelBufferReceiver: AVAssetWriterInput.PixelBufferReceiver?
}
```

**Recording Flow**:
```
start(outputURL, size)
  ├─ Create AVAssetWriter
  ├─ Add H.264 video input
  ├─ Vend the receiver via writer.inputPixelBufferReceiver(for:pixelBufferAttributes:)
  └─ try writer.start(); start session at .zero

append(image:time:) (async)
  ├─ Create CVPixelBuffer from CGImage (fixed output size)
  └─ await receiver.append(_:with:) — async backpressure replaces the
     isReadyForMoreMediaData poll

stop()
  ├─ pixelBufferReceiver?.finish()
  └─ await writer.finishWriting(); finalize MP4 file
```

## Concurrency Model

FaceAlterApp uses Swift 6 structured concurrency throughout:

### Actor Isolation
```
@MainActor:
  • FaceLandmarkDetector
  • ReferencePhotoStore
  • WarpScreen state
  • UI updates

public actor:
  • VideoRecorder

nonisolated:
  • Vision processing
  • TPSWarp computation
  • WarpPipeline GPU ops
```

### Data Crossing Boundaries
```swift
// Safe crossing via Sendable wrappers
struct SendableFaceObservation: @unchecked Sendable {
    let observation: VNFaceObservation
}

// Task bridges actor boundaries
Task { @MainActor in
    self.landmarkPoints = points
}
```

## Performance Considerations

### Bottlenecks & Solutions

| Stage | Duration | Bottleneck | Solution |
|-------|----------|-----------|----------|
| Landmark Detection | ~30ms | CPU/Vision | Use serial queue, don't block UI |
| TPS Computation | ~10ms | Math | Gaussian elimination O(n³) |
| GPU Warp | ~30-50ms | Memory bandwidth | Texture caching, batch ops |
| Filtering | ~10-20ms | CIContext | Reuse context, chain filters |
| UI Update | <1ms | SwiftUI | @MainActor, @Published |

### Memory Profile
- Reference photos: ~500KB each (typically 5-10)
- Live video buffers: ~2-3MB
- GPU textures: Image size dependent
- Total: ~100-150MB typical

## Error Handling Strategy

### Current Gaps (To Be Fixed in Phase 2)
```swift
// Silent failures - should show user alerts
if !hasConfigured { return }
guard let device = AVCaptureDevice.default(...) else { return }
// No error feedback to user!
```

### Recommended Pattern (Phase 2)
```swift
do {
    try configureCamera()
} catch {
    // Show alert: "Camera unavailable: \(error.localizedDescription)"
}
```

## Future Extensions

### Possible Enhancements
1. **iOS Support**: Adapt UI for iPad/iPhone
2. **ML Model Integration**: Custom face detection model
3. **Real-time Streaming**: Network output
4. **Batch Processing**: Process multiple images
5. **Plugin Architecture**: Custom filters/effects
6. **Export Formats**: WebP, HEIC, animated GIF

---

**Version**: 1.0  
**Last Updated**: September 2026  
**Status**: Active Development
