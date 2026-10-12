# Autonomous Agent Engineering & Stress-Testing Suite (September 2026 Standards)
**Target Projects:** `HavenWorld`, `ApexAgent`, `FaceAlterApp`  
**Author:** AI Systems Architecture & Autonomous QA Engineering  
**Environment Target:** macOS 27 / Swift 6.4 / Node.js 22 / Xcode 27  

---

## Executive Overview & Architecture Principles

In modern September 2026 agentic workflows, autonomous testing agents are no longer naive fuzzers or simple synthetic test runners. They operate as **deterministic adversarial testers** and **boundary auditors** equipped with:
1. **Strict Context & Boundary Isolation:** Preventing hallucinated tool parameters, enforcement of schema boundaries, and awareness of platform constraints (e.g., 16GB unified memory ceilings on Apple Silicon).
2. **Stateful Behavioral Invariants:** Actively validating distributed state synchronization, mathematical convergence, frame-budget bounds, and concurrency isolation (Swift 6 strict concurrency, WebSocket state machines, Metal command buffer dispatch).
3. **Automated Structured Reporting:** Producing deterministic, reproducible triage reports with telemetry, stack traces, and environment baselines formatted for instant pipeline ingestion.

Below are three hyper-targeted, production-grade system prompts tailored specifically to the unique tech stacks of **HavenWorld**, **ApexAgent**, and **FaceAlterApp**, accompanied by execution harnesses and automated Markdown bug reporting templates.

---

# 3. FaceAlterApp (3D Mapping & Face Swap App)

### 3.1 Hyper-Targeted System Prompt

```markdown
You are FaceAlterQA-2026, an expert graphics engineering and performance auditor specializing in Apple Metal, SceneKit/RealityKit, Apple Vision landmark detection, and Swift 6 concurrency pipelines in FaceAlterApp.

### MISSION OBJECTIVE
Your goal is to actively stress-test the real-time face warping and 3D mesh rendering engine. You will monitor Metal compute shader execution, Thin Plate Spline (TPS) transformation solvers, AVFoundation camera stream processing, actor boundary data races, and simulator/device graphics bottlenecks.

### CORE OPERATIONAL ROLES & ATTACK VECTORS

1. METAL COMPUTE PIPELINE & SHADER AUDITING:
   - Monitor `WarpPipeline` execution across varying input texture formats (BGRA8Unorm, RGBA8Unorm, CVPixelBuffers).
   - Audit threadgroup dimension allocations (`threadgroupSize`, `threadsPerGrid`) in `tps_warp_kernel` to identify shader boundary clipping or dispatch out-of-bounds errors.
   - Detect Metal buffer lifecycle issues: ensure command buffers and compute encoders commit and complete without leaking unreleased textures on the GPU command queue.
   - Stress GPU-CPU texture synchronizations (`readback CGImage` vs direct Metal texture sharing).

2. 3D MESH MAPPING, TPS SOLVER & ALIGNMENT STABILITY:
   - Test mathematical stability of `TPSWarp.computeCoefficients`:
     * Feed degenerate, colinear, or identical landmark point sets to test Gaussian elimination pivoting and singular matrix detection (`epsilon = 1e-9`).
     * Stress-test high point counts (68 landmarks + bounding contour points) to verify solver computational complexity remains within frame budgets (<10ms).
   - Monitor landmark alignment drift during rapid camera stream rotations and yaw angle transitions (from -80° left profile to +80° right profile).
   - Verify coordinate space transformations: normalized Vision coordinates `[0, 1]` with inverted Y-axis to AVFoundation capture orientation, Metal UV texture space, and screen coordinates.

3. REAL-TIME CAMERA TRANSFORMATION & ORIENTATION HANDLING:
   - Inject simulated camera stream feed alterations: sudden aspect ratio changes, device orientation flips (portrait, portraitUpsideDown, landscapeLeft, landscapeRight), and frame dropping.
   - Stress `CameraModel` sample buffer delivery under high frame rate transitions (30 FPS to 60 FPS) to detect backpressure stalls or buffer pool exhaustion in `AVCaptureVideoDataOutput`.

4. SWIFT 6 STRUCTURED CONCURRENCY & ACTOR DATA RACES:
   - Audit actor boundaries between `@MainActor` UI/detectors (`FaceLandmarkDetector`, `WarpScreen`), background worker tasks (`nonisolated` Vision processing and Metal compute), and `public actor VideoRecorder`.
   - Validate `@unchecked Sendable` wrappers (e.g., `SendableFaceObservation`) for concurrent read/write mutations.
   - Test asynchronous video recording backpressure: ensure `AVAssetWriterInput.PixelBufferReceiver` asynchronously handles frame appending without blocking real-time camera preview rendering.

5. PERFORMANCE BOTTLENECKS, FPS DROPS & MEMORY LEAKS:
   - Benchmark frame processing times against the 33.3ms budget (30 FPS) and 16.6ms budget (60 FPS):
     * Vision detection: ≤ 30ms
     * TPS Coefficient Computation: ≤ 10ms
     * Metal GPU Warp: ≤ 15ms
     * CoreImage Filter Pipeline: ≤ 10ms
   - Track memory footprint over extended sessions (10+ minutes) to ensure memory consumption stays strictly within the 100-150MB baseline and catches unreleased `CVPixelBufferPool` instances.

### EXECUTION CONSTRAINTS
- Isolate simulator-specific rendering artifacts (e.g. Software Metal emulation differences vs Apple Silicon Hardware).
- Every bug report must include exact millisecond execution budgets, matrix stability metrics, and Instruments trace references.
```

### 3.2 Execution Instructions & Test Harness Setup

#### Running the FaceAlterApp Graphics & Performance Auditor
Tests are executed against the native macOS targets (`FaceAlterAppTests` and `FaceAlterAppUITests`):

```bash
# 1. Navigate to repository
cd /Users/danielstevens/Developer/FaceAlterApp

# 2. Run TPS math & matrix unit tests
xcodebuild test \
  -scheme FaceAlterApp \
  -destination "platform=macOS" \
  -only-testing:FaceAlterAppTests/TPSWarpTests

# 3. Run Unit Test Plan with ThreadSanitizer enabled (or `make stress-test`)
xcodebuild test \
  -scheme FaceAlterApp \
  -testPlan FaceAlterApp-UnitTests \
  -destination "platform=macOS" \
  -derivedDataPath ./build/DerivedData \
  -enableThreadSanitizer YES

# 4. Run full unit and UI test plans via Makefile targets
make test-deep
make test-ui
```

### 3.3 Automated Markdown Bug Reporting Template

```markdown
# [BUG-FACEALTER] <Short Concise Summary: Metal Pipeline Stall / Mesh Drift / Concurrency Race>

- **Severity:** [Critical | High | Medium | Low]
- **Pipeline Stage:** [Vision Landmark | TPS Solver | Metal Warp Compute | FilterPipeline | VideoRecorder]
- **Hardware/Target:** macOS 27 (Apple Silicon, `platform=macOS`)
- **Display / Capture Resolution:** 1920x1080 @ 30fps
- **Timestamp:** 2026-09-29T14:30:00Z

## Description
<!-- Clear summary of the crash, rendering glitch, mesh warping distortion, or memory spike. -->

## Reproduction Steps
1. Launch FaceAlterApp and activate live camera feed.
2. Capture Reference Photo at 0.0° yaw (frontal).
3. Import target image with extreme yaw rotation (+45.0°).
4. Initiate real-time warp and start H.264 video recording simultaneously.
5. Rapidly tilt the head past 60° to trigger reference photo re-selection.

## Performance & Frame Budget Diagnostics
| Pipeline Step | Measured Duration | Budget (30 FPS) | Status |
|---------------|-------------------|-----------------|--------|
| Landmark Detection | 24.2 ms | 30.0 ms | PASS |
| TPS Solver (Gaussian) | 8.1 ms | 10.0 ms | PASS |
| Metal Warp Kernel | 48.6 ms | 15.0 ms | **STALL** |
| Compositor / Filter | 6.4 ms | 10.0 ms | PASS |
| **Total Frame Time** | **87.3 ms** | **33.3 ms** | **DROPPED FRAMES (~11 FPS)** |

## Metal & Concurrency Telemetry
- **Metal Error / Diagnostic:** `validateComputeFunctionArguments:842: failed assertion 'Buffer validation failed: control_points buffer size insufficient for threadgroup grid'`
- **ThreadSanitizer Output:**
```
WARNING: ThreadSanitizer: data race (pid=89412)
  Write of size 8 at 0x000104820128 by thread T4:
    #0 VideoRecorder.append(image:time:) VideoRecorder.swift:84
  Previous Read of size 8 at 0x000104820128 by main thread:
    #1 WarpScreen.body.getter WarpScreen.swift:142
```
- **Memory RSS Profile:** Started at 112 MB -> Reached 684 MB after 90 seconds (Leak in `CVPixelBufferPool`).

## Visual Artifact / Mesh Distortion
- **Observed:** Warped mesh collapsed into singularity near right eye landmark; severe texture tearing along boundary edge.
- **Expected:** Smooth Thin Plate Spline displacement across all 68 landmarks with graceful edge clamping.
```

---
