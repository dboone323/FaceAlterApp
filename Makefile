# FaceAlterApp — local CI mirror (same settings as the GitHub workflow)
# Xcode .xcodeproj project; uses the default Xcode on this Mac (Xcode 27 beta).
SCHEME      := FaceAlterApp
DESTINATION := platform=macOS
CONFIG      := Debug
RESULT      := build/FaceAlterApp.xcresult
# Minimum acceptable line coverage for the app target.
#
# Set with margin below the observed floor. Coverage swings ~1.5 points between
# identical runs (camera/ARKit/tracking paths and the UI tests exercise
# different app branches nondeterministically). 78% sits ~5 points under the
# observed minimum (~83%), so a green build will not flake the gate, while a
# real regression (e.g. a whole file dropping out) still trips it. Raise it
# only as the *stable* floor rises — never to chase a single high run.
COVERAGE_MIN := 78.0

.PHONY: build test ci clean coverage
build:
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) \
	  -destination '$(DESTINATION)' build

# Runs the full suite with coverage instrumentation and writes a result bundle
# that `make coverage` inspects.
test:
	rm -rf $(RESULT)
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) \
	  -destination '$(DESTINATION)' -enableCodeCoverage YES \
	  -resultBundlePath $(RESULT) test

# Real coverage gate: reads the app target's line coverage out of the xcresult
# bundle produced by `make test` and fails when it drops below COVERAGE_MIN.
coverage:
	@test -d $(RESULT) || { echo "No result bundle at $(RESULT) — run 'make test' first."; exit 1; }
	@pct=$$(xcrun xccov view --report --only-targets $(RESULT) \
	  | awk '/FaceAlterApp.app/ { gsub(/%/, "", $$4); print $$4; exit }'); \
	if [ -z "$$pct" ]; then echo "Could not read coverage from $(RESULT)"; exit 1; fi; \
	echo "FaceAlterApp.app line coverage: $$pct% (minimum $(COVERAGE_MIN)%)"; \
	awk -v p="$$pct" -v m="$(COVERAGE_MIN)" 'BEGIN { if (p+0 < m+0) { printf "COVERAGE GATE FAILED: %s%% < %s%%\n", p, m; exit 1 } print "COVERAGE GATE PASSED" }'

ci: build test coverage

clean:
	xcodebuild -scheme $(SCHEME) -configuration $(CONFIG) clean
	rm -rf $(RESULT)
