# FaceAlterApp — Copilot instructions

Source of truth: `AGENTS.md` in this repo root. Read it before starting any
task. The non-negotiables below apply even if you read nothing else.

- Canonical gate: `make ci` (SwiftLint, build, full suite of 205 tests,
  coverage >= 88%). Gates run SOLO. Save the full gate output to a log file
  and report totals from the log. Zero Swift compiler warnings is the bar.
- Never skip the gate, and never skip, gate, or weaken a test to force a
  green run.
- Every task and issue is typed: [Goal], [Problem], or [Feature], with an
  objective and done criteria. Problems need red/green proof plus a
  regression test. Features must be verified in the real app UI.
- Swift 6 strict concurrency: nonisolated entry points capture only
  Sendable values; blocking Vision work in `Task.detached`; publish via the
  main actor. `nonisolated(unsafe)` only for genuinely non-Sendable types —
  `CIContext` and `CGImage` are Sendable in this SDK. `AppLogger` is
  defined in `FaceAlterAppApp.swift`.
- Branch per task (`feat/`, `fix/`, `chore/` + slug). PR on the first
  commit; update the same PR afterwards. Never merge a PR except under
  Daniel's explicit scoped grant.
- A failure or out-of-scope problem becomes a GitHub issue (one per
  distinct failure signature, evidence + log excerpt required). Lint
  warnings roll into the standing tech-debt issue.
- No secrets in code, issues, PRs, or chat. No archiving, signing, or
  publishing.
- Verify from files, logs, and the running app — never from summaries.
