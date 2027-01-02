import SwiftUI
import WidgetKit
import ActivityKit

private func distText(_ m: Int) -> String {
    m >= 1000 ? String(format: "%.1f km", Double(m) / 1000) : "\(m) m"
}
private func guideIcon(_ g: String) -> String {
    // 회전교차로 출구 안내는 출구 시각을 담은 시계판 아이콘으로, 유턴은 한국식 세로 유턴(TurnIcon)으로 그린다.
    if let hour = TurnSymbol.roundaboutHour(in: g) { return TurnSymbol.roundabout(hour: hour) }
    if g.contains("유턴") { return TurnSymbol.uturn }
    if g.contains("좌회전") || g.contains("왼쪽") { return "arrow.turn.up.left" }
    if g.contains("우회전") || g.contains("오른쪽") { return "arrow.turn.up.right" }
    if g.contains("목적지") { return "mappin.and.ellipse" }
    return "arrow.up"
}

struct DriveLogWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DriveLogActivityAttributes.self) { context in
            // 잠금화면 / 홈 위 다른 앱 위 배너 (팝업 형태)
            let s = context.state
            VStack(spacing: 0) {
                if !s.cameraName.isEmpty {
                    HStack(spacing: 12) {
                        CameraAlertIcon(
                            limitKmh: s.cameraLimitKmh > 0 ? s.cameraLimitKmh : nil,
                            // 0.8.52: 구간단속은 진행 객체의 잔여거리만 표시(없으면 미확인 = 배지 숨김).
                            distanceM: s.cameraIsSection
                                ? (s.cameraSectionRemainM > 0 ? Double(s.cameraSectionRemainM) : nil)
                                : Double(s.cameraDistanceM),
                            isSection: s.cameraIsSection,
                            isBackward: s.cameraIsBackward,
                            sectionAvgSpeedKmh: s.cameraSectionAvgKmh > 0 ? s.cameraSectionAvgKmh : nil,
                            diameter: 46)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.cameraName).font(.subheadline.bold()).lineLimit(1)
                            if s.cameraOverSpeed {
                                Text("속도 줄이세요").font(.subheadline.bold())
                                    .foregroundStyle(Color.red)
                            }
                        }
                        Spacer()
                    }
                    .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 8)
                }
                if !s.nextGuidance.isEmpty {
                    HStack(spacing: 12) {
                        TurnIcon(symbol: guideIcon(s.nextGuidance), size: 32, weight: .bold)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(distText(s.nextDistanceM))
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                            Text(s.nextGuidance).font(.subheadline.bold()).lineLimit(1)
                        }
                        Spacer()
                    }
                    .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Color.blue)
                }
                if s.cameraName.isEmpty && s.nextGuidance.isEmpty {
                    // 단속·경로 안내가 둘 다 없을 때 빈 검은 상자가 되지 않게 최소 한 줄만 보여 준다.
                    HStack(spacing: 8) {
                        Text(s.destination.isEmpty ? "주행 중" : s.destination)
                            .font(.headline).lineLimit(1)
                        Spacer()
                        Text("\(s.speedKmh)")
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .foregroundStyle(s.cameraOverSpeed || (s.speedLimitKmh > 0 && s.speedKmh > s.speedLimitKmh + 3) ? .red : .white)
                        Text("km/h").font(.subheadline).foregroundStyle(.white.opacity(0.6))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            .activityBackgroundTint(Color.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(spacing: 2) {
                        if !s.nextGuidance.isEmpty {
                            TurnIcon(symbol: guideIcon(s.nextGuidance), size: 28, weight: .bold)
                            Text(distText(s.nextDistanceM)).font(.caption.bold())
                        } else {
                            Text("\(s.speedKmh)").font(.title.bold())
                            Text("km/h").font(.caption)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(spacing: 2) {
                        Text("\(s.speedKmh)").font(.title.bold())
                            .foregroundStyle(s.cameraOverSpeed ? .red : .primary)
                        Text("km/h · \(s.gear)").font(.caption)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        if !s.cameraName.isEmpty {
                            HStack(spacing: 10) {
                                CameraAlertIcon(
                                    limitKmh: s.cameraLimitKmh > 0 ? s.cameraLimitKmh : nil,
                                    distanceM: s.cameraIsSection
                                        ? (s.cameraSectionRemainM > 0 ? Double(s.cameraSectionRemainM) : nil)
                                        : Double(s.cameraDistanceM),
                                    isSection: s.cameraIsSection,
                                    isBackward: s.cameraIsBackward,
                                    sectionAvgSpeedKmh: s.cameraSectionAvgKmh > 0 ? s.cameraSectionAvgKmh : nil,
                                    diameter: 40)
                                Text("\(s.cameraName)\(s.cameraOverSpeed ? " · 속도 줄이세요" : "")")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(s.cameraOverSpeed ? .red : .primary).lineLimit(1)
                            }
                        } else if !s.nextGuidance.isEmpty {
                            Text(s.nextGuidance).font(.subheadline.bold()).lineLimit(1)
                        }
                        Text("\(s.destination.isEmpty ? "주행 중" : s.destination) · \(s.arrivalTimeText.isEmpty ? "" : "\(s.arrivalTimeText) 도착 · ")남은 \(String(format: "%.1f", s.kmToArrival)) km · 배터리 \(s.batteryPercent)% · 주행가능 \(s.rangeKm)km")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } compactLeading: {
                if !s.cameraName.isEmpty, s.cameraLimitKmh > 0 {
                    // 공간이 작아 제한속도 원만 표시한다.
                    CameraAlertIcon(limitKmh: s.cameraLimitKmh,
                                    isSection: s.cameraIsSection,
                                    isBackward: s.cameraIsBackward, diameter: 22,
                                    showsSectionHeader: false)
                } else if !s.nextGuidance.isEmpty {
                    TurnIcon(symbol: guideIcon(s.nextGuidance), size: 16, weight: .bold)
                } else {
                    Text(s.gear)
                }
            } compactTrailing: {
                Text("\(s.speedKmh)").foregroundStyle(s.cameraOverSpeed ? .red : .primary)
            } minimal: {
                if !s.cameraName.isEmpty, s.cameraLimitKmh > 0 {
                    CameraAlertIcon(limitKmh: s.cameraLimitKmh,
                                    isSection: s.cameraIsSection,
                                    isBackward: s.cameraIsBackward, diameter: 22,
                                    showsSectionHeader: false)
                } else {
                    Text("\(s.speedKmh)")
                }
            }
        }
    }
}

@main
struct DriveLogWidgetBundle: WidgetBundle {
    var body: some Widget { DriveLogWidget() }
}
