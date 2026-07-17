#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT="$SCRIPT_DIR/FaceAlterApp.xcodeproj"
SCHEME="FaceAlterApp"
CONFIG="Debug"
DERIVED="$SCRIPT_DIR/DerivedData/Verification"
REPORT="$SCRIPT_DIR/verification-report.txt"
LOG="$DERIVED/build.log"

mkdir -p "$DERIVED"
rm -f "$REPORT"

# 1) Xcode 27 build gate for the app target
echo "Running Xcode build..." | tee -a "$REPORT"
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -sdk macosx \
  -destination 'platform=macOS' \
  -skip-testing:"$SCHEME"Tests \
  clean build \
  | tee "$LOG"

EXIT=${PIPESTATUS[0]}
if [ "$EXIT" -eq 0 ]; then
  echo "✅ Xcode build succeeded" | tee -a "$REPORT"
else
  echo "❌ Xcode build failed with exit $EXIT" | tee -a "$REPORT"
  tail -40 "$LOG" >> "$REPORT"
fi

# 2) SwiftPM core validation via TestHarness
echo "Running SwiftPM validation..." | tee -a "$REPORT"
cd "$SCRIPT_DIR/TestHarness"
rm -rf .build
if swift test 2>&1 | tee -a "$REPORT"; then
  echo "✅ SwiftPM tests passed" | tee -a "$REPORT"
else
  echo "❌ SwiftPM tests failed" | tee -a "$REPORT"
fi

echo "Verification complete. See: $REPORT"
