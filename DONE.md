# Drive Log acceptance criteria

Copy/update the task-specific section for every meaningful task. Use **PENDING**, **PASS**, **FAIL**, **BLOCKED**, or **N/A** (with reason). A claim of PASS requires evidence. Do not mark an unavailable real-device test as PASS.

## Current task: distinguish short route branches (2026-12-31 KST)
- Outcome: choose automatic pins on route-specific branches, including short initial differences; do not discard branch pins before the branch is reached.
- Scope: route geometry, automatic candidate selection, provider shape verification, per-stop branch arrival guard, regression smoke tests, test CI. Do not change pin design, provider credentials, manual waypoint settings, accounting or BLE polling.
- Starting SHA: 3cc88b1263a5c85b27f9869775875c150074d21e; planned test version 0.8.23 (250).
- Acceptance: pairwise segment-based comparison avoids false differences from sparse points and detects short branches even with a third overlapping route; pins prioritized before rejoin, within caps and away from turns; time and geometry recheck, no false verified claim when missing branch pins; persisted optional arrival radius applies only to automatic branch pins with fresh accurate GPS; old/manual stops retain existing behavior. Synthetic tests cover route shape and early-switch guards.
- Roles: lead integration and builder; architect/helper writer, independent QA review. CI and real device evidence pending until observed.
- Manual acceptance: stationary route previews for alternatives, then passive vehicle observation with supervision; Tesla route is never guaranteed. Distribution only after requested and verified.

## Template for next task
- Outcome (user-visible): 
- Scope / out of scope:
- Target branch and starting SHA:
- Expected version/build (if distribution requested):
- Assigned roles / write ownership:
- Risks and required manual tests:

| Gate | Expected evidence | Status |
|---|---|---|
| Requirements | Explicit outcomes and edge cases | PENDING |
| Implementation | Focused diff; no regressions, leaks or unrelated edits | PENDING |
| Smoke/regression tests | Actual commands, exit status and logs | PENDING |
| Native UI | Relevant simulator/device screenshots, interaction checks | PENDING |
| iPhone build | Matching Actions run and successful xcodebuild | PENDING |
| IPA | Package exists; bundle ID, version/build and size verified | PENDING |
| Authorized test release | Published tag and correct downloadable IPA | PENDING |
| SideStore source | source-test/source.json matches release; retrieval and schema checked | PENDING |
| Real device / vehicle | Required observations from safe, passive test or stated BLOCKED | PENDING |
| Independent QA | Findings resolved or explicitly reported, with evidence | PENDING |

For non-distribution or docs-only work mark only genuinely irrelevant gates N/A with a reason. CI passing is not evidence of device functionality. Release/feed checks apply when deployment is requested; do not publish merely to close this template. Keep a final summary with commit/run/release/feed references and open limitations.

