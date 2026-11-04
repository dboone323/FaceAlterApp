# Failure handling — from error to issue to PR

## When a gate, build, or test fails

1. Stop. Read the actual log; identify the failing step and the failure
   signature (test name / error class / gate step).
2. Search open GitHub issues for the same signature.
   - **Found:** comment with the new evidence (run date, log excerpt, PR or
     branch link). Do not duplicate the issue.
   - **Not found:** file one issue — `[Problem]` title, `problem` +
     `gate-failure` labels; body: the exact command run, the failing step, a
     log excerpt, and a link to the PR or branch.
3. Warnings are different: lint warnings update the single standing
   `tech-debt` issue. They never spawn new issues. (Swift compiler warnings
   are not lint warnings — the bar is zero, and a new one is a gate failure.)
4. Report the failure as-is. Never weaken, skip, or gate a test to get green.

## Classification

- **Test failure (assertion):** a real signal until proven flaky. Flaky means:
  the same test passes solo twice and fails in the suite, with timings
  recorded in the issue.
- **Parallel-run contamination:** if another project's test suite was running
  on the same Mac at the same time, suspect contamination first — on
  2026-10-20 an ApexAgent `xctest` crash (EXC_BREAKPOINT in ApexCLIRouter)
  was misattributed to this app's UI tests. Check
  `~/Library/Logs/DiagnosticReports/` timestamps and confirm which process
  the crash report belongs to before filing anything.
- **Log errors with zero failed tests:** still a failure. Counts are not the
  log — file it.
- **Environment failure (network, credentials, toolchain):** name the layer
  that failed. One bounded retry at most, then report; never retry in a loop.
- **Blocked harness / tooling:** files as its own `[Problem]`.

## Triage

- **now** — blocks a merge or a deadline.
- **next** — scheduled this cycle.
- **backlog** — everything else.

WIP limits: max 3 active fix branches, about 5 open PRs. At the limit,
finishing work outranks starting new work.

## Follow-ups

A new problem found while reviewing or verifying a fix becomes a NEW issue
labeled `follow-up`, linked to the original issue. The current PR's scope
does not grow.
