# FaceAlterApp

A macOS 27 application written in Swift 6.4 for real-time facial landmark detection, 3D perspective face fitting, spherical-harmonics relighting, procedural AR presets, and GPU-accelerated Thin Plate Spline (TPS) face warping.

## Features

### Core Capabilities (Phases 1–6)
- **Real-Time Face Detection & Tracking**: Live facial landmark detection (`VNDetectFaceLandmarksRequest`), person segmentation (`VNGeneratePersonSegmentationRequest`), and object tracking (`FaceTrackingSession` / `VNTrackObjectRequest`).
- **3D Perspective Face Fitting & Rendering**: Levenberg–Marquardt 6-DoF pose estimation (`Face3DFitter`), parametric 3D face mesh with expression morphing and skin subsurface-scattering shading (`Face3DModel`), software depth-buffered perspective rasterizer (`PerspectiveMeshRenderer`), and lossless glTF 2.0 export/import (`FaceModelExporter`).
- **Interactive 3D Model Viewer & RealityKit Overlay**: SceneKit-based rotatable 3D face viewer (`Face3DViewerScreen`) and reactive `RealityView` 3D landmark mesh overlay (`RealityKitOverlay`).
- **Spherical-Harmonics (SH) Scene Relighting**: First-order SH irradiance estimation (`dc`, `gx`, `gy`, `meanColor`) and directional lighting transfer (`FaceRelighting`) to match reference face lighting to the live room.
- **GPU-Accelerated TPS Warping**: Metal compute shader pipeline (`WarpPipeline` & `TPSWarp`) for real-time Thin Plate Spline mesh deformation.
- **Face Presets & Procedural AR Accessories**: Six built-in archetypes (`None`, `Male`, `Female`, `Alien`, `Dog`, `Cat`) combining canonical portrait synthesis (`PresetStore`), 68-point landmark deformation (`PresetMorphEngine`), and procedural AR overlays (`ARFeatureRenderer`).
- **Before / After Split Comparison**: Interactive draggable and VoiceOver-adjustable comparison divider (`BeforeAfterSplitView`).
- **Core Image Filter Pipeline & RAW 9 Support**: Live and post-warp color grading (`FilterPipeline`) plus Apple `CIRAWFilter` version-9 decoding and RAW9 tone-mapping/sharpening (`RAW9Processor`) for `.dng`/`.raw` photos.
- **H.264 Video Recording**: Actor-isolated MP4 video recording (`VideoRecorder`) for both live camera and warped streams.

## Requirements

- **macOS**: 27.0 or later
- **Xcode**: 27 or later (Swift 6.4, strict concurrency enabled)
- **Hardware**: Apple Silicon Mac (camera optional for photo/preset workflows and automated tests)

## Building & Running

### Command Line (`Makefile`)

```bash
# Run SwiftLint static analysis
make lint

# Format Swift sources
make format

# Build Debug configuration
make build

# Run Unit Test Plan (185 unit tests, 88.63% app line coverage)
make test-deep

# Run UI Test Plan (20 XCUITest cases)
make test-ui

# Run ThreadSanitizer concurrency stress tests
make stress-test

# Run full CI pipeline (lint + build + test + 88.0% coverage gate)
make ci
```

### Xcode

1. Open `FaceAlterApp.xcodeproj` in Xcode 27.
2. Select the `FaceAlterApp` scheme (`My Mac`).
3. Press `Cmd + R` to build and run, or `Cmd + U` to run tests.

## Architecture

```text
FaceAlterApp/
├── Core Vision, Tracking & Pose
│   ├── FaceLandmarkDetector.swift      # Vision landmarks, EMA smoothing & person segmentation
│   ├── FaceTrackingSession.swift       # VNSequenceRequestHandler / VNTrackObjectRequest
│   ├── HeadPoseEstimator.swift         # Yaw, pitch & roll estimation from 2D landmarks
│   ├── PoseTransformer.swift           # Weak-perspective 2.5D landmark rotation
│   └── SendableFaceObservation.swift   # Swift 6 strict-concurrency Sendable wrappers
├── 3D Face Reconstruction & Realism
│   ├── Face3DModel.swift               # Parametric 3D mesh, expression morphs, SSS & glTF 2.0
│   ├── Face3DFitter.swift              # Levenberg-Marquardt 6-DoF pose solver
│   ├── PerspectiveMeshRenderer.swift   # Perspective-correct triangle rasterizer & texture cache
│   ├── FaceRelighting.swift            # Spherical Harmonics (DC + gx/gy gradient) relighting
│   └── RealityKitOverlay.swift         # Reactive RealityView 3D landmark mesh overlay
├── GPU Warp, Blend & Filters
│   ├── TPSWarp.swift                   # Thin Plate Spline radial basis solver
│   ├── WarpPipeline.swift              # Metal compute kernel execution
│   ├── FaceWarpCompositor.swift        # Full-frame 3D/TPS composition & telemetry
│   ├── FaceBlendRenderer.swift         # Feathered masks, lip cutouts & CoreImage blend modes
│   ├── FilterPipeline.swift            # CoreImage filters & RAW9 tone-mapping integration
│   └── RAW9Processor.swift             # CIRAWFilter decoderVersion .version9 & tone mapping
├── Presets & Procedural AR
│   ├── FacePreset.swift                # Preset archetypes (Custom, Male, Female, Alien, Dog, Cat)
│   ├── PresetStore.swift               # Canonical face portrait synthesis & caching
│   ├── PresetMorphEngine.swift         # 68-point & fallback landmark archetype deformations
│   └── ARFeatureRenderer.swift         # Procedural ears, snout, tongue, whiskers & alien eyes
├── Input, Output & Telemetry
│   ├── CameraModel.swift               # AVCaptureSession & readiness KVO
│   ├── ReferencePhotoStore.swift       # Multi-yaw reference cache & preset state
│   ├── VideoRecorder.swift             # Actor-isolated H.264 MP4 asset writer
│   ├── WarpExecutionTelemetry.swift    # Deterministic render metrics & HUD badge
│   └── AccessibilityIdentifiers.swift  # Shared UIElementID constants for UI & XCUITest
└── UI & Views
    ├── FaceAlterAppApp.swift           # App entry point & centralized AppLogger
    ├── ContentView.swift               # Main camera view, reference strip & RAW photo loader
    ├── WarpScreen.swift                # Warp editor, blend settings HUD & split toggle
    └── Views/
        ├── CameraView.swift            # AVCaptureVideoPreviewLayer NSViewRepresentable
        ├── LandmarkOverlay.swift       # Region-aware SwiftUI Canvas landmark overlay
        ├── Face3DViewerScreen.swift    # Interactive SceneKit 3D viewer & glTF export
        ├── BeforeAfterSplitView.swift  # Draggable & VoiceOver-adjustable split comparison
        └── PresetCarouselView.swift    # Horizontal preset selector carousel
```

## Testing & Verification

See [TESTING.md](TESTING.md) for full details on the **205 automated tests** (**185 unit tests** in `FaceAlterAppTests` + **20 UI tests** in `FaceAlterAppUITests`) and coverage reporting (**88.63%** unit-only line coverage).

---

**Last Updated**: October 2026
**Status**: Production-Ready (macOS 27 / Swift 6.4)
