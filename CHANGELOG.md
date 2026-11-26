# Changelog

All notable changes to **FaceAlterApp** are documented in this file.

## [Unreleased]

### Changed
- Updated `.github/workflows/build-test.yml` to select `/Applications/Xcode.app` instead of `/Applications/Xcode-beta.app`.
- Updated `AGENTS.md` with local agent handoff and workspace conventions.
- Updated `FaceAlterApp.xcodeproj/xcshareddata/xcschemes/FaceAlterApp.xcscheme` scheme configuration.
- Cleaned up comments in `FaceAlterApp/Entitlements.plist` while preserving `com.apple.security.device.camera` and `com.apple.security.files.user-selected.read-write`.

### Removed
- Removed deprecated `.github/workflows/code-quality.yml` workflow.

### Recent Merged PRs
- **#28** (`9fa4c01`): Version from build settings, reduce `pbxproj` churn, and sign test targets (#16).
- **#27** (`514e8ab`): Gate and build artifact age-based retention (7-day rinse-and-repeat, 30-day reports) (#26).
- **#23** (`deb661f`): Camera authorization flow and unit tests (#15).
