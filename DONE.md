# Drive Log acceptance criteria

## Current task: 경유지 최소화·휴게소 정규화 및 실제 방문 (2026-12-31 KST)
- Base c40315f (0.8.35/262), test only. Target 0.8.36/263; Korean commit/release notes, no main/Waypoint, no work-logbook or BLE read changes.
- Minimize generated pins using bounded provider revalidation; never delete manual/real stops, retain last verified route and explicit uncertainty. No Tesla exact-route guarantee.
- Deduplicate facility aliases with direction/identity evidence, distinct opposing facilities, no false zero when data unmatched/partial; rest-only filter available even before highway.
- Active auto route A passed, B sent, C, D: H between C/D inserts B,C,H,D preserving B acknowledgement, index/retry, group and settings; stale/ambiguous/double tap safe; no mainline proximity skip. Preserve batch/manual/logbook behavior.
- Reuse provider leg boundaries (Kakao sections, ordered Naver projection); bounded single in-flight requests and cache reuse. Pure synthetic tests, native build/IPA/SideStore checks, real device still pending.

## Current task: prefetch and reuse full route detail (2026-12-31 KST)
- Base test 8d7c64f (0.8.34/261); target 0.8.35/262. On an active auto-switch journey, prepare the full remaining route at start/restore/step change, retain same-plan in-memory detail across panel close/tab/background, and reuse the exact provider response for final ETA. Never display a different step/group/provider as current.
- Keep one in-flight request per plan; cancel obsolete task and guard results by identity/generation. Hidden refresh at 5min or bounded off-route detection; visible refresh bounded by time/movement. Failure retains matching prior detail with explicit status, no false empty/complete or silent selected-provider fallback. Preserve legacy fallback and current live SDK/vehicle transitions.
- Use native multi-waypoint provider limits (Kakao POST up to 30, NAVER Directions15 up to 15); chunk only beyond limits. No raw locations/keys in diagnostics. Rest/charger lookup off the critical path, deferred until panel opens.
- Synthetic policy/ordering/fallback tests and native CI; actual iPhone latency and road behavior separately pending. Sequential review only, no main/Waypoint changes.

## Current task: bounded BLE read recovery (2026-12-31 KST)
- Base test 47c9140 (0.8.33/260); target 0.8.34/261. Real logs: compression OFF 3.6% primary failure, 14.3s max gap with a reconnect, ON 2.3%, 7.4s max; differing drives are not a controlled proof.
- Keep serial authenticated telemetry, prioritize fresh DriveState; pace normal driving reads and retry a missed response promptly with bounded adaptive deadlines based on actual successful RTTs, avoiding tight retry/reconnect loops. Preserve three-failure recovery, stationary behavior and destination priority.
- Defer nonessential and temporarily non-overdue auxiliary reads during recovery; bounded age override preserves charge/location. Keep known-working compressed mode unless explicit fault/decode failure; fallback remains for unproven firmware. No new read categories or vehicle commands.
- Keep FSD 3s freshness, immediate explicit inactive/unknown and trip accounting unchanged. Record aggregate latency, elapsed failure and cause without coordinates or wire bytes. Synthetic regression tests, native build and real passive observation separate; sequential self-review only; main/Waypoint untouched.

## Current task: provider-specific route guidance icons (2026-12-31 KST)
- Base test e9bdadb (0.8.32/259); target test 0.8.33/260. Naver Directions 5/15 guide types must not enter Kakao REST/KNRGCode mapping. Source: https://api.ncloud-docs.com/docs/application-maps-directions5 and https://api.ncloud-docs.com/docs/application-maps-directions15.
- Normalize every documented Naver maneuver into an explicit shared display symbol before creating a route step; preserve it through full-detail concatenation, timeline, current/next guidance and render keys. Keep Kakao SDK and REST behavior unchanged. Unknown/missing Naver code: neutral symbol instead of guessed direction; preserve provider instructions.
- Include meaningful grade-separated/merge/road transition/roundabout guidance even when the text lacks old Kakao keywords. Preserve prior straight/arrival/waypoint filtering.
- Gates: all documented code families and collisions tested, native build/IPA/feed verified; physical iPhone visual test pending; sequential self-review (independent QA unavailable). Main, vehicle commands, BLE and route selection untouched.

## Current task: route comparison map viewport (2026-12-31 KST)
- Base test 4f58fc2 (0.8.30/257); target test 0.8.32/259 (258 failed smoke compile; CoreGraphics import added).
- All displayed paths, pins and final destination must fit the actual visible map with symmetric padding and centered geometry on sheet opening, map load and size changes. SDK-internal camera events must not disable fitting; genuine user gestures must cancel automatic retries. Explicit full-route reset remains available.
- Check projected on-screen bounds after fit; bounded correction only, no route-planning, vehicle control, BLE, provider requests or main changes. No actual route data in tests.
- Gates: synthetic viewport regression, native CI, published IPA/feed verification, physical iPhone preview (pending), sequential self-review (independent reviewer unavailable).

Copy/update the task-specific section for every meaningful task. Use **PENDING**, **PASS**, **FAIL**, **BLOCKED**, or **N/A** (with reason). A claim of PASS requires evidence. Do not mark an unavailable real-device test as PASS.

## Current task: branch-driven automatic waypoint selection (2026-12-31 KST)
- Base: test `5c8caacbcd5f2b644e8ef4c043e2c04f3373da37` (0.8.26/253); target 0.8.27/254. User approved criteria table + safety cap.
- Criteria: no distance gate; identical route = no pins at any distance; divergent branches get pins regardless of distance; long divergent segments filled at ~15km spacing; auto cap 10, longest branches first, uncovered branches stay unverified; no safe point = no forced pin, unverified notice.
- Verification: shape/time mismatch on any candidate (not only FREE) adds a detour pin at the largest deviation and re-verifies, up to 6 attempts; partial pins + unverified label retained on failure.
- Gates: CI build pending until observed; real-car test BLOCKED until passive road test. main untouched, no IPA requested.

## Previous task: FSD freshness, BLE reliability and diagnostic follow-up (2026-12-31 KST)
- Base: test `7c496072cc6c0a443ba195f900ae3f813612c4a7` (0.8.25/252); Pickle confirmed handoff. Preserve prior badge style/layout, short divergent waypoint fixes and main. Target test 0.8.26/253 if build/release verified.
- FSD: distinguish fresh active, explicit inactive and unknown/stale; never present stale active as confirmed, preserve last observation timestamp, reset/recover promptly on session changes, avoid counting missing intervals as inactive or active. Synthetic tests for missing field, timeout, recovery, explicit off and stale/trip accounting. Retain the existing green active badge layout, provide concise unknown indication.
- BLE: bound auxiliary probing and adaptive recovery, avoid overlapping or disruptive requests; primary drive sample first, isolate parse failures and diagnose gaps. No new vehicle commands, no raw identifiers or coordinates in diagnostic output.
- Profile/camera: decode Field 21 structure safely (known monthly statistics rather than profile), report bounded redacted field shape and keyed fingerprints for unknown fields. Expand supported read-only diagnostics only when evidence and budget permit; label correlation as unverified. No driver interaction while moving.
- Navigation: review duplicate journey generation and existing branch waypoint changes; fix demonstrably stale requests. User additionally requested review of the whole automatic waypoint selection, including visibly divergent free-road routes with zero pins. Retain meaningful safe route-specific pins when verification cannot recreate the entire path, clearly distinguish unverified from verified and do not misrepresent or guarantee Tesla route; preserve manual stops, ordering, caps and safe branch arrival guards. Final ETA reuses actual selected route provider and priority through route changes/restart; do not silently fall back to another provider for a selected route.
- Gates: implementation, synthetic tests, native CI, matching IPA/version/build, release/feed verification, independent QA, physical vehicle observation (BLOCKED until passive road test). No main/source-main changes. All gates PENDING unless evidence recorded.

## Previous task: Assisted Driving badge green restore + top bar removal with TBT pulled up (2026-12-31 KST)
- Outcome: `Assisted Driving` badge colour is restored to the 0.8.23 green style (text `DriveTheme.green`, capsule `DriveTheme.green.opacity(0.12)`); the 0.8.24 badge layout-editor item/overlay stays. The dashboard top status row (`● 연결됨 · 기록 중 · 카카오 단속 안내 중` + `■ 기록 중지`) is removed and the TBT card + black detail bar move up to directly below the Dynamic Island (topPadding 4pt). Everything from the speed cluster down (gauge, battery row, trip summary, lane arrows, speed-limit sign, Assisted Driving badge) keeps its previous screen Y: a 24pt `DashboardStatusLineSpacer` fills the removed status row's height below the card (old 4 + 24 + 10 + card + 10 = new 4 + card + 10 + 24 + 10).
- Scope: `Dashboard.swift` (remove status row/stop button + spacer), `DashboardChrome.swift` (badge back to green, drop unused status-line views, add `DashboardStatusLineSpacer`), `GuideLayoutEditor.swift` (backdrop mirrors the new layout with the same spacer; gauge frame unchanged). `main` untouched; `.github/workflows/build-ipa.yml` not edited (user bumps test to 0.8.25 (252)).
- Starting SHA: test `849ef4ecb1e65d5a5b3f2575f1ecfca31983e2b4`; test version 0.8.24 (251), expected 0.8.25 (252).
- Acceptance: badge green matches 0.8.23; badge editor item still works; top status row/stop button gone; TBT card at top; lower elements' Y unchanged; CI build and Publish app sources (`source-test`) succeed.
- Roles: lead integration and builder; CI evidence pending until observed. No real-device/vehicle observation requested for this UI change.

## Previous task: Assisted Driving badge Tesla blue + layout editor item (2026-12-31 KST)
- Outcome: FSD `Assisted Driving` badge uses the chosen Tesla blue (text `#3B82FF`, capsule `#0E2246`); the dashboard layout editor can select the actual badge, drag/save/reset its position, and the live dashboard renders it at the saved position (default = speed cluster gear-row slot).
- Scope: `DashboardChrome.swift` (badge view + overlay), `DriveUI.swift` (offset keys/metrics/reset), `GuideLayoutEditor.swift` (editor target + sample + drag/save/reset), `Dashboard.swift` (live overlay), `ContentView.swift` (editor hint), `.github/workflows/build-ipa.yml` (test version 0.8.24 (251)). `main` has no Assisted Driving feature and is not changed.
- Starting SHA: test `9142640752659ad72ba0d30237448714d254c816`; test version 0.8.24 (251).
- Acceptance: badge colors match the confirmed third preview; default position unchanged from 0.8.23; drag moves badge inside clamped range; reset returns to default; position persists in UserDefaults; existing editor targets (junction/lane/camera) unchanged; CI build and Publish app sources (`source-test`) succeed.
- Roles: lead integration and builder; CI evidence pending until observed. No real-device/vehicle observation requested for this UI change.

## Previous task: distinguish short route branches (2026-12-31 KST)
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

