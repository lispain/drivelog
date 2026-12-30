# Drive Log progress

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
