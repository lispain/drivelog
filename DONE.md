# Drive Log acceptance criteria

Copy/update the task-specific section for every meaningful task. Use **PENDING**, **PASS**, **FAIL**, **BLOCKED**, or **N/A** (with reason). A claim of PASS requires evidence. Do not mark an unavailable real-device test as PASS.

## Current task: establish development-team workflow (2026-12-31 KST)
- Outcome: add the four role skills and shared lead rules to test; preserve all app, build, and publishing code.
- Scope: AGENTS.md, DONE.md, PROGRESS.md and four role SKILL.md files only. No new app version or release requested by this task.
- Acceptance: exactly these seven documentation files added; each skill has valid name/description front matter and focused instructions; existing test/CI, main, and source branches unchanged; test branch receives a non-force commit.
- Evidence: lead must verify the remote diff and branch after push. No app rebuild needed for a documentation-only change. Existing app build/release is tracked separately.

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
