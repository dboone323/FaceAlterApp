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

.PHONY: build test ci clean coverage test-deep test-ui xcresult-summary lint format stress-test
build:
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) \
	  -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) build

# Runs the full suite with coverage instrumentation and writes a result bundle
# that `make coverage` inspects.
test:
	rm -rf $(RESULT)
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) \
	  -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) -enableCodeCoverage YES \
	  -resultBundlePath $(RESULT) test
	@./Tools/scripts/xcresult-report.sh $(RESULT)

# Unit test runner using Xcode test plan and modern xcresults
test-deep:
	@mkdir -p build
	@rm -rf build/FaceAlterApp-UnitTests.xcresult
	xcodebuild test -project FaceAlterApp.xcodeproj -scheme $(SCHEME) -testPlan FaceAlterApp-UnitTests \
	  -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) -resultBundlePath build/FaceAlterApp-UnitTests.xcresult
	@./Tools/scripts/xcresult-report.sh build/FaceAlterApp-UnitTests.xcresult

# Comprehensive UI test runner
test-ui:
	@mkdir -p build
	@rm -rf build/FaceAlterApp-UITests.xcresult
	xcodebuild test -project FaceAlterApp.xcodeproj -scheme $(SCHEME) -testPlan FaceAlterApp-UITests \
	  -destination '$(DESTINATION)' -derivedDataPath $(DERIVED_DATA) -resultBundlePath build/FaceAlterApp-UITests.xcresult
	@./Tools/scripts/xcresult-report.sh build/FaceAlterApp-UITests.xcresult

# ThreadSanitizer unit stress test runner
stress-test:
	xcodebuild test -scheme FaceAlterApp -testPlan FaceAlterApp-UnitTests \
	  -destination 'platform=macOS' -derivedDataPath ./build/DerivedData -enableThreadSanitizer YES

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

ci: lint build test coverage

clean:
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) clean
	rm -rf $(RESULT) build/FaceAlterApp-UnitTests.xcresult build/FaceAlterApp-UITests.xcresult $(DERIVED_DATA)


