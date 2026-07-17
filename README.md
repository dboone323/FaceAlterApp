# FaceAlterApp

A sophisticated macOS application for real-time facial recognition, landmark detection, and AI-powered face warping with GPU acceleration.

## Features

### Core Capabilities
- **Real-Time Face Detection**: Live facial landmark detection using Apple's Vision framework
- **GPU-Accelerated Face Warping**: Metal compute shaders for high-performance TPS (Thin Plate Spline) mesh warping
- **Reference Photo Management**: Store and manage reference photos at different head angles for intelligent face selection
- **Real-Time Face Blending**: Sophisticated face blending with customizable settings
- **H.264 Video Recording**: Record warped video output in MP4 format
- **Multi-Filter Pipeline**: Apply effects including blur, warmth, cool tones, contrast boost, and fade

### Advanced Features
- **Landmark Visualization**: Real-time overlay of facial landmarks on camera feed
- **Yaw-Based Face Matching**: Automatic selection of best reference photo based on head rotation
- **Glassmorphism UI**: Modern macOS-style visual effects
- **Concurrent Processing**: Swift 6 structured concurrency for smooth UI responsiveness

## Requirements

- **macOS**: 14.0 or later
- **Xcode**: 15.0 or later (Swift 6)
- **Hardware**: Mac with camera (built-in or external)

## Installation

### From Source

1. **Clone the repository**:
   ```bash
   git clone https://github.com/dboone323/FaceAlterApp.git
   cd FaceAlterApp
   ```

2. **Open in Xcode**:
   ```bash
   open FaceAlterApp.xcodeproj
   ```

3. **Build and Run**:
   - Press `Cmd + R` or select `Product > Run`
   - Grant camera access when prompted

### Building from Command Line

```bash
xcodebuild -scheme FaceAlterApp -configuration Release -sdk macosx build
```

## Usage

### Main Interface

1. **Camera Feed**: Real-time video from your connected camera
2. **Take Reference Photo**: Capture facial landmarks from current frame
3. **Choose Photo**: Import an existing photo for processing
4. **Landmark Overlay**: White dots show detected facial landmarks

### Workflow

1. **Capture Reference Photos**:
   - Position your head at different angles (frontal, left profile, right profile, etc.)
   - Click "Take Reference" to capture each angle
   - Your yaw angle is automatically calculated and displayed

2. **Process an Image**:
   - Click "Choose Photo" to select a target image
   - The app detects landmarks in the selected photo

3. **Apply Warping**:
   - Click "Warp" to open the warp editor
   - Adjust blend settings, filters, and effects
   - Record video output if desired

4. **Warp Screen Controls**:
   - **Back**: Return to main camera view
   - **Filter**: Select a visual effect
   - **Blend Settings**: Fine-tune face blending parameters
   - **Record Video**: Capture video of the warping process

## Architecture

FaceAlterApp follows a modular architecture with clear separation of concerns:

```
FaceAlterApp/
├── Core Vision & Warp
│   ├── FaceLandmarkDetector.swift    # Vision framework integration
│   ├── TPSWarp.swift                 # TPS algorithm & matrix solver
│   └── WarpPipeline.swift            # GPU compute shader execution
├── Image Processing
│   ├── FilterPipeline.swift          # 6+ filter types
│   ├── FaceBlendRenderer.swift       # Face compositing logic
│   └── FaceWarpCompositor.swift      # Layer composition
├── Input/Output
│   ├── CameraModel.swift             # AVCaptureSession management
│   ├── VideoRecorder.swift           # H.264 MP4 encoding
│   └── ReferencePhotoStore.swift     # Reference photo cache
└── UI/Views
    ├── ContentView.swift             # Main camera view
    ├── WarpScreen.swift              # Warp editor screen
    ├── CameraView.swift              # Camera preview
    └── LandmarkOverlay.swift         # Visualization
```

### Key Components

| Component | Purpose | Technology |
|-----------|---------|-----------|
| **Vision** | Facial landmark detection | Apple Vision framework |
| **WarpPipeline** | GPU-accelerated warping | Metal compute shaders |
| **FilterPipeline** | Image effects | Core Image |
| **VideoRecorder** | Video encoding | AVFoundation |
| **UI** | User interface | SwiftUI |

## Performance Characteristics

- **Landmark Detection**: ~30ms per frame (30 FPS live)
- **Warp Computation**: ~50-100ms depending on image size
- **Video Encoding**: Real-time H.264 at configurable bitrate
- **Memory**: ~100-150MB for typical workflow

## Dependencies

FaceAlterApp uses only Apple's native frameworks:
- **SwiftUI**: Modern UI framework
- **Vision**: Facial landmark detection
- **AVFoundation**: Camera and video recording
- **Metal**: GPU-accelerated computing
- **CoreImage**: Image filtering
- **AppKit**: macOS-specific UI components

No third-party dependencies required!

## Development

### Building

```bash
# Debug build
xcodebuild -scheme FaceAlterApp -configuration Debug build

# Release build
xcodebuild -scheme FaceAlterApp -configuration Release build
```

### Testing

```bash
# Run all tests
xcodebuild -scheme FaceAlterApp test

# Run specific test suite
xcodebuild -scheme FaceAlterApp -only-testing FaceAlterAppTests/TPSWarpTests test
```

### Code Quality

```bash
# Run SwiftLint
swiftlint

# Format code (requires SwiftFormat)
swiftformat .
```

## Project Structure

```
FaceAlterApp/
├── FaceAlterApp/              # Main app source code
│   ├── *.swift                # Swift source files
│   └── Info.plist             # App configuration
├── FaceAlterAppTests/         # Unit tests
├── .github/
│   └── workflows/             # CI/CD automation
├── .swiftlint.yml             # Linting configuration
├── README.md                  # This file
├── ARCHITECTURE.md            # Technical design document
└── CHANGELOG.md               # Release notes
```

## Common Issues & Troubleshooting

### No camera detected
- Ensure a camera is connected (built-in or external)
- Check System Preferences > Security & Privacy > Camera for app approval
- Restart the app if camera is connected after launch

### Slow performance
- Close other CPU-intensive applications
- Reduce video resolution in settings
- Check that Metal GPU is being used (Activity Monitor > GPU tab)

### Video won't record
- Ensure write permissions to Documents folder
- Check available disk space (video files can be large)
- Try a smaller resolution or shorter duration

### Warping looks distorted
- Ensure sufficient facial landmarks detected (good lighting, full face visible)
- Try different reference photos or angles
- Reduce warp intensity in blend settings

## Contributing

Contributions are welcome! Please see [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines.

## License

[Add your license here - MIT, Apache 2.0, etc.]

## Credits

- **Face Detection**: Apple Vision framework
- **GPU Acceleration**: Metal compute shaders
- **TPS Algorithm**: Thin Plate Spline mathematical foundation

## Version History

See [CHANGELOG.md](CHANGELOG.md) for detailed release notes.

## Support

For issues, feature requests, or questions:
1. Check [Troubleshooting](#troubleshooting) section above
2. Open a GitHub Issue with detailed information
3. Include macOS version, hardware specs, and error messages

---

**Last Updated**: July 2026
**Status**: Active Development
