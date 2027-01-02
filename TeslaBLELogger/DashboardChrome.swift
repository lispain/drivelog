import SwiftUI

// MARK: - 계기판 공용 레이아웃 (실사용 DashboardView ↔ 배치 편집기 배경)
//
// 0.7.141: 실사용 화면과 배치 편집기 배경의 이미지 위치가
// 완전히 일치해야 한다는 요구로 두 화면을 한곳으로 모았다.
// 지금까지 실사용 주행 화면(DashboardView)과 설정의 배치 편집기 배경
// (GuideEditorDashboardBackdrop)이 같은 모양을 각자 따로 그려서, 글자 내용에 따라
// 카드 높이가 미세하게 달라지면 편집기와 실사용의 P R N D·게이지·단속 아이콘 위치가
// 어긋났다(예: 편집기 샘플 거리 "120m"가 거리 칸 폭에 맞게 최소 배율로 줄면서 줄 높이가
// ~7pt 낮아져 목적지 카드가 7pt 짧아지고, 그 아래가 전부 7pt 위로 올라갔다).
// 두 화면이 같은 뷰·같은 치수를 쓰도록 여기 한곳으로 모은다.

/// 계기판 화면의 고정 치수(pt). 실사용과 편집기가 이 값만 본다.
enum DashboardMetrics {
    /// 좌우 바깥 여백.
    static let horizontalPadding: CGFloat = 18
    /// 스크롤 없이 한 화면에 고정된 계기판의 위·아래 바깥 여백.
    static let topPadding: CGFloat = 4
    static let bottomPadding: CGFloat = 16
    /// 상단 상태 줄 · 목적지 카드 · 속도계 블록 사이 간격.
    static let sectionSpacing: CGFloat = 10
    /// 상단 상태 줄 높이(문구가 바뀌어도 고정).
    static let statusLineHeight: CGFloat = 24
    /// 상단 목적지 카드의 파란 영역 안쪽(패딩 제외) 고정 높이: 거리 줄 + 2 + 안내 문구 68.
    static let destinationBlueContentHeight: CGFloat = 126
    /// 상단 목적지 카드의 파란 영역 세로 패딩(0.7.142).
    /// 0.7.141에서는 이 패딩이 고정 높이 프레임 "안쪽"에 들어가 파란 영역이 150 → 126으로,
    /// 하단 바가 46 → 24로 46pt나 줄어들어 그 아래 속도계·P R N D가 46pt 위로 올라왔다.
    /// 그 결과(y=296→250) 차선 안내(기본 위치)가 P R N D를 정면으로 덮었다.
    /// 이제 프레임은 안쪽 내용에만 적용하고 패딩은 바깥에 둔다.
    static let destinationBluePaddingTop: CGFloat = 9
    static let destinationBluePaddingBottom: CGFloat = 5
    /// 47pt 거리 텍스트 한 줄 높이. 최소 배율로 글자가 줄어도 이 높이를 그대로 차지한다.
    static let distanceLineHeight: CGFloat = 56
    /// 상단 목적지 카드 하단(도착 시각·남은 거리) 바의 글자 영역 높이.
    static let destinationBarContentHeight: CGFloat = 24
    /// 하단 바 세로 패딩(11 + 11). 0.7.142에서 프레임을 안쪽에만 적용한다.
    static let destinationBarPadding: CGFloat = 11
    /// Reserve the exact guided-card height for empty/loading/BLE-only cards.
    static var destinationSlotHeight: CGFloat {
        destinationBlueContentHeight + destinationBluePaddingTop + destinationBluePaddingBottom
            + destinationBarContentHeight + destinationBarPadding * 2
    }
}

// MARK: - 상단 상태줄 자리 (0.8.25)

/// 0.8.25: 주행 화면 맨 윗줄의 상태줄(`● 연결됨 · 기록 중 · 카카오 단속 안내 중`)과
/// 기록 중지 버튼을 없앴다. 대신 TBT 카드(+상세 바)를 맨 위로 올리고,
/// 없앤 상태줄 높이(24pt)만큼의 빈 자리를 카드 아래에 그대로 둬
/// 속도계·배터리·구간 카드·차선/단속/배지 오버레이의 화면 Y가 예전과 1pt도 달라지지 않게 한다.
/// (예전: topPadding 4 + 상태줄 24 + 간격 10 + 카드 + 간격 10 → 지금: 4 + 카드 + 간격 10 + 이 자리 24 + 간격 10)
struct DashboardStatusLineSpacer: View {
    var body: some View {
        Color.clear
            .frame(height: DashboardMetrics.statusLineHeight)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - 상단 상태 점 · 문구 (주행 화면 · 내비 화면 공용)

/// 상단 상태 점 색과 상태 문구를 주행 화면(DashboardView)과 내비 화면(NaviTabView)이
/// 같은 값으로 그리도록 AppModel에 모은다(0.7.144).
extension AppModel {
    /// 상단 상태 점: 기록 중에는 최근(12초 이내) BLE 샘플이 들어왔을 때만 초록,
    /// 끊겨 재연결 중이거나 샘플이 끊기면 주황. 기록 중이 아니면 회색/초록.
    var statusLineDotColor: Color {
        if isLogging {
            return isBLESampleFresh ? DriveTheme.green : DriveTheme.orange
        }
        return isBLESampleFresh ? DriveTheme.green : Color.white.opacity(0.25)
    }

    /// 기록 상태까지 붙인 기본 상태 문구(`연결됨 · 기록 중`).
    var statusCoreText: String {
        let source = isLogging && !isBLESampleFresh ? "연결 대기 중" : statusText
        let tripWords = ["기록 중", "대기 중"]
        var parts: [String] = []
        for raw in source.split(whereSeparator: { $0 == "," || $0 == "·" }) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || tripWords.contains(text) { continue }
            if !parts.contains(text) { parts.append(text) }
        }
        if isRecordingTrip || !parts.contains(where: { $0.contains("대기 중") }) {
            parts.append(isRecordingTrip ? "기록 중" : "대기 중")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 상단 목적지(TBT) 카드

/// 상단 목적지 안내 카드: 파란 영역(다음 안내 + 그다음 안내) + 하단 도착 정보 바.
/// 파란 영역 150pt, 하단 바 46pt로 고정해 거리 글자("120 m" ↔ "69 m"), 안내 문구 줄 수
/// (1줄 ↔ 2줄), 그다음 안내 유무가 달라져도 카드 높이와 그 아래 배치가 1pt도 변하지 않는다.
struct DashboardDestinationCardView: View {
    let nextSymbol: String
    let nextDistanceText: String
    let nextGuidance: String
    /// 그다음 안내가 없으면 nil. 값이 있으면 파란 영역 오른쪽에 작게 붙는다.
    let secondSymbol: String?
    let secondDistanceText: String
    let secondGuidance: String
    let destinationName: String
    let detailLabel: String
    let summaryText: String
    var expanded: Bool = false
    /// 자동 전환 중 경유지 단계 배지(예: `2/3`). 최종 목적지가 남아 있을 때만 값이 있다(0.8.5).
    var stepBadge: String? = nil
    /// 자동 전환 중 오른쪽 도착 정보를 17pt로 압축할지(`16:33 · 15.1km`, 0.8.5).
    var compactSummary: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                    // 회전교차로 시계판은 가는 트랙 링이 있어 같은 38pt에서는 작아 보여, 이 아이콘만 46pt로 키운다(0.8.12).
                    TurnIcon(symbol: nextSymbol,
                             size: TurnSymbol.roundaboutHour(nextSymbol) != nil ? 46 : 38,
                             weight: .bold)
                        .foregroundStyle(Color.white)
                }
                .frame(width: 72, height: 72)

                // 안내 영역 글자를 키운 만큼 왼쪽 블록이 남는 폭을 다 쓴다.
                VStack(alignment: .leading, spacing: 2) {
                    Text(nextDistanceText)
                        .font(.system(size: 47, weight: .heavy))
                        .foregroundStyle(Color.white)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        // 거리 글자가 최소 배율로 줄어도 줄 높이는 항상 같게 차지한다(0.7.141).
                        .frame(height: DashboardMetrics.distanceLineHeight, alignment: .topLeading)
                    // 1줄 ↔ 2줄 안내가 바뀌어도 파란 박스 높이가 변하지 않게 고정한다(0.7.128).
                    Text(nextGuidance)
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 68, maxHeight: 68,
                               alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let secondSymbol, !secondGuidance.isEmpty {
                    secondTurnBlock(symbol: secondSymbol,
                                    distanceText: secondDistanceText,
                                    guidance: secondGuidance)
                }
            }
            .padding(.horizontal, 12)
            // 0.7.142: 고정 높이는 내용에만 적용하고 패딩은 그 바깥에 둔다(0.7.141은 패딩이 프레임 안에 들어가 높이가 46pt 줄었다).
            .frame(maxWidth: .infinity,
                   minHeight: DashboardMetrics.destinationBlueContentHeight,
                   maxHeight: DashboardMetrics.destinationBlueContentHeight)
            .padding(.top, DashboardMetrics.destinationBluePaddingTop)
            .padding(.bottom, DashboardMetrics.destinationBluePaddingBottom)
            .background(DriveTheme.blue)

            HStack(spacing: 8) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                Text(destinationName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let stepBadge {
                    // 0.8.5: 자동 전환 중에는 최종 목적지 이름 옆에 짧은 단계 배지(`· 2/3`)를 파란색으로 둔다.
                    Text("· \(stepBadge)")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DriveTheme.blue)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                } else if !detailLabel.isEmpty {
                    Text(detailLabel)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 8)
                // 0.8.3: `최종 12:56 도착 · 19.8 km`처럼 길어져도 도착 정보는 절대 잘리지 않게
                // 폭을 먼저 확보한다. 모자라면 왼쪽 목적지 이름 쪽이 말줄임된다.
                // 0.8.5: 자동 전환 중에는 `16:33 · 15.1km` 17pt로 압축해 왼쪽 이름이 찌그러지지 않게 한다.
                // 하단 바 높이(24 + 위아래 패딩 11)는 그대로라 아래 차로·기어·속도계는 움직이지 않는다.
                Text(summaryText)
                    .font(.system(size: compactSummary ? 17 : 20, weight: .heavy))
                    .foregroundStyle(Color.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .fixedSize(horizontal: !compactSummary, vertical: false)
                    .layoutPriority(1)
            }
            .padding(.horizontal, 14)
            // 0.7.142: 하단 바도 내용 높이(24)만 고정하고 패딩(위·아래 11)은 바깥에 둔다.
            .frame(maxWidth: .infinity,
                   minHeight: DashboardMetrics.destinationBarContentHeight,
                   maxHeight: DashboardMetrics.destinationBarContentHeight)
            .padding(.vertical, DashboardMetrics.destinationBarPadding)
            .background(DriveTheme.card)
            .contentShape(Rectangle())
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// 파란 박스 오른쪽에 한 단계 작게 붙는 그다음 안내. 폭이 모자라면 안내문구만 말줄임한다.
    private func secondTurnBlock(symbol: String, distanceText: String, guidance: String) -> some View {
        HStack(spacing: 8) {
            TurnIcon(symbol: symbol, size: 22, weight: .bold)
                .foregroundStyle(Color.white)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(distanceText)
                    .font(.system(size: 24, weight: .heavy))
                    .foregroundStyle(Color.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(guidance)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 9)
        .frame(maxWidth: 126, alignment: .leading)
        .background(Color.white.opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - 속도계(기어 · 속도 · km/h)

/// 기어·속도·단위 스타일(0.7.147).
/// 설정에서는 1·2·3안(`italic`·`rounded`·`mono`)만 고른다.
enum SpeedClusterStyle: String, CaseIterable {
    case italic, rounded, mono

    /// 설정 화면에 노출하는 선택지: 1안 스포츠 이탤릭 · 2안 라운드 모던 · 3안 모노 디지털.
    static let selectable: [SpeedClusterStyle] = [.italic, .rounded, .mono]
    /// 기본 노출값(2안 라운드 모던).
    static let defaultStyle: SpeedClusterStyle = .rounded

    var label: String {
        switch self {
        case .italic: return "스포츠 이탤릭"
        case .rounded: return "라운드 모던"
        case .mono: return "모노 디지털"
        }
    }

    var subtitle: String {
        switch self {
        case .italic: return "기울임 볼드"
        case .rounded: return "둥근 숫자 · 캡슐"
        case .mono: return "고정폭 · 테두리"
        }
    }

    /// 저장값 → 실제로 그릴 스타일.
    /// 저장값이 없거나 알 수 없는 값(예전에 골라 둔 값 포함)이면 기본 노출값(2안)으로 보여 준다.
    static func displayed(rawValue: String?) -> SpeedClusterStyle {
        guard let rawValue, let style = SpeedClusterStyle(rawValue: rawValue) else { return defaultStyle }
        return style
    }
}

// MARK: - Assisted Driving 배지 (0.8.25: 0.8.23 초록 스타일로 원복)

/// FSD(Assisted Driving)가 켜져 있을 때 띄우는 배지.
/// 0.8.25: 0.8.24에서 테슬라 블루(글자 `#3B82FF`, 캡슐 `#0E2246`)로 바꿨던 색을
/// 0.8.23의 초록 스타일 그대로 되돌렸다 — 글자 `DriveTheme.green`, 캡슐 `DriveTheme.green.opacity(0.12)`.
/// 설정의 "계기판 보면서 직접 조절" 편집기에서 위치를 옮길 수 있어 실사용·편집기가 같은 뷰를 쓴다(0.8.24).
struct AssistedDrivingBadge: View {
    /// Green is reserved for a current, confirmed active observation. During an
    /// observation gap the badge stays muted (`갱신 중`) and after 8 seconds
    /// shows `연결 확인 필요`, never `비활성`.
    var state: FSDAssistanceBadgeState = .confirmedActive
    /// 크기 배율(0.8.27). 기본 1 = 기존 크기.
    var scale: Double = AssistedDrivingBadgeMetrics.defaultScale
    private var tint: Color { state == .confirmedActive ? DriveTheme.green : Color.white.opacity(0.68) }
    private var icon: String { state == .confirmedActive ? "steeringwheel" : "clock" }
    private var title: String {
        switch state {
        case .confirmedActive: return "Assisted Driving"
        case .updating: return "갱신 중"
        case .connectionCheckRequired: return "연결 확인 필요"
        }
    }
    private var accessibility: String {
        switch state {
        case .confirmedActive: return "Assisted Driving"
        case .updating: return "Assisted Driving 갱신 중, 현재 상태 미확인"
        case .connectionCheckRequired: return "FSD 연결 확인 필요, 현재 상태 미확인"
        }
    }

    var body: some View {
        let clamped = CGFloat(AssistedDrivingBadgeMetrics.clampScale(scale))
        HStack(spacing: 5 * clamped) {
            Image(systemName: icon)
                .font(.system(size: 17 * clamped, weight: .semibold))
            Text(title)
                .font(.system(size: 19 * clamped, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10 * clamped)
        .padding(.vertical, 4 * clamped)
        .background(tint.opacity(0.12), in: Capsule())
        .overlay(Capsule().stroke(tint.opacity(0.9), lineWidth: 1.5 * clamped))
        .shadow(color: tint.opacity(0.55), radius: 6 * clamped)
        .accessibilityLabel(accessibility)
    }
}

/// 실사용 주행 화면에서 저장된 위치(게이지 정사각 중심 기준 오프셋)에 Assisted Driving 배지를 띄운다.
/// 편집기(`GuideLayoutEditorView`)가 저장하는 값과 같은 `@AppStorage` 키를 읽는다.
struct AssistedDrivingBadgeOverlay: View {
    var state: FSDAssistanceBadgeState = .confirmedActive

    @AppStorage(DriveSettingsKey.assistedDrivingBadgeOffsetX)
    private var offsetX = AssistedDrivingBadgeMetrics.defaultOffsetX
    @AppStorage(DriveSettingsKey.assistedDrivingBadgeOffsetY)
    private var offsetY = AssistedDrivingBadgeMetrics.defaultOffsetY
    @AppStorage(DriveSettingsKey.assistedDrivingBadgeScale)
    private var scale = AssistedDrivingBadgeMetrics.defaultScale

    var body: some View {
        AssistedDrivingBadge(state: state, scale: scale)
            .offset(x: CGFloat(AssistedDrivingBadgeMetrics.clampOffsetX(offsetX)),
                    y: CGFloat(AssistedDrivingBadgeMetrics.clampOffsetY(offsetY)))
            .allowsHitTesting(false)
    }
}

/// 원형 게이지를 걷어 낸 뒤의 속도 표시 본체: 기어 P R N D + 큰 속도 + 단위.
/// 실사용과 편집기 배경이 같은 치수로 그린다.
/// 0.7.147: 스타일(italic·rounded·mono)은 글꼴·강조 모양만 바꾸고, 기어 행(24pt) ·
/// 속도 숫자 영역(121pt) · 단위 행(20pt) · 전체 프레임(220×169pt)은 어느 스타일에서도
/// 1pt도 달라지지 않게 고정한다. 그래서 정션뷰·차선·단속 아이콘의 기준 위치가 고정된다.
struct DashboardSpeedCluster: View {
    /// 초록으로 강조할 기어(예: "D"). 없으면 nil.
    let highlightedGear: String?
    let speedText: String
    let speedColor: Color
    var assistedDriving: Bool = false
    var assistedDrivingLastActive: Bool = false
    /// 설정에서 고른 스타일을 모든 호출부(실사용·편집기 배경·설정 미리보기)가 그대로 본다.
    @AppStorage(DriveSettingsKey.speedClusterStyle) private var styleRaw = SpeedClusterStyle.defaultStyle.rawValue

    private var style: SpeedClusterStyle { SpeedClusterStyle.displayed(rawValue: styleRaw) }

    /// 모든 스타일이 함께 쓰는 고정 치수(pt).
    private enum Metrics {
        static let width: CGFloat = 220
        static let gearRowHeight: CGFloat = 24
        static let gearCellWidth: CGFloat = 28
        static let gearSpacing: CGFloat = 12
        static let speedRowHeight: CGFloat = 121
        static let unitRowHeight: CGFloat = 20
        static let rowSpacing: CGFloat = 2
        static var totalHeight: CGFloat { gearRowHeight + rowSpacing + speedRowHeight + rowSpacing + unitRowHeight }
    }

    /// 2안 포인트 색(초록 캡슐 `#2AD16A`, 하늘색 `#38BDF8`).
    private static let capsuleGreen = Color(red: 0x2A / 255.0, green: 0xD1 / 255.0, blue: 0x6A / 255.0)
    private static let skyBlue = Color(red: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0)
    private static let capsuleText = Color(red: 0.045, green: 0.075, blue: 0.105)

    var body: some View {
        VStack(spacing: Metrics.rowSpacing) {
            gearRow
                .frame(height: Metrics.gearRowHeight)
            speedText(style: style)
                .frame(maxWidth: .infinity,
                       minHeight: Metrics.speedRowHeight,
                       maxHeight: Metrics.speedRowHeight,
                       alignment: .center)
            unitRow
                .frame(height: Metrics.unitRowHeight)
        }
        .frame(width: Metrics.width, height: Metrics.totalHeight, alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(assistedDriving ? "Assisted Driving, 시속 \(speedText) 킬로미터" :
            (assistedDrivingLastActive ? "마지막 확인 FSD 활성, 현재 상태 미확인, 시속 \(speedText) 킬로미터" :
                "\(highlightedGear ?? "-") 기어, 시속 \(speedText) 킬로미터"))
    }

    // MARK: 기어 행

    @ViewBuilder
    private var gearRow: some View {
        if assistedDriving || assistedDrivingLastActive {
            // 0.8.24: `Assisted Driving` 배지는 편집기에서 옮긴 위치에 따로 띄우므로
            // 여기서는 기어 행 자리(24pt)만 비워 둔다(속도·단위 위치는 그대로).
            Color.clear
                .frame(width: Metrics.width, height: Metrics.gearRowHeight)
        } else {
        HStack(spacing: Metrics.gearSpacing) {
            ForEach(["P", "R", "N", "D"], id: \.self) { gear in
                gearCell(gear)
                    .frame(width: Metrics.gearCellWidth, height: Metrics.gearRowHeight, alignment: .center)
            }
        }
        .frame(height: Metrics.gearRowHeight)
        }
    }

    @ViewBuilder
    private func gearCell(_ gear: String) -> some View {
        let isCurrent = highlightedGear == gear
        switch style {
        case .italic:
            // 1안 스포츠 이탤릭: 기울임 + 현재 기어 흰색 강조, 아래 초록 밑줄 바.
            VStack(spacing: 1) {
                Spacer(minLength: 0)
                Text(gear)
                    .font(.system(size: 20, weight: .bold))
                    .italic()
                    .kerning(1.2)
                    .foregroundStyle(isCurrent ? Color.white : Color.white.opacity(0.28))
                Capsule()
                    .fill(isCurrent ? DriveTheme.green : Color.clear)
                    .frame(width: 16, height: 3)
                Spacer(minLength: 0)
            }
        case .rounded:
            // 2안 라운드 모던: 둥근 글꼴, 현재 기어는 초록 알약 캡슐 배경 + 어두운 글자.
            if isCurrent {
                Text(gear)
                    .font(.system(size: 19, weight: .heavy, design: .rounded))
                    .foregroundStyle(Self.capsuleText)
                    .frame(width: 26, height: 22)
                    .background(Capsule().fill(Self.capsuleGreen))
            } else {
                Text(gear)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.28))
            }
        case .mono:
            // 3안 모노 디지털: 고정폭 글꼴, 현재 기어는 초록 사각 테두리 배지.
            if isCurrent {
                Text(gear)
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .foregroundStyle(DriveTheme.green)
                    .frame(width: 26, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(DriveTheme.green, lineWidth: 1.6)
                    )
            } else {
                Text(gear)
                    .font(.system(size: 19, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.28))
            }
        }
    }

    // MARK: 속도 숫자

    private func speedText(style: SpeedClusterStyle) -> some View {
        let design: Font.Design
        switch style {
        case .italic: design = .default
        case .rounded: design = .rounded
        case .mono: design = .monospaced
        }
        return Group {
            if style == .italic {
                Text(speedText)
                    .font(.system(size: 101, weight: .heavy, design: design))
                    .italic()
            } else {
                Text(speedText)
                    .font(.system(size: 101, weight: .heavy, design: design))
            }
        }
        .foregroundStyle(speedColor)
        .monospacedDigit()
        .minimumScaleFactor(0.5)
        .lineLimit(1)
    }

    // MARK: 단위 행

    @ViewBuilder
    private var unitRow: some View {
        switch style {
        case .italic:
            // 1안: 대문자 KM/H 이탤릭 + 자간.
            Text("KM/H")
                .font(.system(size: 15, weight: .heavy))
                .italic()
                .kerning(1.8)
                .foregroundStyle(DriveTheme.textSecondary)
        case .rounded:
            // 2안: 은은한 캡슐 배경 + 하늘색 포인트.
            Text("km/h")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(Self.skyBlue)
                .padding(.horizontal, 12)
                .frame(height: 20)
                .background(Capsule().fill(Color.white.opacity(0.09)))
        case .mono:
            // 3안: 대문자 KM/H 모노스페이스.
            Text("KM/H")
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .kerning(1.0)
                .foregroundStyle(DriveTheme.textSecondary)
        }
    }
}

// MARK: - 배터리 · 주행가능

/// 배터리 칸의 표시 상태(0.7.153 — 3단계에서 2단계로 정리). 탭할 때마다 두 상태를 오간다.
///  0: 현재 잔량 + 세로 5칸 막대 / `배터리`
///  1: 현재 → 도착 예상 + 가로 게이지 바 / `최종 도착 예상 배터리`
enum DashboardBatteryDisplayMode: Int {
    case current = 0
    case arrivalWithGauge = 1
}

/// 배터리 잔량(%)·잔량 막대와 주행가능 거리(km) 한 줄.
/// 0.7.153: 표시 상태를 두 가지로 정리했다. 탭하면 현재(0) ↔ 도착 예상 + 가로 게이지(1)를
/// 오간다(도착 예상 단독 화면·상태 점 표시 제거). 도착 예상 값은 차량 BLE
/// `active_route_energy_at_arrival`만 쓰며(비례식 계산 없음) 값이 없으면(nil) 항상 0 상태로
/// 그린다. 두 상태 모두 고정 높이(46 + 5 + 15)라 줄 높이가 변하지 않는다.
/// 0.7.148: 값이 nil이면(대기 중) 주황 경고색이 아닌 흰색 '-'로 비워 보여 준다.
struct DashboardBatteryRowView: View {
    let percent: Int?
    let rangeKm: Double?
    /// 차량 BLE `active_route_energy_at_arrival`에서 온 도착 예상 잔량(%). nil이면 표시하지 않는다.
    var arrivalPercent: Int? = nil
    /// 도착 예상 대상 라벨(0.7.157). 예: "경유지 1 도착 예상 배터리", "최종 도착 예상 배터리".
    var arrivalLabel: String? = nil
    /// 0 현재 · 1 도착 예상 + 가로 게이지.
    var displayMode: Int = DashboardBatteryDisplayMode.current.rawValue
    /// 배터리 칸을 탭했을 때(실사용 전용). 없으면 탭 동작을 붙이지 않는다.
    var onTap: (() -> Void)? = nil

    /// 가로 게이지의 빈 트랙(0~100%, 0.7.153).
    private static let gaugeTrack = Color(red: 46 / 255.0, green: 51 / 255.0, blue: 62 / 255.0)
    /// 가로 게이지의 남은 잔량·소모분 경계에 그리는 1pt 어두운 구분선(0.7.153).
    private static let gaugeDivider = Color(red: 17 / 255.0, green: 20 / 255.0, blue: 26 / 255.0)

    /// 줄별 고정 높이(pt). 0/1 어느 상태로 바뀌어도 전체 높이가 같다.
    private enum Metrics {
        static let mainRowHeight: CGFloat = 46
        static let labelRowHeight: CGFloat = 15
        static let rowSpacing: CGFloat = 5
    }

    /// 배터리 잔량 4단계 색(0.7.153): 0~15 빨강 · 16~30 주황 · 31~60 노랑 · 61~100 초록.
    /// 가로 게이지의 남은 잔량 막대·도착 예상 % 글자·현재 상태의 5칸 막대가 함께 쓴다.
    private static func batteryTierColor(_ value: Int) -> Color {
        switch value {
        case ...15:
            return Color(red: 239 / 255.0, green: 68 / 255.0, blue: 68 / 255.0)
        case 16...30:
            return Color(red: 249 / 255.0, green: 115 / 255.0, blue: 22 / 255.0)
        case 31...60:
            return Color(red: 250 / 255.0, green: 204 / 255.0, blue: 21 / 255.0)
        default:
            return Color(red: 48 / 255.0, green: 209 / 255.0, blue: 88 / 255.0)
        }
    }

    /// 실제로 그릴 상태. 도착 값이 없으면 가로 게이지 상태로 머물지 않고 항상 0으로 돌아간다.
    private var mode: DashboardBatteryDisplayMode {
        guard arrivalPercent != nil else { return .current }
        return DashboardBatteryDisplayMode(rawValue: displayMode) ?? .current
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: Metrics.rowSpacing) {
                ZStack {
                    mainRow
                }
                .frame(height: Metrics.mainRowHeight)
                ZStack {
                    labelRow
                }
                .frame(height: Metrics.labelRowHeight)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { onTap?() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
            .accessibilityHint(arrivalPercent == nil ? "" : "탭하면 도착 예상 배터리 표시가 바뀝니다")

            Rectangle()
                .fill(DriveTheme.stroke)
                .frame(width: 1, height: 58)

            VStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(rangeKm.map { String(format: "%.0f", $0) } ?? "-")
                        .font(.system(size: 38, weight: .heavy))
                        .foregroundStyle(Color.white)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("km")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                Text("주행가능")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 6)
    }

    // MARK: 각 상태의 윗줄(46pt 고정)

    @ViewBuilder
    private var mainRow: some View {
        switch mode {
        case .current:
            // 0 (기본 · 현재): 잔량% + 4단계 색 5칸 세로 막대(0.7.153).
            batteryNumberRow(value: percent,
                             barValue: percent ?? 0,
                             barColor: percent == nil ? Color.white.opacity(0.14)
                                                      : Self.batteryTierColor(percent ?? 0))
        case .arrivalWithGauge:
            // 1 (0.7.153): 현재% → 도착% + 0~100% 가로 게이지 바(남은 잔량 4단계 색, 소모분 B안 빗금).
            arrivalGaugeRow
        }
    }

    private func batteryNumberRow(value: Int?, barValue: Int, barColor: Color) -> some View {
        let valueInt = value ?? 0
        let low = valueInt <= 20
        let numberColor: Color
        if value == nil {
            // 0.7.148: 값이 없는 대기 중에는 경고색(주황)이 아니라 흰색 '-'로 비운다.
            numberColor = Color.white
        } else {
            numberColor = low ? DriveTheme.orange : Color.white
        }
        return HStack(alignment: .center, spacing: 8) {
            Text(value.map { "\($0)%" } ?? "-")
                .font(.system(size: 38, weight: .heavy))
                .foregroundStyle(numberColor)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(index < Int(ceil(Double(barValue) / 20))
                              ? barColor : Color.white.opacity(0.14))
                        .frame(width: 7, height: 26)
                }
            }
        }
        .frame(height: Metrics.mainRowHeight)
    }

    private var arrivalGaugeRow: some View {
        let current = percent ?? 0
        let arrival = arrivalPercent ?? 0
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(percent.map { "\($0)%" } ?? "-")
                    .foregroundStyle(Color.white)
                Image(systemName: "arrow.right")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(DriveTheme.textSecondary)
                Text("\(arrival)%")
                    .foregroundStyle(Self.batteryTierColor(arrival))
            }
            .font(.system(size: 27, weight: .heavy))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .frame(height: 32)
            horizontalGauge(current: current, arrival: arrival)
                .frame(height: 6)
        }
        .frame(height: Metrics.mainRowHeight)
    }

    /// 가로 게이지(0.7.153): 전체 바를 0~100%로 보고 오른쪽 끝이 100%.
    /// - 왼쪽 `0 ... remain`(remain = clamp(arrival, 0, current)): 도착 잔량 4단계 색
    /// - 가운데 `remain ... current`(예상 소모분): B안 — 흰색 빗금 반투명
    /// - 오른쪽 `current ... 100%`: 빈 트랙(어두운 회색)
    /// arrival가 current보다 크면(내리막 회생 등) 소모분을 0으로 두고 0~100% 안으로 자른다.
    private func horizontalGauge(current: Int, arrival: Int) -> some View {
        let currentClamped = max(0, min(100, current))
        let remainClamped = max(0, min(arrival, currentClamped))
        return GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let remainWidth = width * CGFloat(remainClamped) / 100
            let drainWidth = width * CGFloat(currentClamped - remainClamped) / 100
            ZStack(alignment: .leading) {
                Capsule().fill(Self.gaugeTrack)
                HStack(spacing: 0) {
                    if remainWidth > 0 {
                        Rectangle()
                            .fill(Self.batteryTierColor(arrival))
                            .frame(width: remainWidth)
                    }
                    if drainWidth > 0 {
                        drainHatch(width: drainWidth, height: height)
                    }
                }
                if remainWidth > 0, drainWidth > 0 {
                    // 남은 잔량과 소모분 경계의 1pt 어두운 구분선 — 1% 소모도 또렷하게 읽힌다.
                    Rectangle()
                        .fill(Self.gaugeDivider)
                        .frame(width: 1, height: height)
                        .offset(x: remainWidth - 0.5)
                }
            }
            .clipShape(Capsule())
        }
    }

    /// 예상 소모분(remain ... current)의 B안(흰색 빗금 반투명, 0.7.153).
    /// 바탕은 흰색 27% 반투명, 그 위에 왼쪽 아래 → 오른쪽 위 45° 빗금(흰색 65%)을
    /// 가로 6pt 막대에서도 또렷하게 읽히도록 간격 4.5pt · 굵기 1.2pt로 그린다.
    private func drainHatch(width: CGFloat, height: CGFloat) -> some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(Color.white.opacity(0.27)))
            let spacing: CGFloat = 4.5
            let lineWidth: CGFloat = 1.2
            var x = -size.height
            while x < size.width + size.height {
                var line = Path()
                line.move(to: CGPoint(x: x, y: size.height))
                line.addLine(to: CGPoint(x: x + size.height, y: 0))
                context.stroke(line, with: .color(Color.white.opacity(0.65)), lineWidth: lineWidth)
                x += spacing
            }
        }
        .frame(width: width, height: height)
        .clipped()
    }

    // MARK: 각 상태의 아랫줄(15pt 고정)

    @ViewBuilder
    private var labelRow: some View {
        HStack(spacing: 5) {
            switch mode {
            case .current:
                Text("배터리")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
            case .arrivalWithGauge:
                Text(arrivalLabel ?? "도착 예상 배터리")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(height: Metrics.labelRowHeight)
    }

    private var accessibilityText: String {
        switch mode {
        case .current:
            return "배터리 \(percent.map { "\($0)%" } ?? "-")"
        case .arrivalWithGauge:
            return "배터리 \(percent.map { "\($0)%" } ?? "-"), \(arrivalLabel ?? "도착 예상 배터리") \(arrivalPercent ?? 0)%"
        }
    }
}

// MARK: - 이번 구간 · 주행 시간 · 누적거리

/// 하단 [이번 구간 · 주행 시간 · 누적거리] 카드.
struct DashboardTripSummaryCardView: View {
    let distanceText: String
    let durationText: String
    let odometerText: String

    var body: some View {
        HStack(spacing: 0) {
            summaryItem(value: distanceText, label: "이번 구간")
            Rectangle().fill(DriveTheme.stroke).frame(width: 1, height: 34)
            summaryItem(value: durationText, label: "주행 시간")
            Rectangle().fill(DriveTheme.stroke).frame(width: 1, height: 34)
            summaryItem(value: odometerText, label: "누적거리")
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func summaryItem(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(DriveTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}

