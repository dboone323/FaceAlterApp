#!/bin/bash
# verify.sh — local verification entry point for FaceAlterApp.
#
# The Makefile is the single source of truth for verification (its `ci`
# target = build + test + coverage gate). The SwiftPM "TestHarness" directory
# this script used to cd into no longer exists, so the old body failed under
# `set -e` before running anything. This script is now a thin wrapper that
# delegates to `make ci` and archives the output.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT="$SCRIPT_DIR/verification-report.txt"

rm -f "$REPORT"
echo "Delegating verification to 'make ci'..." | tee "$REPORT"

if make -C "$SCRIPT_DIR" ci 2>&1 | tee -a "$REPORT"; then
  echo "Verification succeeded (make ci)" | tee -a "$REPORT"
else
  echo "Verification failed (make ci)" | tee -a "$REPORT"
  exit 1
fi

echo "Verification complete. See: $REPORT"
