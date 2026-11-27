# FaceAlterApp — Agent Guide

Single source of truth for every AI agent and tool working in this repo
(Cline, Antigravity, GitHub Copilot, Hermes, Ollama-driven sessions, Monarch).
Per-tool shim files point here; if a shim and this file disagree, this file wins.

## The project

- Native macOS app: Swift 6.4 with strict concurrency, macOS 27 target,
  Xcode 27.2 beta (`/Applications/Xcode-beta.app`).
- Face tracking and effects on Vision + AVFoundation + RealityKit:
  `FaceLandmarkDetector` (landmarks + person segmentation),
  `FaceTrackingSession` (object tracking), `FaceWarpCompositor` /
  `WarpPipeline` (TPS warp), `FilterPipeline` (Core Image).
- Local repo: /Users/danielstevens/AI-Workspace/repos/FaceAlterApp ·
  GitHub: dboone323/FaceAlterApp (private).

## The loop (how all work moves)

1. **Build** — one branch per task, named `feat/<slug>`, `fix/<slug>`, or
   `chore/<slug>` (include the issue number when there is one, e.g.
   `chore/6-agent-config`). Open the PR on the first commit; update the
   same PR with later commits.
2. **Test** — the canonical gate is `make ci` (SwiftLint, build, full test
   suite, coverage). It is the whole definition of "tests pass" in this repo.
   Current baseline: 213 tests (193 unit + 20 UI), coverage gate >= 88%,
   zero Swift compiler warnings.
3. **Issue** — a gate failure, error, or out-of-scope problem becomes a GitHub
   issue (rules below) instead of a chat message that gets lost.
4. **Triage** — now / next / backlog. WIP limits: max 3 active fix branches,
   about 5 open PRs. At the limit, finishing outranks starting.
5. **Fix → PR** — the PR body carries the evidence and `Fixes #n` when it
   closes an issue.
6. **Review** — merges are Daniel's, except under an explicit scoped grant
   from him for a specific run. A new problem found in review becomes a new
   issue labeled `follow-up`, never scope creep inside the PR.
7. **Release** — there is no deploy pipeline. Anything distribution-shaped
   (archiving, signing, notarization, publishing) is Daniel's only.

## Typing rule (every prompt, every issue)

State the type up front, with an objective and done criteria:

- **Goal** — an outcome to reach; done when the end state itself is verified.
- **Problem** — something broken; done when there is red/green proof (the
  failing test or reproduction first, then passing), a regression test, and a
  green gate.
- **Feature** — something new; done when it works in the real app (exercised
  through the actual UI, not just unit-tested), plus tests and a green gate.

Titles read `[Goal] ...`, `[Problem] ...`, `[Feature] ...` with matching
labels `goal` / `problem` / `feature`.

## Issue rules

- One issue per distinct failure signature. Before filing, search open issues
  for the same signature; if one exists, comment there instead of duplicating.
- Labels: the type label above, plus as they apply: `needs-decision`
  (waiting on Daniel), `gate-failure` (from the gate), `tech-debt`,
  `follow-up`, `verification`.
- Lint warnings never get individual issues: they roll into one standing
  `tech-debt` issue.
- Every issue states: what failed, the exact command, the failing step, and a
  log excerpt. No issue without evidence.

## Gate discipline

- Gates run **solo** — never two test suites at once, not even from different
  projects on the same Mac. (On 2026-10-20 an ApexAgent test process crashed
  in parallel with this app's `make ci` and the crash was misattributed to
  FaceAlterApp's UI tests for hours.) Before starting, check for running
  builds/gates and wait for them to finish.
- Save the full gate output to a log file and read it back. Report totals
  from the log, never from memory or from a summary. Zero failed tests is
  not zero errors — scan the log for errors separately.
- Never skip the gate, and never skip, gate, or weaken a test to force a
  green run. A failing or flaky test is reported as-is; the decision about
  it is Daniel's.
- Git commands: always `git --no-pager`, bounded output, bounded-timeout pushes.

## Long-run protocol (no timer polling)

Runs that take minutes (gates, builds, deploys) are never watched on a timer.

1. **Sentinel + exit code.** Every long-running command writes its log to a fixed path AND, on completion, a sentinel file beside it (`<log-name>.done`) containing the exit code and a completion timestamp. The gate/report scripts write the sentinel themselves; ad-hoc runs wrap the command so the sentinel is written on both success and failure.
2. **Blocking waits only.** A supervisor that must wait makes ONE blocking wait for the sentinel, sized to the run's expected duration (gates: ~7–10 min). Polling on a 30-second (or any short) timer across model turns is prohibited — each poll burns a full model turn to learn nothing.
3. **Checkpointed reports.** The worker writes a checkpoint line to the task's report file at each phase boundary (RED done / implementation done / gate started / gate done with totals) and the completion section as its final action. The supervisor reads the report when the worker's turn ends — the turn ending is the completion event.
4. **Failure reading.** If a run dies mid-phase, diagnose from the last checkpoint + the log tail. Never re-run just to watch it.

## Swift 6 patterns (proven on this codebase — follow them)

- Entry points that must stay nonisolated (camera delegates, queue blocks)
  capture only `Sendable` values. Wrap non-Sendable buffers
  (`CMSampleBuffer`, `CVPixelBuffer`) in the existing `Sendable` box types
  before crossing a closure boundary.
- Blocking Vision `perform` calls run in `Task.detached`, never on the main
  actor and never on the capture thread. Results publish back via
  `await MainActor.run` or `Task { @MainActor in ... }`.
- `[weak self]` is illegal in `@Sendable` closures when `Self` is
  non-Sendable. For a one-shot publish closure whose outer block already
  holds `self` strongly until the work completes, capture `self` strongly
  and say why in a comment (that is the PR #4 pattern in
  `FaceTrackingSession.ingest`) — do not reintroduce a weak/strong mismatch.
- `nonisolated(unsafe)` is only for values that are genuinely non-Sendable
  in this SDK. `CIContext` and `CGImage` ARE `Sendable` here; PR #4 removed
  two unnecessary `(unsafe)` annotations. Check before adding one.
- Stateful Vision requests (`VNGeneratePersonSegmentationRequest`) are
  reused across frames for temporal stabilization, held in an
  `@unchecked Sendable` box, and only ever performed inside the single
  in-flight gated task.
- Vision pipelines are gated drop-when-busy + throttle in
  `FaceLandmarkDetector` (detect: 0.1s, ~10fps; segmentation: 0.2s, ~5fps).
  KNOWN EXCEPTION: `FaceTrackingSession.ingest` has no gate — that is open
  issue #5, Daniel's design decision. Do not "fix" it unprompted.
- `AppLogger` is defined in `FaceAlterAppApp.swift`. There is no
  `AppLogger.swift`; do not create one or go looking for it.

## Evidence standard

- "Done" is a claim about the world, not the diff. Verify from the actual
  file, log, or running app — never from another agent's summary.
- If you report that you wrote, appended, or changed something, re-read it
  and confirm before reporting.
- Features are verified by using them in the real app UI.

## Hard rules

- No agent merges a PR except under Daniel's explicit scoped grant.
  No archiving, signing, or publishing, ever.
- Agents work on Daniel's Mac only inside sessions he approves. Never reach
  a terminal through a workaround.
- No secrets in code, issues, PRs, or chat. Credential values are never
  written down.
- Free models only in Cline (Free tab; "Input: Free / Output: Free").
  Never enable usage-based billing or click "Add Credits".
- Stay inside the task's scope. An out-of-scope find becomes an issue, not
  extra work in the current PR.
- Safe read-only commands: `git --no-pager status`, `git --no-pager diff`,
  `git --no-pager log -n 20`, and `DEVELOPER_DIR=/Library/Developer/CommandLineTools gitleaks git --redact`
  are allowed without extra approval.
- HQ task-bridge handoff: preserve `Task ID` (`SETUP-026`), `Owner/Agent`,
  `Status`, `Dependency`, `Evidence`, and `Next Action` in local work notes
  and the HQ Task and Approval Queues log.

## Current state pointers (update as these close)

- GitHub Actions runs `Build & Test` (`.github/workflows/build-test.yml`) on
  `xcode-27` for pushes and PRs targeting `main`/`develop`, mirroring `make ci`.
- Main head at adoption: `6651e063` (PR #4 warning cleanup, merged
  2026-11-03); this config merged in PR #9 (`c1dcfe2c`). Open queue:
  #20 (live warp frame rate), #24 (warp overlay misplaced), #25 (Blend Settings panel drag).

## How each tool loads these rules

| Tool | File | Notes |
| --- | --- | --- |
| Cline | `.clinerules` | Shim: core rules + this file |
| GitHub Copilot | `.github/copilot-instructions.md` | Shim: core rules + this file |
| Antigravity | `AGENTS.md` natively + `.agents/rules/facealterapp-loop.md` | Shim references this file |
| Hermes | `AGENTS.md` natively | No shim — do NOT add `.hermes.md` (it would override this file) |
| Ollama sessions | via Cline | Uses Cline's `.clinerules` |

Task briefs follow `docs/agent/task-template.md`; failure handling and the
report format live in `docs/agent/failure-handling.md`.

## Economy Mode

- Default to changed-file, checkpointed work; use the AI Workforce incremental audit tool for audit evidence and state its incomplete coverage.
- Prefer shell/Python; local model work is optional, sequential, and capped at 16,384 context where supported. Stop after two failed attempts.
- Balanced permits one targeted validation. Deep, historical, or cross-repository audits require Daniel's explicit approval before starting.
