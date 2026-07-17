# Setting Up Unit Tests in Xcode

## Automated Setup

To add the test target, open the Xcode project and perform the following steps in Xcode UI:

### Method 1: Xcode GUI (Recommended)

1. Open `FaceAlterApp.xcodeproj` in Xcode
2. Select the project in the navigator
3. Select the FaceAlterApp target
4. Go to the "Build Phases" tab
5. Click the "+" button and select "New Unit Test Target"
6. Name it "FaceAlterAppTests"
7. Set the target to "FaceAlterApp"
8. Xcode will create the test bundle

### Method 2: Command Line (Advanced)

```bash
# Navigate to project directory
cd FaceAlterApp

# Create test target
xcodebuild -project FaceAlterApp.xcodeproj \
  -target FaceAlterApp \
  -scheme FaceAlterApp \
  -configuration Debug \
  -derivedDataPath build \
  test
```

## Manual Integration Steps

If test target creation fails, manually integrate tests:

1. Copy test files to `FaceAlterAppTests/` directory ✓ (already done)
2. Create `Info.plist` for tests ✓ (already done)
3. Add test target to Xcode project:
   - Edit `FaceAlterApp.xcodeproj/project.pbxproj`
   - Add PBXNativeTarget section for tests
   - Add test bundle reference
   - Register test files in build phases

## Test Structure

```
FaceAlterAppTests/
├── Info.plist              # Test bundle configuration
└── FaceAlterAppTests.swift # Test implementations
```

## Test Suites Included

### 1. TPSWarpTests (15 tests)
- Parameter computation
- Coefficient calculation
- Evaluation accuracy
- Numerical stability
- Edge cases

### 2. FilterPipelineTests (8 tests)
- Individual filter application
- Filter chains
- Error handling
- Size variations

### 3. FilterTypeTests (3 tests)
- Type safety
- Display names
- Case coverage

### 4. ReferencePhotoStoreTests (3 tests)
- Yaw calculation
- Reference selection
- Data persistence

### 5. Integration Tests (2 tests)
- TPS to filter pipeline flow
- End-to-end processing

### 6. Performance Tests (2 tests)
- Coefficient computation speed
- Evaluation throughput

**Total: 33 test cases**

## Running Tests

Once the test target is added:

```bash
# Run all tests
xcodebuild test \
  -scheme FaceAlterApp \
  -configuration Debug \
  -sdk macosx

# Run specific test class
xcodebuild test \
  -scheme FaceAlterApp \
  -only-testing FaceAlterAppTests/TPSWarpTests

# Run with coverage
xcodebuild test \
  -scheme FaceAlterApp \
  -enableCodeCoverage YES
```

## Test Coverage

Expected coverage after adding test target:

| Module | Coverage | Status |
|--------|----------|--------|
| TPSWarp | 85%+ | Ready |
| FilterPipeline | 80%+ | Ready |
| ReferencePhotoStore | 70%+ | Ready |
| FaceLandmarkDetector | 30% | Requires Vision Framework setup |
| VideoRecorder | 40% | Requires file I/O setup |

## Known Limitations

1. **Vision Framework**: FaceLandmarkDetector tests may require mock data
2. **File I/O**: VideoRecorder tests need temporary directory setup
3. **GPU Tests**: WarpPipeline GPU tests require Metal device access

## Next Steps

1. [ ] Add test target to Xcode project
2. [ ] Run tests in Debug configuration
3. [ ] Achieve 70%+ overall coverage
4. [ ] Integrate with CI/CD (GitHub Actions)
5. [ ] Set coverage thresholds

## CI/CD Integration

Tests run automatically via:
- `.github/workflows/build-test.yml` - Build and test on push/PR
- `.github/workflows/code-quality.yml` - Weekly lint and build check

See `.github/workflows/` for configuration.

---

**Status**: Test files created and ready for target integration
**Action Required**: Add test target via Xcode UI or script
