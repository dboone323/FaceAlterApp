# FaceAlterApp — local CI mirror (same settings as the GitHub workflow)
# Xcode .xcodeproj project; uses the default Xcode on this Mac (Xcode 27 beta).
SCHEME      := FaceAlterApp
DESTINATION := platform=macOS
CONFIG      := Debug
RESULT      := build/FaceAlterApp.xcresult
# Minimum acceptable line coverage for the app target across the full test suite
# (Unit + UI tests via `make test`). Observed full-suite coverage is ~89.7%-90.3%,
# so 88.0% provides a ~2pt margin against run-to-run variance while catching
# genuine coverage regressions.
COVERAGE_MIN := 88.0
DERIVED_DATA := build/DerivedData
# Retention (issue #26): rinse-and-repeat artifacts (DerivedData, per-test
# xcresults, runs/ raw logs and drop files) are pruned by age on every gate
# run — 7 days. Runs/ reports that back a merge decision are kept 30 days.
RUNS_DIR := $(CURDIR)/runs

# On CI (GitHub Actions sets CI=true), no Apple Development signing certificate
# is installed in the runner keychain; fall back to ad-hoc signing so builds
# and XCUITests run without a team certificate while preserving local signing.
ifdef CI
XCODE_SIGN_FLAGS := CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM=""
else
XCODE_SIGN_FLAGS :=
endif

.PHONY: build test ci clean coverage test-deep test-ui xcresult-summary lint format stress-test retention
build: retention
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) \
	  -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) $(XCODE_SIGN_FLAGS) build

# Runs the full suite with coverage instrumentation and writes a result bundle
# that `make coverage` inspects.
test: retention
	rm -rf $(RESULT)
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) \
	  -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) -enableCodeCoverage YES \
	  -resultBundlePath $(RESULT) $(XCODE_SIGN_FLAGS) test
	@./Tools/scripts/xcresult-report.sh $(RESULT) --prune

# Unit test runner using Xcode test plan and modern xcresults
test-deep: retention
	@mkdir -p build
	@rm -rf build/FaceAlterApp-UnitTests.xcresult
	xcodebuild test -project FaceAlterApp.xcodeproj -scheme $(SCHEME) -testPlan FaceAlterApp-UnitTests \
	  -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) -resultBundlePath build/FaceAlterApp-UnitTests.xcresult $(XCODE_SIGN_FLAGS)
	@./Tools/scripts/xcresult-report.sh build/FaceAlterApp-UnitTests.xcresult --prune

# Comprehensive UI test runner
test-ui: retention
	@mkdir -p build
	@rm -rf build/FaceAlterApp-UITests.xcresult
	xcodebuild test -project FaceAlterApp.xcodeproj -scheme $(SCHEME) -testPlan FaceAlterApp-UITests \
	  -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) -resultBundlePath build/FaceAlterApp-UITests.xcresult $(XCODE_SIGN_FLAGS)
	@./Tools/scripts/xcresult-report.sh build/FaceAlterApp-UITests.xcresult --prune

# ThreadSanitizer unit stress test runner
stress-test: retention
	@mkdir -p build
	@rm -rf build/FaceAlterApp-StressTests.xcresult
	xcodebuild test -scheme FaceAlterApp -testPlan FaceAlterApp-UnitTests \
	  -destination 'platform=macOS' -derivedDataPath ./build/DerivedData -resultBundlePath build/FaceAlterApp-StressTests.xcresult -enableThreadSanitizer YES $(XCODE_SIGN_FLAGS)

# Static analysis via SwiftLint
lint:
	swiftlint lint --quiet

# Source formatting via SwiftFormat
format:
	swiftformat FaceAlterApp FaceAlterAppTests FaceAlterAppUITests

# Inspect latest test results bundle
xcresult-summary:
	@./Tools/scripts/xcresult-report.sh

# Real coverage gate: reads the app target's line coverage out of the xcresult
# bundle produced by `make test` and fails when it drops below COVERAGE_MIN.
coverage:
	@test -d $(RESULT) || { echo "No result bundle at $(RESULT) — run 'make test' first."; exit 1; }
	@pct=$$(xcrun xccov view --report --only-targets $(RESULT) \
	  | awk '/FaceAlterApp.app/ { gsub(/%/, "", $$4); print $$4; exit }'); \
	if [ -z "$$pct" ]; then echo "Could not read coverage from $(RESULT)"; exit 1; fi; \
	echo "FaceAlterApp.app line coverage: $$pct% (minimum $(COVERAGE_MIN)%)"; \
	awk -v p="$$pct" -v m="$(COVERAGE_MIN)" 'BEGIN { if (p+0 < m+0) { printf "COVERAGE GATE FAILED: %s%% < %s%%\n", p, m; exit 1 } print "COVERAGE GATE PASSED" }'

ci: retention lint build test coverage

# Age-based retention (issue #26): DerivedData directories and xcresult bundles
# older than 7 days, runs/ raw logs and drop files older than 7 days, runs/
# reports older than 30 days. Runs before every build/test target so artifacts
# are rinsed as newer ones arrive — nothing waits for `make clean`.
retention:
	@echo "== Pruning build artifacts older than 7 days =="
	@find $(DERIVED_DATA) -type d -mtime +7 -exec rm -rf {} + 2>/dev/null || true
	@find build -maxdepth 1 -name "*.xcresult" -type d -mtime +7 -exec rm -rf {} + 2>/dev/null || true
	@echo "== Pruning runs/ raw logs and drop files older than 7 days =="
	@find $(RUNS_DIR) -maxdepth 1 -type f \( -name "*.log" -o -name "*.done" \) -mtime +7 -print -delete 2>/dev/null || true
	@echo "== Pruning runs/ reports older than 30 days =="
	@find $(RUNS_DIR) -maxdepth 1 -type f -name "*.md" -mtime +30 -print -delete 2>/dev/null || true

clean:
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) clean
	rm -rf $(RESULT) build/FaceAlterApp-UnitTests.xcresult build/FaceAlterApp-UITests.xcresult $(DERIVED_DATA)


