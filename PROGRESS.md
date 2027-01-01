# Drive Log progress

## 2027-01-01 KST — 자동 경유지 조기 전환
- Base 30721e7, test 0.8.47/274. 정해진 지도 경로의 분기 고유 접근 구간 및 주요 고속화도로 구간을 미리 검증·저장. 폰 GPS 2회 서로 다른 시각, 전방 진행, 정확도와 정확한 활성 차량 목적지 증거가 충족 시 설정 범위 안에서만 조기 전환. 공유 고속화도로는 신선한 SDK 도로명과 원시 GPS 위치 대조를 추가 요구. 미확인 시 기존 핀 반경, 수동·휴게소·일괄 유지. 진단에 근접기준·조기 전환 사유 기록. 실제 주행과 Tesla 경로 채택은 보장 아님. 순차 자체 검수 및 회귀·iOS 빌드 대기.

## 2027-01-01 KST — 무료 경로 표시 문구 정리
- Base e225537 (0.8.45/272), test 0.8.46/273. 명시적 0원 경로 표시를 "예상 통행료: 0원 (지도 제공자 기준)"으로 간결하게 수정. 272의 SDK 생략·유료/미확인 검증 정책 그대로.

## 2027-01-01 KST — 통행료 0원 표시
- Base 443290c, test 0.8.45/272. 지도 경로의 명시적 0원은 SDK 재조회 필요 없음. 화면 0원 안내 및 원래/재검증 경로 요금 출처 분리, 미확인/유료는 기존 검증 유지. 회귀 케이스 추가, iOS CI 필요.

## 2027-01-01 KST — 차량 ETA 우선
- Base 97c6999, test 0.8.44/271. 현재 전송 정차지와 일치하는 신선한 차량 ETA/거리 + 지도 동일 응답의 후속 구간. 카카오 섹션·네이버 guide 구간 합계 및 경유지 경계 검증, 신뢰 불가 시 지도 ETA, 미조회 시 명시적 추정. 지도/차량/차량+지도 출처 표시. 최종 정차지는 차량 직접 ETA.
- 경로 불일치 제보 및 로그: 최초 주행 시점 로그 없음, 이후 경로 1개 핀 기록 확인. 공급자 차이와 무관하게 긴 고속화도로 초반/진출 전 본선 보호 창 생성, 수동/기존 자동 핀 중복 제외, 지점 안전성·경로 형상/ETA/요금 재검증 및 근접 자동전환 기존 규칙 사용. 실제 차량 경로 검증 불가.
- 목적지 없음/로딩/안내 전 상태의 영역 높이를 현재 TBT 카드 186pt와 동일하게 고정. 계기판·오버레이 및 편집기 위치 유지.
- ETA 회귀를 기존 RouteDetailSmoke에 추가. Linux Swift/Xcode 없음; native CI 필요. main/Waypoint 불변.

## 2027-01-01 KST — FSD 마지막 확인 배지 (0.8.43/270)
- 기존 3초 신선도와 진단 공백/통계 판정 그대로 유지. 마지막 활성만 최대 120초까지 회색 시계 배지 '마지막 FSD 활성' 표시, 활성 데이터가 오면 초록 복귀. 명시적 비활성/비D/기록 중단/120초 초과 시 과거 배지 제거, 통계만 갱신되거나 D 복귀해도 되살리지 않음.
- 신선한 실제 FSD report 이외에는 활성/주행 통계로 계산하지 않음. UI 면적과 위치 편집, 기존 설정 상세 및 269 음성 유지. 누락/재개/비활성/기어/만료 smoke 케이스 추가. 순차 코드 검수, CI·IPA 및 실기기 정차 화면 확인 대기.

## 2027-01-01 KST — 과속 경고 8번 여성 음성 (0.8.42/269)
- VoxCPM2 공식 데모에서 참조 음성 없이 생성한 한국어 원본 합성 음성 8번(고급 내비형), 사용자가 선택. 동일 MP3 파일(52,652 bytes)을 내장. 음원 출처/모델 라이선스 README 기록, 실행 중 네트워크 호출 없음.
- 기존 차임과 별도 음성 플레이어·음성 볼륨, 파일 오류 시 독립 한국어 TTS fallback; 경고 해제/통화/오디오 변경/유휴 정리. 차임/판정/반복 간격 및 일반 안내 유지. SHA256 및 macOS 네이티브 디코딩 회귀 추가, iOS CI 및 패키지 확인 대기.
- 순차 자체 검수; 실제 iPhone에서 정차 상태 음성 재생·통화/볼륨 검증 필요. main/Waypoint 변경 없음.

## 2027-01-01 KST — 지도 경로 기준 요금 조회 (0.8.41/268)
- 267 실기기: 미검증 분기 핀을 넣고 SDK 재조회하나 지도는 원래 후보를 표시. 원래/검증 재경로 출처 구분하여 요금 조회 경유지를 맞춤. 네이버와 카카오 유료 후보 모두 최대 한 번 대안 우선순위 시도, 동일 경로 검증 유지. 실제 차량 전송 경유지와 안내 불변.
- 북부 수도권제1순환선 6개 공식 위치 행의 잘못된 노선 번호/명칭만 운영사와 서울시 출처 대조 수정, 다른 600 행 유지. SDK 할인 근거는 양수 감소 금액만. 회귀 케이스 추가. 순차 코드 검수 및 CI, 실기기 재확인 대기.

## 2027-01-01 KST — 요금 조회 SDK 오류 코드 처리 (0.8.40/267)
- 266: 회귀 검사 13개 통과, iOS 빌드에서 KNError 코드의 Int 변환 Optional 처리 오류. 누락/비정수 오류 코드는 -1로 안전하게 표시하고 나머지 변경 없음. CI 및 리소스 확인 대기.

## 2027-01-01 KST — 전기차 통행료 요율 검증 및 조회 보완 (0.8.39/266)
- Base 61a5820/265. 실기기에서 SDK 30% 요율과 경로 후보 미확인 확인. 지도 종류와 독립적인 SDK 초기화, 조회 단계별 안전한 이유, 선택 후보와 동일 경로 대조, 네이버 경로의 제한적 대안 요청, 일시 실패 수동 재조회. 활성 차량 안내·경고·BLE 불변.
- 공식 한국도로공사 영업소 위치 RDF(382건 중 전국 고속국도 번호 대조 350개 후보, CC0 공개 카탈로그)를 묶고 이름·좌표·도로명 및 양쪽 요금소 순서/합계까지 확인. 기존 SDK 30% 의심 표시, 2027년 20% 정책 추정은 모든 유료 요금소가 확인된 때만 총액 표시. 혼합/누락/모호한 구간 미확인, 개별 통과 SDK 원본은 요율 미확인. 실제 결제와 구별.
- 출처: https://data.ex.co.kr/link/locationinfoUnit/download ; https://data.edmgr.kr/dataView.do?id=ex_788 (CC0, 기준일/가동/감면 여부 없음); https://www.ex.co.kr/portal/biz/highwayGuide/routeInfoN.do ; https://www.law.go.kr/lsLinkCommonInfo.do?lsJoLnkSeq=1016740219 . 실제 등록된 전기차 전용 하이패스 조건. 도로별 비공개 요금표·실차 단말 청구는 별도.
- SDK 공식 헤더 및 API 문서 read-only 독립 검토. Swift smoke/CI, IPA/source-test 및 새 데이터 리소스 패키징 확인 대기.

## 2027-01-01 KST — 요금소 GPS 날짜 누락 처리 (0.8.38/265)
- 264의 회귀 검사 13개 통과, iOS 빌드는 SDK GPS timestamp Optional 오류로 실패. 누락 또는 만료된 시간의 요금소 표시만 생략하도록 수정. 원본과 후보 파일의 Git diff 검수 결과 이 한 곳 외 변경 없음. CI 재확인 대기.

## 2026-12-31 KST — 저장 경로의 미연결 대시보드 표시 수정 (0.8.37/264)
- Base 4feef4c. 저장된 자동 경유지 목록 자체를 주행 증거로 삼지 않고, 신뢰할 수 있는 차량 안내 또는 실제 진행 중 주행으로만 표시. 이전 경로는 취소할 수 있도록 보존하고, 오래된 미연결 경로의 재탐색·재전송·조기 전환을 보류.
- 현재 실행에서 실제 전송 성공한 주행과 짧은 BLE 공백, 휴게소 실제 정차 후 전환 유지. 도착·접힘·종료 상태를 덮어쓰지 않음.
- 카카오 SDK의 전기차·하이패스 설정과 일반 설정을 동일 경로에 한해 비교하고, 미확인 경로에는 추정 할인율을 적용하지 않음. 현재 SDK 주경로의 요금소 예상 금액 및 통과 표시를 GPS 확인 후 제공. 2027년 실제 할인 금액은 실기기 대조 필요.
- 합성 회귀 테스트, 코드 검수; CI 및 SideStore 검증 대기, 실제 iPhone/차량 확인 별도.

## 2026-12-31 KST — 최소 경유지·휴게소 경로 순서 개선 (0.8.36/263)
- Base c40315f. 자동 분기 핀의 15km 강제 보강 제거, 실제 경로 이탈·필수 분기 위주 재검증 및 검증된 여분 핀 제거. 기존 수동 정차지는 그대로 유지.
- 남은 경로의 순서가 검증된 휴게소만 현재 자동전환 그룹에 삽입. 이미 전송한 경유지·재시도·기존 기록과 차계부 양식 유지, 실제 휴게소 정차 후 다음 안내. 모호한 경로/중복/옛 팝업은 거부.
- 경로 상세 휴게소 필터는 출발 전부터 사용 가능. 이름·거리 표시 개선, 동일 시설과 데이터 미확인 처리 개선, 겹친 경로 요청 및 중복 휴게소 조회 방지.
- 합성 회귀 테스트 추가; iOS CI/IPA/SideStore 검증은 이후 확인. 실차 검증 필요. Main/Waypoint/차계부 양식/BLE 수집 변경 없음.

## 2026-12-31 KST — full route detail cache and ETA sharing (0.8.35/262)
- Base 8d7c64f. Active auto-switch journey prefetches a single in-memory full-route snapshot; ETA and maneuver list share the response and provider. Dashboard visibility no longer invalidates the cache or cancels valid requests. Hidden refresh 5min or bounded deviation; visible refresh on movement/time/deviation. Same-plan refresh failure retains marked last result; new journey/remaining stop index cancels previous task and resets.
- Use Kakao multi-waypoint POST for 6–30 vias and NAVER Directions15 for 6–15; split only beyond provider limits. Rest/charger enrichment deferred until panel visible. Live SDK/TBT, navigation commands, BLE, main untouched.
- Synthetic request/refresh policy checks extended; native CI and actual iPhone/road verification pending. Sequential self-review, not independent QA.

## 2026-12-31 KST — BLE read recovery (0.8.34/261)
- Base 47c9140. Compared real driving windows: known compressed replies were more reliable in this sample, but route/conditions differ. Implemented 0.65/0.85s driving cadence, 0.12s minimum quiet gap, bounded rolling RTT-based deadlines (2–4s) and faster first missed-read retry; retain 3 consecutive failures before session recovery.
- Defer auxiliary categories during instability with overdue override. Explicit compression faults/decode errors still permit fallback; generic timeouts alone no longer disable previously verified compression. Add aggregated response latency and timeout counts, no raw identifiers. FSD freshness/accounting, destination sending, main untouched.
- Added synthetic policy regressions; native CI and passive real-vehicle observation pending. Sequential self-review only.

## 2026-12-31 KST — NAVER route guide icons (0.8.33/260)
- Base e9bdadb. Naver Directions 5/15 uses separate numeric type semantics; raw Naver types previously reached Kakao's icon mapping, causing wrong arrows and roundabouts. Map all published Naver type codes to explicit shared symbols; propagate symbols across concatenated route, route detail and guide publishing. Unknown codes get a neutral icon. Include grade-separated entries, ramps and merges without relying on Kakao text keyword filter.
- All published code families covered by synthetic smoke fixture. Existing Kakao SDK/REST logic, route requests, ETA, vehicle commands and main unchanged. Native CI and physical iPhone visual verification pending.

## 2026-12-31 KST — Route popup viewport (0.8.32/259)
- Base 4f58fc2. Naver fit now waits for actual SDK viewport, refits after load/resize, distinguishes gesture from SDK camera changes, checks projected bounds and applies bounded correction. Layer menu has full-route reset.
- Tests added for clipping, centering, resize, zoom, invalid bounds; native CI and real iPhone visual check pending. main and route planning untouched.
- Build 258 failed the viewport smoke compile before Xcode: Foundation alone did not expose CGRect helpers on macOS. Added explicit conditional CoreGraphics imports in production helper and smoke test; no test weakening. Build 259 pending.

## 2026-12-31 KST — branch-driven automatic waypoint selection (0.8.27)
- Base test 5c8caac (0.8.26/253). Removed 10km gate, distance-based pin counts and wanted fill; pin count now derives from divergent branch count/length with safety cap 10 (longest branches first, uncovered = unverified). Identical routes: no pins at any distance. Long divergent segments filled at ~15km spacing.
- Shape/time verification mismatch on RECOMMEND/TIME/FREE now adds a detour pin at the largest deviation and re-verifies (max 6 attempts), generalizing the FREE toll-detour logic; partial pins + unverified label retained on failure. FREE toll verification kept; FREE gap fill removed.
- Supplement: short/close branches detected at 35m separation / 60m length (elevated vs surface, main vs side road, ramps); pins prefer the middle of the unique segment away from split/merge ends; repeated deviation at the same segment relocates the nearest pin instead of adding endlessly (6 revalidation attempts max, cap 10 pins).
- main untouched; no IPA requested. CI and passive real-car verification pending.

## 2026-12-31 KST — BLE reliability + FSD telemetry freshness + probe diagnostics
- Handoff confirmed by Pickle; base test `7c496072cc6c0a443ba195f900ae3f813612c4a7`, target 0.8.26/253. Existing green badge layout, short branch waypoint logic and main retained.
- Implemented serial receive snapshot and frame validation, driving recovery threshold and compressed-to-plain fallback, essential telemetry priority and per-category bounded optional probe retry. FSD status now distinguishes confirmed active/inactive from unavailable; gap and recovery diagnostics, historical statistics and accounting boundaries.
- Added privacy-preserving nested wire-shape profiling and experimental candidate correlation; known statistics are not treated as profile. Kakao late journey completion cannot clear or install a stale guide; (the redacted log does not establish true duplicate same-destination requests).
- Reworked waypoint sampling, branch coverage and partial pin retention, unknown toll handling and explicit unverified send labels; actual provider/priority persisted per selected route for all ETA refreshes without silent fallback. Added synthetic waypoint geometry, provider policy, BLE recovery, profile and FSD regression tests. Independent source/diff/UI role review PASS (no concrete blocker); `git diff --check` and workflow YAML structure PASS. Swift/Xcode missing here, so smoke execution, matching native CI, release/feed and passive real-vehicle tests remain pending.

## 2026-12-31 KST — Assisted Driving badge green restore + top status row removed, TBT pulled up
- Base: test 849ef4ecb1e65d5a5b3f2575f1ecfca31983e2b4 (0.8.24 (251)); expected 0.8.25 (252), version bump left to the user in `build-ipa.yml`.
- Implemented: `AssistedDrivingBadge` back to the 0.8.23 green style (`DriveTheme.green` text, `DriveTheme.green.opacity(0.12)` capsule) while keeping the 0.8.24 offset overlay + layout-editor item; removed the dashboard status row + `기록 중지` button and its now-unused views; added `DashboardStatusLineSpacer` (24pt) below the TBT card so the speed cluster and everything under it keep the exact previous Y; layout-editor backdrop mirrors the same layout (gauge frame unchanged).
- `main` untouched; no Swift compiler in this workspace; CI build and Publish app sources pending.

## 2026-12-31 KST — Assisted Driving badge colour + layout editor item
- Base: test 9142640752659ad72ba0d30237448714d254c816 (0.8.23 (250)); planned 0.8.24 (251).
- Implemented: Tesla-blue badge (text #3B82FF, capsule #0E2246), badge extracted from the speed cluster gear row into an offset overlay driven by UserDefaults keys, new `assistedDriving` target in the dashboard layout editor (sample, tap-confirm, drag, save, reset to default), hint text updates.
- `main` has no Assisted Driving code and stays untouched.
- No Swift compiler in this workspace; CI build and Publish app sources pending.

## 2026-12-31 KST — short route branch waypoints
- Base: test 3cc88b1263a5c85b27f9869775875c150074d21e; planned 0.8.23 (250).
- Implemented: pairwise segment-based route comparison, short divergence priority, candidate coverage ranking, requery shape verification, optional per-stop GPS arrival radius and fallback warning.
- Added standalone synthetic geometry/arrival regression to macOS build workflow.
- Independent source review completed; candidate coverage ranking addressed. No Swift compiler in this workspace; CI pending. Actual sequential Tesla rerouting and vehicle behavior unverified.
- Manual waypoint settings, existing BLE and accounting untouched. Release/feed not requested in current task; do not publish without verified IPA.
