import SwiftUI

/// 설정에만 노출하여 운전 중 계기판의 정보 밀도를 늘리지 않는다.
struct FSDTripAnalysisView: View {
    let legs: [TripLeg]
    @State private var selectedID: UUID?
    private var records: [TripLeg] {
        legs.filter { $0.fsdAnalysis != nil || $0.fsdStats != nil }.sorted { $0.startAt > $1.startAt }
    }
    private var selected: TripLeg? { records.first { $0.id == selectedID } ?? records.first }
    private func summary(_ list: [TripLeg]) -> String {
        guard let stats = FSDTripStats.sum(list.compactMap(\.fsdStats)) else { return "관측 없음" }
        return String(format: "%.1f / %.1f km", stats.assistedKm, stats.observedKm)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("오늘 FSD · " + summary(records.filter { Calendar.current.isDateInToday($0.startAt) }))
            Text("이번 달 FSD · " + summary(records.filter { Calendar.current.isDate($0.startAt, equalTo: Date(), toGranularity: .month) }))
            if !records.isEmpty {
                Picker("주행 구간", selection: $selectedID) {
                    Text("최근 구간").tag(UUID?.none)
                    ForEach(Array(records.prefix(30))) { leg in
                        Text(leg.startAt.formatted(date: .abbreviated, time: .shortened)).tag(Optional(leg.id))
                    }
                }
            }
            if let leg = selected, let data = leg.fsdAnalysis {
                Text(String(format: "최장 연속 관측 %.2f km · 상태 전환 %d회", data.longestKm, data.transitions.count))
                bucket("FSD 활성", data.assisted)
                bucket("FSD 비활성", data.inactive)
                if data.points.count >= 2 {
                    Canvas { context, size in
                        let points = data.points
                        guard let minLat = points.map(\.lat).min(), let maxLat = points.map(\.lat).max(),
                              let minLon = points.map(\.lon).min(), let maxLon = points.map(\.lon).max() else { return }
                        let lonScale = max(0.01, cos(minLat * .pi / 180))
                        let scale = min(Double(size.width - 20) / max(0.00001, (maxLon - minLon) * lonScale),
                                        Double(size.height - 20) / max(0.00001, maxLat - minLat))
                        func position(_ p: FSDTripAnalysis.Point) -> CGPoint {
                            CGPoint(x: Double(size.width) / 2 + (p.lon - (minLon + maxLon) / 2) * lonScale * scale,
                                    y: Double(size.height) / 2 - (p.lat - (minLat + maxLat) / 2) * scale)
                        }
                        for i in 1..<points.count where points[i].connected {
                            var path = Path()
                            path.move(to: position(points[i - 1]))
                            path.addLine(to: position(points[i]))
                            let mode = points[i].mode
                            context.stroke(path, with: .color(mode == "assisted" ? Color.green : Color.gray),
                                           style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: mode == "unknown" ? [4, 4] : []))
                        }
                    }.frame(height: 160).accessibilityLabel("주행 경로 형태")
                    Text("경로 형태 · 초록 FSD / 회색 비활성 / 점선 미확인")
                    if data.traceTruncated { Text("경로 저장 최대치 도달 · 일부만 표시") }
                }
                ForEach(Array(data.transitions.suffix(8).enumerated()), id: \.offset) { item in
                    Text(item.element.date.formatted(date: .omitted, time: .standard) + (item.element.active ? " · 활성 관측" : " · 비활성 관측"))
                }
            } else { Text("새 기록부터 상세 분석을 저장합니다.") }
            Text("신선한 BLE 표본만 집계 · 비활성은 수동운전 확정이 아니며 전환은 운전자 개입을 의미하지 않습니다. 전비는 관측된 속도·전력 적분 추정값입니다.")
                .font(.caption)
        }.font(.system(size: 13)).foregroundStyle(DriveTheme.textSecondary)
    }
    private func bucket(_ label: String, _ data: FSDTripAnalysis.Bucket) -> some View {
        Text(label + String(format: " · %.2f km · %.1f분", data.km, data.seconds / 60) +
             (data.efficiency.map { String(format: " · %.0f Wh/km", $0) } ?? " · 전비 미확인"))
    }
}
