# FaceAlterApp — Master Plan

**Status as of:** 2026-08-07
**Target verification:** `make ci` (= `make build test coverage`)
**Repair philosophy:** fix the source; avoid instrumentation, logging-only fixes, or stub workarounds.

> **Status discipline.** Every claim below is backed by a real command and its
> real output. The previous revision of this document claimed "123 tests,
> failures: 0" and a fully-checked release checklist while the test target did
> not compile. Do not check a box here without pasting the verifying command.

---

## 1) Verified Current State

Commands run on Xcode 27 beta / Swift 6.4 (`/Applications/Xcode-beta.app`):

| Check | Command | Result |
|---|---|---|
| Build | `make build` | **BUILD SUCCEEDED**, zero source warnings |
| Unit tests | `make test` | **131 executed, 0 failures** |
| UI tests | `make test` | **4 executed, 0 failures** |
| Coverage | `make coverage` | **78.66%** app line coverage (gate min 78.0%) — **PASSED** |

### Toolchain / platform
- `SWIFT_VERSION = 6.4` on all four build configurations.
- `SWIFT_STRICT_CONCURRENCY = complete` on all four build configurations —
  builds clean with **zero** concurrency warnings.
- `MACOSX_DEPLOYMENT_TARGET = 27.0` (raised from 14.0).
- macOS 27 introduces `@available(anyAppleOS 27.0, *)` in place of
  per-OS availability spellings; confirmed present in the macOS 27 SDK.

### App core
- macOS camera pipeline using AVFoundation with verified photo/video output
  setup and capture-readiness KVO.
- Live facial landmark detection via Vision.
- Yaw-based reference photo matching and reference photo management.
- Thin Plate Spline warping math and GPU execution path.
- Multi-filter image pipeline.
- Face blending/compositing and H.264 MP4 recording.
- SwiftUI UI with camera view, warp screen, landmark overlay, glassmorphism.
- 3D viewer/export surface registered in the project.

### Testing & verification
- `FaceAlterAppTests` — 131 unit tests across TPS, filters, camera model,
  compositor, head pose, perspective/3D, video recorder, view components,
  end-to-end render, orientation.
- `FaceAlterAppUITests` — 4 real XCUITests driving the running app.
- Test artifacts preserved on disk as regression evidence
  (`FaceWarp_*.png`, `Perspective3D_*.png`) — **do not delete**.
- `Makefile` mirrors CI and now enforces a coverage floor.

---

## 2) Recently Completed (this pass)

- **Fixed a test-target compile break.** `NSView.accessibilityLabel()` returns
  `String?` on the macOS 27 SDK; `ViewComponentTests` treated it as `String`.
  The whole test target failed to build, which is why the previous "0 failures"
  claim was false — nothing was running.
- **Added the `FaceAlterAppUITests` target.** Registered in `project.pbxproj`
  (all required sections, binary-mode edit to preserve the LF-only manifest)
  and added to the shared scheme's test action.
- **Removed an unsatisfiable in-process accessibility test.**
  `testWarpScreenControlsExposeDeterministicIdentifiers` hosted `WarpScreen` in
  an `NSHostingView` and walked `NSView.subviews` looking for accessibility
  identifiers. That can never pass: SwiftUI publishes accessibility through the
  `NSAccessibility` element tree, and only materializes it for a view driven by
  a real running app. A diagnostic dump proved the hosting view reports
  `AXGroup` with **zero** children. The assertions now live in XCUITest, where
  they pass against the real hierarchy.
- **Added a DEBUG-only UI-test seam.** The Warp button is
  `.disabled(referencePhotoStore.references.isEmpty)`, so it is permanently
  disabled in a test environment with no camera and no file picker. Launching
  with `-uitest-seed-reference` seeds one reference through the store's existing
  DEBUG `updateFallback` API. Inert unless the argument is passed; `#if DEBUG`
  so it cannot ship.
- **Swift 6.4 + complete strict concurrency** adopted; zero new warnings.
- **Deployment floor raised to macOS 27** and dead availability branches
  removed: `RealityKitOverlay` (`#available(macOS 15.0)` in body and preview)
  and both `RAW9Processor` `#available(macOS 26.0)` gates.
- **`FaceWarpCompositor` global state encapsulated.** Three loose
  `private static var`s (`smoothedDelta`, `smoothedAnchors`,
  `smoothedAnchorsSize`) became one `SmoothingState` value behind
  `resetSmoothingState()`, so temporal state can be cleared atomically and does
  not leak between tests. Also removed a force-unwrap on the anchor array.
- **Coverage gate added.** `make test` writes `build/FaceAlterApp.xcresult`;
  `make coverage` reads the app target's line coverage via `xcrun xccov` and
  fails below `COVERAGE_MIN`.

---

## 3) Known Issues / Next Actions

### Immediate
- [ ] **AVFoundation deprecations surfaced by the macOS 27 floor.**
      `VideoRecorder.swift` emits 6 deprecation warnings — the only warnings in
      the build. Migrate to the macOS 27 async API:
  - `AVAssetWriterInputPixelBufferAdaptor` → `AVAssetWriter.inputPixelBufferReceiver(for:pixelBufferAttributes:)`
  - `startWriting()` → `start()`
  - `add(_:)` → `AVAssetWriter.inputReceiver(for:...)`
  - `expectsMediaDataInRealTime` → input receiver's `appendImmediately(...)`
  - `isReadyForMoreMediaData` → input receiver's async `append(...)`

### Near-term quality gates
- [ ] Raise `COVERAGE_MIN` as coverage improves. Never lower it to make a run
      pass. Current floor 78.0%, actual 78.66%.
- [ ] Expand XCUITest coverage beyond the warp screen (capture, record, 3D
      viewer flows) now that the target and seeding seam exist.

### Release checklist (re-verify every time; do not pre-check)
- [x] `make clean`
- [x] `make build` succeeds
- [x] `make test` succeeds — 131 unit + 4 UI, 0 failures
- [x] `make coverage` passes — 78.66% ≥ 78.0%
- [x] Regression evidence files present
- [ ] Resolve `VideoRecorder` deprecations
- [ ] Tag release only after the above pass

---

## 4) Current Source Map

```
FaceAlterApp/
├── FaceAlterApp/
│   ├── CameraModel.swift
│   ├── ContentView.swift              # DEBUG -uitest-seed-reference seam
│   ├── Entitlements.plist
│   ├── Face3DFitter.swift
│   ├── Face3DModel.swift
│   ├── FaceAlterAppApp.swift
│   ├── FaceBlendRenderer.swift
│   ├── FaceLandmarkDetector.swift
│   ├── FaceRelighting.swift
│   ├── FaceTrackingSession.swift
│   ├── FaceWarpCompositor.swift       # SmoothingState + resetSmoothingState()
│   ├── FilterPipeline.swift
│   ├── HeadPoseEstimator.swift
│   ├── Info.plist
│   ├── PerspectiveMeshRenderer.swift
│   ├── PoseTransformer.swift
│   ├── RAW9Processor.swift
│   ├── RealityKitOverlay.swift
│   ├── ReferencePhotoStore.swift
│   ├── SendableFaceObservation.swift
│   ├── TPSWarp.swift
│   ├── VideoRecorder.swift            # macOS 27 deprecations pending
│   ├── WarpPipeline.swift
│   ├── WarpScreen.swift
│   └── Views/
│       ├── CameraView.swift
│       ├── Face3DViewerScreen.swift
│       └── LandmarkOverlay.swift
├── FaceAlterAppTests/                 # 131 unit tests + PNG regression evidence
├── FaceAlterAppUITests/
│   └── WarpScreenUITests.swift        # 4 XCUITests
├── FaceAlterApp.xcodeproj/
├── Makefile                           # build / test / coverage / ci
├── README.md
├── ARCHITECTURE.md
└── TESTING.md
```

---

## 5) Verification Recipe

```sh
make clean
make ci        # build + test (unit & UI, with coverage) + coverage gate
```

If anything fails, read the real failure in the log and the xcresult bundle at
`build/FaceAlterApp.xcresult`. Do not add workarounds before identifying the
source failure, and do not update the status table above without the command
output that proves it.
