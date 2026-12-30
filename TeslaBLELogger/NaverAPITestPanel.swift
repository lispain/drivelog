import SwiftUI

/// Tests each REST endpoint directly without fallback, using only fixed public sample locations.
struct NaverAPITestPanel: View {
    let credentials: NaverMapsCredentials
    @State private var results: [String: String] = [:]
    @State private var testTask: Task<Void, Never>?
    @State private var running = false
    @State private var generation = UUID()
    private let names = ["경로 탐색", "주소 검색", "좌표 → 주소 변환"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveTextButton(title: running ? "네이버 API 확인 중…" : "네이버 API 연결 테스트",
                            enabled: credentials.ready && !running) { start() }
            if !results.isEmpty || running {
                ForEach(names, id: \.self) { name in
                    HStack {
                        Text(name)
                        Spacer()
                        Text(results[name] ?? "대기")
                            .foregroundStyle(results[name] == "정상" ? DriveTheme.green : DriveTheme.textSecondary)
                    }.font(.caption)
                }
                Text("고정 예시 위치로 API별 1회 호출 · 카카오 대체 없이 검사")
                    .font(.caption).foregroundStyle(DriveTheme.textSecondary)
            }
        }
        .onChange(of: credentials.id) { _ in reset() }
        .onChange(of: credentials.secret) { _ in reset() }
        .onDisappear { reset() }
    }

    private func reset() {
        generation = UUID()
        testTask?.cancel()
        testTask = nil
        results = [:]
        running = false
    }

    private func start() {
        reset()
        running = true
        let token = generation
        let key = credentials
        testTask = Task { @MainActor in
            func check(_ name: String, _ body: () async throws -> Void) async {
                guard !Task.isCancelled, token == generation else { return }
                let result: String
                do {
                    try await body()
                    result = "정상"
                } catch {
                    result = (error as? NaverMapsService.Failure)?.message ?? "요청 실패"
                }
                guard !Task.isCancelled, token == generation else { return }
                results[name] = result
            }
            // Public landmark sample only; do not send the user's position or vehicle state.
            await check(names[0]) {
                let goal = DestinationPlace(name: "서울역", roadAddress: "", lotAddress: "",
                                            latitude: 37.5547, longitude: 126.9707)
                _ = try await NaverMapsService.direction(originLat: 37.5663, originLon: 126.9779,
                   waypoints: [], final: goal, credentials: key, priority: "RECOMMEND", avoid: nil)
            }
            await check(names[1]) {
                _ = try await NaverMapsService.geocode("서울특별시 중구 세종대로 110", credentials: key)
            }
            await check(names[2]) {
                _ = try await NaverMapsService.reverseAddress(lat: 37.5663, lon: 126.9779, credentials: key)
            }
            if token == generation { running = false; testTask = nil }
        }
    }
}
