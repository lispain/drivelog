# Drive Log acceptance criteria

## Current task: 자동 경유지 진입 확인 우선 전환 (2027-01-01 KST)
- Base 30721e7 (0.8.46/273), test 0.8.47/274. 자동 경유지에서 실제 분기 진입 또는 검증한 같은 고속화도로 접근 구간의 raw 폰 GPS, 서로 다른 신선한 시각 2회, 위치 정확도·진행방향·진행 거리 및 활성 차량 목적지 일치가 확인될 때만 사용 설정 최대 거리 안에서 조기 전환. 기존 근접 반경은 안전 폴백, 수동 경유지·휴게소·일괄 전송 불변. 지도 및 차량의 경로 동일성을 보장하지 않음.
- 개인정보 없는 근접 반경과 조기 전환 로그. 회귀: 중복 시각, 반대방향, 평행로, GPS 부정확/오래됨, 수동 정차지 이후 경계, 재탐색 불일치, 지도 매칭 실패, 설정 범위, 이전 경유지/루프. 실제 iOS CI·IPA 및 SideStore 검증, 실차 확인 별도.

## Current task: 통행료 0원 표시 (2027-01-01 KST)
- Base 443290c (0.8.44/271), test 0.8.45/272. 표시 경로의 명시적 지도 통행료 0원만 전기차도 0원으로 표시, SDK 재조회 생략 및 불일치 경고 제거. 미확인/유료 경로는 기존 동일 경로 및 할인 검증 유지. 재검증 경로 요금 누락 시 원래 경로 요금 대입 금지. 원래 경로 표시 시 지도 요금과 차량 경로 불확실 구분. 경유지/차량 전송/BLE/실시간 톨게이트 불변.
- 회귀: 명시 0/미확인/유료/원본과 재검증 요금 분리. iOS CI 및 실제 IPA·소스 검증, 실기기 별도.

## Current task: 차량 ETA 우선 (2027-01-01 KST)
- Base 97c6999 (0.8.43/270), test 0.8.44/271. 신선하고 현재 전송된 정차지와 일치하는 차량 ETA·거리 + 동일 제공자의 남은 경로 구간별 시간·거리. 최종 목적지 단계는 차량 ETA 직접 사용. 이전 정차지·캐시·미전송·불명확 구간은 기존 지도 ETA로 대체하고 출처 표시. 후속 구간 중복 합산 금지; 기존 지도 경로, BLE 수집·전송·자동전환 정책 불변.
- 경로 이탈 제보: 차량이 제안 경로를 따를 확률 우선. 긴 이름 있는 고속화도로의 초반·주요 진출 전 본선에 검증된 보호 핀, 기존 수동/자동 핀으로 충족 시 중복 금지, 최대 10개·기존 재검증/근접 전환 유지. 단일 공급자·불완전 검증은 불확실 표시, 차량 경로 일치 보장 금지. 기존 활성 주행/경유지 자동전환 자체 변경 없음.
- 대시보드 목적지 없음·로딩·BLE 단독 카드도 기존 TBT 카드와 같은 186pt 영역을 예약. 속도계·FSD/단속 배지·배터리·하단 위치 유지, 편집기 동일 상수.
- 회귀: 구간 합산/누락/경계/신선도/직접 도착/일치 실패. 순차 자체 검수 및 iOS CI; 실차 확인 별도.

## Current task: FSD 마지막 확인 배지 (2027-01-01 KST)
- Base 0a6f422 (0.8.42/269), target test 0.8.43/270. 사용자가 승인한 대시보드 표시 개선만 적용: 신선한 FSD 활성은 기존 초록, 최근 마지막 활성 관측 뒤 데이터 공백은 회색 시계 아이콘과 명시적인 '마지막 FSD 활성', 실제 비활성 보고 또는 P/R/N은 배지 즉시 숨김.
- 과거 활성 표시의 유효 창은 관측 시점부터 최대 120초(기존 배지 상한), 통계만 들어와도 연장 금지. 비활성·비D 확인 후에는 새 활성 확인 없이 되살리지 않음. 접속 공백/미수신은 통계/현재 활성으로 분류하지 않음. 실제 관측 3초 신선도, BLE 수집, 로그/주행분석, 설정의 상세 미확인 상태, 기존 배지 위치·크기 유지.
- 회귀: 신선 활성/누락/타임아웃/명시 비활성/재개/순서 역전/기어 변경/장기 공백/로그 중단. 269 음성 변경 포함, main/Waypoint/차량 제어 변경 없음. 순차 자체 검수, iOS 빌드·IPA·SideStore 및 실제 정차 화면 확인 별도.

## Current task: 과속 경고 8번 여성 음성 (2027-01-01 KST)
- Base 93ee065 (0.8.41/268), target test 0.8.42/269. 선택한 VoxCPM2 8번 고급 내비형 MP3 파일 하나만 앱에 내장하여 고정 과속 경고 문장을 오프라인 재생. 개인정보/실제 인물 샘플/모델/API 키 없음.
- 기존 3음 차임, 4초/20초 반복 기준, 과속 퍼센트·카메라 설정, 진동, 음악 믹싱, 통화 차단 및 안내 종료 음성 유지. 별도 음성 플레이어와 음성 볼륨 적용; 앱 리소스 오류 시 기존 한국어 TTS로 대체. 경고 해제·통화·오디오 경로 변경·유휴 진입 시 과속 음성 정리.
- 선택 파일 SHA256/형식/네이티브 디코딩 검사 및 기존 차임 회귀 유지, iOS 빌드와 IPA 내 리소스 확인. 실제 재생/볼륨/통화 경계 실기기 정차 상태에서 확인 필요. 순차 자체 검수, main/Waypoint/BLE/차량 전송 변경 없음.

## Current task: 표시 경로 기준 통행료 조회 (2027-01-01 KST)
- Base a501510 (0.8.40/267), target test 0.8.41/268. 실기기에서 추천경로 지도는 원래 후보인데 미검증 자동 핀을 포함해 SDK 요금을 조회해 경로 불일치. 원래 후보 표시인 경우 최초 수동 경유지로만 요금을 조회, 실제 검증 재경로 표시인 경우 검증에 사용한 경유지 유지. 차량용 경유지·순서·전송과 지도 경로는 변경 금지.
- 카카오/네이버 유료 후보는 기존 호출 상한 내 다른 우선순위로 한 번 더 대조. 동일 형상·일반 요금·요금소 및 감면 검증 기준을 완화하지 않음. 지도 기준 예상과 실제 차량 경로 불확실성을 구분.
- 운영사 확인으로 공식 위치 후보 데이터의 잘못된 북부 수도권제1순환선 6개 행만 수정. 실제 무안광주선 행 유지, 미확인 호원 좌표 추가하지 않음. SDK 감소 요금이 양수이며 일반 요금보다 작은 경우만 감면 근거 인정.
- 회귀 검사: 원래/재검증 경유지 선택, 미검증 후보의 원래 수동 순서, 실제 묶음 데이터 6개와 무안광주선 대조, 동일/0원 소액 예외. 기존 경로 검증, 실제 iOS CI/IPA/SideStore, 실기기 검증 별도. test만, main/Waypoint/BLE/차량 안내·전송 무변경.

## Current task: 전기차 통행료 2027 검증 개선 (2027-01-01 KST)
- Base 61a5820 (0.8.38/265), target test 0.8.40/267 (266 SDK 오류 코드 Optional 처리 보완). Actual user observed identical-route SDK EV 30% discount while 2027 national expressway rate is 20%, and another candidate was unavailable. Treat SDK amount as quote, not verified current tariff.
- Make toll-only SDK initialization independent of map choice using the SDK's existing init state and key; no guidance start/stop/change or vehicle commands. Explain unavailable reasons, allow bounded retry after temporary initialization/cancellation; no guessing for mismatched routes.
- Match complete selected path and both fuel quotes; verify original/merged waypoints and gate order. On 2027 national expressways only calculate law-based estimate when official tollgate identity, road evidence, and positive charge coverage reconcile. Unknown or mixed charge => no exact current total. No blanket multiplier to aggregate SDK/REST toll. Keep live SDK amount labeled as rate-unverified.
- Synthetic tests for historical 30%, current 20%, unknown/mixed/zero, duplicates and dates; actual iOS build, IPA and source-test verification. Actual SDK on-device semantics and outside-verified eligibility remain unproven. No main/Waypoint/logbook/BLE/current guidance changes.

## Current task: 미연결 상태의 저장 경로 카드 보호 (2026-12-31 KST)
- Base 4feef4c (0.8.36/263), target test 0.8.38/265 (264 iOS SDK 날짜 Optional 컴파일 오류 보완). 이전에 저장한 자동 전환 경로는 실제 차량 안내/최근 주행 연속에 대한 증거가 없으면 대시보드와 최종 상세에서 숨김. 취소 없이 보존, 현재 앱에서 명시적으로 설정한 경로와 실제 주행 중 일시 BLE 공백 유지. 도착·종료·접힘 래치 우회 방지.
- 주행 확인 전 저장 경로의 불필요 재탐색·자동 재전송/전환 방지; 일단 차량 목적지 일치 확인 시 정상 복귀. 차계부·휴게소 실제 정차·BLE 수집 및 main은 변경하지 않는다.
- Synthetic policy gates, full CI, IPA and source validation; actual drive verification pending.
- 추가 승인 (23:55 KST): 카카오 공식 SDK 전기차/하이패스 설정을 사용해 독립 경로 조회에서 선택 경로와 형상이 일치할 때만 예상 통행료 표시. 일반차/전기차 동일 경로 비교로 SDK 차이만 표현; 차이 없는 경우 할인 여부 미확인. 네이버 경로를 카카오 대체 경로로 바꾸지 않는다. 실제 주행에서는 현재 SDK 경로의 요금소별 위치·예상 요금만 수동 조작 없이 표시, 실제 결제금액 아님. 모호하거나 누락되면 미확인/숨김, 차량 안내 세션과 차계부 수정 금지.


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

