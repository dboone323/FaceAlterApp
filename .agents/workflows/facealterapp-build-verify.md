# Workflow: FaceAlterApp Build Verification

Trigger: manual or on git push to main
Scope: `/Users/danielstevens/AI-Workspace/repos/FaceAlterApp`

Steps:
1. `make lint`
2. `make build`
3. `make test-deep`
4. Record pass/fail counts and xcresult path (`build/FaceAlterApp-UnitTests.xcresult`)
5. If Metal/TPS tests fail, attach screenshot from `$TMPDIR/e2e_warped_overlay.png` if present (written by EndToEndRenderTests)
6. Optional: run `make test-ui` or `make stress-test`
7. Report result to Linear or Notion

Expected runtime: ~2-5 min
Pass criteria: LINT_EXIT=0, BUILD_EXIT=0, all FaceAlterAppTests suites green, line coverage >= 88.0%
