# FaceAlterApp Testing & Quality Assurance Guide

## Overview

FaceAlterApp ships with two dedicated Xcode test targets and test plans targeting macOS 27 / Swift 6.4:
- **`FaceAlterAppTests`** (`FaceAlterApp-UnitTests.xctestplan`): **193 real functional unit and integration tests** across 25 test files (0 mocks, 0 stubs). Achieves **88.63%** line coverage on `FaceAlterApp.app` from unit tests alone (above the `88.0%` `COVERAGE_MIN` gate).
- **`FaceAlterAppUITests`** (`FaceAlterApp-UITests.xctestplan`): **20 end-to-end XCUITest tests** across 3 UI test suites verifying main camera controls, preset selection, 3D viewer navigation, before/after split comparison, overlay toggles, and live warp telemetry.

**Total Test Count**: **213 tests** (193 unit tests + 20 UI tests).

---

## Running Tests

### Via `Makefile` (Recommended)

```bash
# Run SwiftLint static analysis (0 warnings, 0 errors)
make lint

# Build the app in Debug configuration
make build

# Run the unit test plan (193 tests, FACEALTER_TEST_MODE=1)
make test-deep

# Run the UI test plan (20 XCUITest cases, FACEALTER_UI_TEST=1)
make test-ui

# Run ThreadSanitizer concurrency stress tests
make stress-test

# Run full suite (unit + UI) and enforce >= 88.0% line coverage gate
make test
make coverage
```

### Via `xcodebuild` Directly

```bash
# Unit test plan
xcodebuild test \
  -project FaceAlterApp.xcodeproj \
  -scheme FaceAlterApp \
  -testPlan FaceAlterApp-UnitTests \
  -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData \
  -resultBundlePath build/FaceAlterApp-UnitTests.xcresult

# Single test suite
xcodebuild test \
  -scheme FaceAlterApp \
  -destination 'platform=macOS' \
  -only-testing:FaceAlterAppTests/TPSWarpTests

# Inspect line coverage
xcrun xccov view --report build/FaceAlterApp-UnitTests.xcresult
```

---

## Test Structure

```text
FaceAlterAppTests/
├── AppLoggerTests.swift               # OSLog subsystem & logging categories (3 tests)
├── CameraModelTests.swift             # AVCaptureSession lifecycle & readiness (7 tests)
├── EmpiricalOrientationTests.swift    # Empirical face orientation verification (5 tests)
├── EndToEndRenderTests.swift          # Full pipeline pixel & alignment validation (5 tests)
├── Face3DViewerScreenTests.swift      # 3D mesh viewer & glTF export/import (3 tests)
├── FaceBlendRendererTests.swift       # CoreImage blend modes, masks & color (12 tests)
├── FaceLandmarkDetectorTests.swift    # Vision landmarks, EMA & mouth detection (17 tests)
├── FacePresetTests.swift              # Presets, 68-pt morphs & AR features (8 tests)
├── FaceTrackingSessionTests.swift     # VNTrackObjectRequest tracking lifecycle (4 tests)
├── FaceWarpCompositorTests.swift      # Full-frame 3D/TPS composition & fades (8 tests)
├── FilterPipelineTests.swift          # CoreImage filters & RAW9 tone mapping (10 tests)
├── HeadPoseEstimatorTests.swift       # Yaw/pitch/roll estimation from Vision (8 tests)
├── OrientationTests.swift             # Coordinate system & upright transforms (3 tests)
├── Perspective3DTests.swift           # Face3DModel, Face3DFitter & mesh render (9 tests)
├── PerspectiveEvidenceTests.swift     # SH relighting, SSS shading & glTF proof (11 tests)
├── RAW9ProcessorTests.swift           # CIRAWFilter v9 decode & RAW9 tone map (7 tests)
├── RealityKitOverlayTests.swift       # RealityView 3D mesh & reactive updates (7 tests)
├── ReferencePhotoStoreTests.swift     # Reference caching & yaw-based matching (11 tests)
├── ScreenRenderTests.swift            # ContentView & WarpScreen hosting paths (11 tests)
├── TPSWarpTests.swift                 # Thin Plate Spline solver & evaluation (14 tests)
├── TestFactory.swift                  # Real CGImage/CMSampleBuffer builders
├── VideoRecorderTests.swift           # H.264 MP4 recording actor verification (6 tests)
├── ViewComponentTests.swift           # BeforeAfterSplitView, Carousel & overlays (12 tests)
├── WarpPipelineTests.swift            # Metal compute shader TPS execution (9 tests)
├── WarpScreenComponentTests.swift     # WarpScreen state & blend mode sweeps (4 tests)
├── test_face.jpg                      # Real frontal face fixture
└── test_face_expressive.jpg           # Real expressive face fixture

FaceAlterAppUITests/
├── ContentViewUITests.swift           # Main screen controls & navigation (7 tests)
├── Face3DViewerUITests.swift          # 3D viewer screen & export controls (2 tests)
├── WarpScreenUITests.swift            # Warp editor, split slider & presets (11 tests)
└── UITestActivityHelper.swift         # Accessibility & attachment helpers
```

---

## Module Coverage Summary (Unit Test Plan)

| Module | File | Line Coverage |
|--------|------|---------------|
| **3D Pose Fitter** | `Face3DFitter.swift` | 100.00% |
| **Spherical Harmonics Relighting** | `FaceRelighting.swift` | 100.00% |
| **RealityKit 3D Mesh Overlay** | `RealityKitOverlay.swift` | 100.00% |
| **Procedural AR Accessories** | `ARFeatureRenderer.swift` | 100.00% |
| **Head Pose Estimator** | `HeadPoseEstimator.swift` | 100.00% |
| **2.5D Pose Transformer** | `PoseTransformer.swift` | 100.00% |
| **Face Preset Archetypes** | `FacePreset.swift` | 100.00% |
| **Landmark Overlay View** | `Views/LandmarkOverlay.swift` | 100.00% |
| **Camera Preview View** | `Views/CameraView.swift` | 100.00% |
| **Sendable Wrappers** | `SendableFaceObservation.swift` | 100.00% |
| **Preset Morph Engine** | `PresetMorphEngine.swift` | 99.73% |
| **Perspective 3D Mesh Renderer** | `PerspectiveMeshRenderer.swift` | 99.53% |
| **Thin Plate Spline Solver** | `TPSWarp.swift` | 99.24% |
| **Filter Pipeline & RAW9** | `FilterPipeline.swift` | 98.15% |
| **Preset Carousel View** | `Views/PresetCarouselView.swift` | 98.13% |
| **Before/After Split View** | `Views/BeforeAfterSplitView.swift` | 96.85% |
| **3D Parametric Face Model & glTF** | `Face3DModel.swift` | 95.70% |
| **App Entry & Logger** | `FaceAlterAppApp.swift` | 93.10% |
| **Warp Execution Telemetry** | `WarpExecutionTelemetry.swift` | 91.30% |
| **H.264 Video Recorder** | `VideoRecorder.swift` | 90.64% |
| **Face Warp Compositor** | `FaceWarpCompositor.swift` | 90.35% |
| **Reference Photo Store** | `ReferencePhotoStore.swift` | 87.34% |
| **CoreImage Face Blend Renderer** | `FaceBlendRenderer.swift` | 87.01% |
| **Metal TPS Warp Pipeline** | `WarpPipeline.swift` | 86.27% |
| **Vision Face Tracking Session** | `FaceTrackingSession.swift` | 86.25% |
| **Face Landmark Detector** | `FaceLandmarkDetector.swift` | 85.04% |
| **Preset Canonical Store** | `PresetStore.swift` | 85.00% |
| **Main Camera Screen** | `ContentView.swift` | 82.44% |
| **Warp Editor Screen** | `WarpScreen.swift` | 81.13% |
| **3D Face Viewer Screen** | `Views/Face3DViewerScreen.swift` | 78.23% |
| **Camera Capture Session** | `CameraModel.swift` | 73.94% |
| **CoreImage RAW9 Processor** | `RAW9Processor.swift` | 73.40% |
| **Overall App Target (`FaceAlterApp.app`)** | **32 files** | **88.63% (7429/8382)** |

---

## Camera Gating in Automated Tests

To prevent physical webcam contention during unit tests and stop live camera frames from racing against seeded `-testPhoto` fixtures during UI tests, `ContentView.task` skips `cameraModel.start()` when any of the following are active:
- `FACEALTER_TEST_MODE=1` (enabled in `FaceAlterApp-UnitTests.xctestplan`)
- `FACEALTER_UI_TEST=1` (enabled in `FaceAlterApp-UITests.xctestplan`)
- `UserDefaults.standard.string(forKey: "testPhoto") != nil`
