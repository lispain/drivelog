import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 정션뷰(교차로 확대도) · 차선 안내 공통 모델
//
// 카카오내비 SDK(KNSDK)의 KNGuide_Route에서 받은 교차로 이미지(imgDirection)와
// 차선 정보(lane.laneInfos)를 화면에 그리기 위한 경량 모델·오버레이 컴포넌트.
// 계기판(DashboardView)과 내비 모드(NaviModeView)가 같은 오버레이 레이어를 쓴다.

/// 차선 하나의 경량 정보. KNLane_LaneInfo(SInt8 7개 필드)를 Int로 옮긴 것이다.
struct RouteLaneInfo: Equatable {
    /// 방향 비트마스크: bit0 유턴, bit1 좌회전, bit2 좌측, bit3 직진, bit4 우측, bit5 우회전.
    var turnType: Int = 0
    /// 진행 차로 강조(0 = 강조 없음, 그 밖 = 강조).
    var highlightType: Int = 0
    /// 추천 차선(1 = 추천).
    var suggest: Int = 0
    /// 포켓 차로(0 = 일반, 그 밖 = 짧게 갈라지는 포켓 차로).
    var pocketType: Int = 0
    /// 버스전용차로(0 = 일반, 그 밖 = 버스전용).
    var busType: Int = 0
    /// 시설물 종별.
    var facilityType: Int = 0
    /// 유도선 색상(KNRGLaneColor: -1 없음, 0 분홍, 1 연한녹색, 2 녹색, 3 하늘색).
    var colorType: Int = -1
}

/// 차선 안내 turnType 비트마스크.
enum LaneTurnBit {
    static let uTurn = 1 << 0       // 1  유턴
    static let leftTurn = 1 << 1    // 2  좌회전
    static let leftSide = 1 << 2    // 4  좌측
    static let straight = 1 << 3    // 8  직진
    static let rightSide = 1 << 4   // 16 우측
    static let rightTurn = 1 << 5   // 32 우회전
}

/// 차선 화살표 종류.
enum LaneArrowKind: Equatable {
    case uTurn, leftTurn, leftSide, straight, rightSide, rightTurn

    /// turnType 비트마스크에서 화살표 종류를 왼쪽→오른쪽 순서로 뽑는다.
    static func kinds(for turnType: Int) -> [LaneArrowKind] {
        var result: [LaneArrowKind] = []
        if turnType & LaneTurnBit.uTurn != 0 { result.append(.uTurn) }
        if turnType & LaneTurnBit.leftTurn != 0 { result.append(.leftTurn) }
        if turnType & LaneTurnBit.leftSide != 0 { result.append(.leftSide) }
        if turnType & LaneTurnBit.straight != 0 { result.append(.straight) }
        if turnType & LaneTurnBit.rightSide != 0 { result.append(.rightSide) }
        if turnType & LaneTurnBit.rightTurn != 0 { result.append(.rightTurn) }
        return result
    }
}

// MARK: - 위치 프리셋

/// 정션뷰·차선 안내의 세로 위치 프리셋. 컨테이너 높이 대비 비율로 잡는다.
enum RouteOverlayPreset {
    static let options = ["top", "middle", "bottom"]

    static func label(_ preset: String) -> String {
        switch preset {
        case "middle": return "중단"
        case "bottom": return "하단"
        default: return "상단"
        }
    }

    static func fraction(_ preset: String) -> CGFloat {
        switch preset {
        case "middle": return 0.50
        // 0.7.128: 차선 안내를 살짝 내려 우하단 단속 표지판과 겹치지 않게 한다.
        case "bottom": return 0.81
        default: return 0.24
        }
    }
}

/// 편집기 샘플 정션뷰 비율 선택. 값은 `JunctionAspectKind.rawValue`와 같다.
enum GuideSampleAspect {
    static var options: [(value: String, label: String)] { JunctionAspectKind.options }

    static func normalized(_ aspect: String) -> String {
        JunctionAspectKind.normalized(aspect).rawValue
    }
}

// MARK: - 차선 화살표 (직접 그리는 도형)

/// 차선 안내 한 칸의 화살표. 유턴은 TBT와 같은 한국식 세로 유턴(KoreanUturnIcon)을 쓴다.
struct LaneArrowIcon: View {
    let kind: LaneArrowKind
    let size: CGFloat
    var color: Color = .white

    var body: some View {
        if kind == .uTurn {
            KoreanUturnIcon(size: size, weight: .heavy)
                .foregroundStyle(color)
        } else {
            ZStack {
                LaneArrowStemShape(kind: kind)
                    .stroke(color, style: StrokeStyle(lineWidth: max(1.2, size * 0.13),
                                                     lineCap: .round, lineJoin: .round))
                LaneArrowHeadShape(kind: kind)
                    .fill(color)
            }
            .frame(width: size, height: size)
        }
    }
}

/// 100×100 기준 좌표를 화면 사각형 안 정사각형(가운데 정렬)으로 옮긴다.
private func laneUnitPoint(_ x: CGFloat, _ y: CGFloat, in rect: CGRect) -> CGPoint {
    let side = min(rect.width, rect.height)
    let scale = side / 100
    let originX = rect.midX - side / 2
    let originY = rect.midY - side / 2
    return CGPoint(x: originX + x * scale, y: originY + y * scale)
}

struct LaneArrowStemShape: Shape {
    let kind: LaneArrowKind

    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { laneUnitPoint(x, y, in: rect) }
        var path = Path()
        switch kind {
        case .straight:
            path.move(to: p(50, 90))
            path.addLine(to: p(50, 36))
        case .leftTurn:
            path.move(to: p(66, 90))
            path.addLine(to: p(66, 48))
            path.addQuadCurve(to: p(44, 26), control: p(66, 26))
            path.addLine(to: p(32, 26))
        case .rightTurn:
            path.move(to: p(34, 90))
            path.addLine(to: p(34, 48))
            path.addQuadCurve(to: p(56, 26), control: p(34, 26))
            path.addLine(to: p(68, 26))
        case .leftSide:
            path.move(to: p(76, 88))
            path.addLine(to: p(43, 44))
        case .rightSide:
            path.move(to: p(24, 88))
            path.addLine(to: p(57, 44))
        case .uTurn:
            break
        }
        return path
    }
}

struct LaneArrowHeadShape: Shape {
    let kind: LaneArrowKind

    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { laneUnitPoint(x, y, in: rect) }
        var path = Path()
        switch kind {
        case .straight:
            path.move(to: p(50, 4))
            path.addLine(to: p(24, 38))
            path.addLine(to: p(76, 38))
            path.closeSubpath()
        case .leftTurn:
            path.move(to: p(4, 26))
            path.addLine(to: p(36, 8))
            path.addLine(to: p(36, 44))
            path.closeSubpath()
        case .rightTurn:
            path.move(to: p(96, 26))
            path.addLine(to: p(64, 8))
            path.addLine(to: p(64, 44))
            path.closeSubpath()
        case .leftSide:
            path.move(to: p(20, 14))
            path.addLine(to: p(52, 29))
            path.addLine(to: p(28, 47))
            path.closeSubpath()
        case .rightSide:
            path.move(to: p(80, 14))
            path.addLine(to: p(48, 29))
            path.addLine(to: p(72, 47))
            path.closeSubpath()
        case .uTurn:
            break
        }
        return path
    }
}

// MARK: - 차선 안내 컴포넌트

/// 차선을 좌→우로 나열하고 차로별 방향 화살표·추천 차로·포켓/버스전용·유도선 색상을 그린다.
struct LaneGuideView: View {
    let lanes: [RouteLaneInfo]
    var scale: CGFloat = 1
    var isSample = false

    var body: some View {
        let s = max(0.4, min(scale, 1.5))
        let laneWidth = 30 * s
        let laneHeight = 58 * s
        let spacing = 5 * s
        HStack(alignment: .center, spacing: spacing) {
            ForEach(Array(lanes.enumerated()), id: \.offset) { _, lane in
                LaneCell(info: lane, width: laneWidth, height: laneHeight, scale: s)
            }
        }
        .padding(.horizontal, 12 * s)
        // 0.7.138: 실제 주행과 편집기 샘플이 1px도 다르지 않도록 isSample에 따른 패딩 차이를 없앤다.
        // 샘플 배지는 오버레이라 뷰 높이에 영향을 주지 않는다.
        .padding(.top, 10 * s)
        .padding(.bottom, 10 * s)
        // 0.7.138: 바깥 카드 배경·테두리·그림자를 걷어 내 차선 칸(LaneCell)만 투명 위에 띄운다.
        .overlay(alignment: .topLeading) {
            if isSample {
                Text("샘플")
                    .font(.system(size: 10 * s, weight: .heavy))
                    .foregroundStyle(DriveTheme.orange)
                    .padding(.horizontal, 6 * s)
                    .padding(.vertical, 2 * s)
                    .background(Color.black.opacity(0.5))
                    .clipShape(Capsule())
                    .padding(6 * s)
            }
        }
    }
}

/// 차선 한 칸: 방향 화살표 + 강조/추천/포켓/버스전용 + 바닥 유도선 색상.
private struct LaneCell: View {
    let info: RouteLaneInfo
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat

    private var isHighlighted: Bool { info.highlightType != 0 }
    private var isSuggested: Bool { info.suggest != 0 }
    private var isPocket: Bool { info.pocketType != 0 }
    private var isBus: Bool { info.busType != 0 }

    /// KNRGLaneColor 유도선 색상.
    private var guideLineColor: Color {
        switch info.colorType {
        case 0: return Color(red: 1.0, green: 0.42, blue: 0.72)   // 분홍
        case 1: return Color(red: 0.62, green: 0.92, blue: 0.45)  // 연한녹색
        case 2: return DriveTheme.green                           // 녹색
        case 3: return Color(red: 0.35, green: 0.78, blue: 1.0)   // 하늘색
        default: return isSuggested ? DriveTheme.blue : Color.white.opacity(0.22)
        }
    }

    private var cellFill: LinearGradient {
        let colors: [Color]
        if isSuggested {
            colors = [DriveTheme.blue, DriveTheme.blueDeep]
        } else if isHighlighted {
            colors = [DriveTheme.blue.opacity(0.58), DriveTheme.blueDeep.opacity(0.58)]
        } else if isBus {
            colors = [Color(red: 0.16, green: 0.45, blue: 0.78).opacity(0.55),
                      Color(red: 0.10, green: 0.30, blue: 0.54).opacity(0.55)]
        } else {
            colors = [Color.white.opacity(0.08), Color.white.opacity(0.05)]
        }
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    private var borderColor: Color {
        if isSuggested { return Color.white.opacity(0.92) }
        if isHighlighted { return Color.white.opacity(0.45) }
        return Color.white.opacity(0.14)
    }

    private var borderWidth: CGFloat {
        isSuggested ? 1.6 * scale : 1.0 * scale
    }

    private var arrowColor: Color {
        if isSuggested || isHighlighted { return .white }
        if isPocket { return Color.white.opacity(0.72) }
        return Color.white.opacity(0.88)
    }

    var body: some View {
        let kinds = LaneArrowKind.kinds(for: info.turnType)
        let shownKinds = kinds.isEmpty ? [LaneArrowKind.straight] : Array(kinds.prefix(2))
        let arrowSize = shownKinds.count > 1 ? width * 0.52 : width * 0.72
        ZStack {
            RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                .fill(cellFill)
            if isPocket {
                // 포켓 차로: 점선 테두리로 짧게 갈라지는 차로임을 표시한다.
                RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.45),
                                  style: StrokeStyle(lineWidth: 1.2 * scale,
                                                     dash: [4 * scale, 3 * scale]))
            } else {
                RoundedRectangle(cornerRadius: 8 * scale, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            }
            VStack(spacing: 1 * scale) {
                if isBus {
                    Image(systemName: "bus.fill")
                        .font(.system(size: 9 * scale, weight: .heavy))
                        .foregroundStyle(Color(red: 0.55, green: 0.88, blue: 1.0))
                        .frame(height: 11 * scale)
                }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    ForEach(Array(shownKinds.enumerated()), id: \.offset) { _, kind in
                        LaneArrowIcon(kind: kind, size: arrowSize, color: arrowColor)
                    }
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
                Capsule()
                    .fill(guideLineColor)
                    .frame(width: width * 0.52, height: 4 * scale)
                    .padding(.bottom, 5 * scale)
            }
            .padding(.top, 6 * scale)
            .padding(.horizontal, 2 * scale)
        }
        .frame(width: width, height: height)
    }
}

// MARK: - 정션뷰 컴포넌트

/// 정션뷰(교차로 확대 이미지) 카드. 이미지 원본 종횡비를 그대로 유지해
/// 가로형·세로형·정사각 어떤 비율이 와도 찌그러지지 않게 `.aspectRatio(contentMode: .fit)`으로 그린다.
struct JunctionGuideCard: View {
    let image: UIImage
    let width: CGFloat
    var isSample = false

    var body: some View {
        let aspect: CGFloat = {
            guard image.size.width > 0, image.size.height > 0 else { return 0.6 }
            return image.size.height / image.size.width
        }()
        Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: width, height: width * aspect)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .padding(6)
            .background(DriveTheme.card.opacity(0.94))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
            .overlay(alignment: .topLeading) {
                if isSample {
                    Text("샘플")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(DriveTheme.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Capsule())
                        .padding(10)
                }
            }
            .shadow(color: Color.black.opacity(0.35), radius: 8, x: 0, y: 3)
    }
}

// MARK: - 계기판·배치 편집기가 함께 쓰는 오버레이 배치 계산
//
// 실제 주행 화면(`RouteGuideOverlayLayer`)과 설정의 "계기판 보면서 직접 조절" 편집기가
// 같은 계산을 써서 1:1로 같은 위치·크기로 배치되게 모아 둔다.

enum RouteGuideMetrics {
    /// 좌우 오프셋 한계(pt). 손가락 드래그로 화면 좌우 끝까지 옮길 수 있게 넉넉히 둔다.
    static let offsetXLimit: Double = 220
    /// 상하 오프셋 한계(pt). 프리셋과 함께 쓰면 화면 위끝~아래끝까지 옮길 수 있다.
    static let offsetYLimit: Double = 420
    static let scaleRange: ClosedRange<Double> = 0.55...1.35

    // MARK: 0.7.142 기본값 — IMG_9695 구도
    //
    // 기준 화면(402×874pt, 상단 안전영역 62pt, 탭바 위쪽 y=791pt → 컨테이너 402×729pt, 원점 y=62pt):
    // - 상단 목적지 카드 끝 ≈ 286pt, 게이지 정사각(290pt) 중심 ≈ 441pt, P R N D 글자 ≈ 363..376pt
    // - 차선 안내(scale 0.94, 3차선 높이 54.5pt)가 배너 아래 약 14pt(셀 상단 300pt)에서
    //   P R N D 글자 위 약 8pt(셀 하단 355pt)에 놓이는 자리.
    //   y(중심) = 62 + 729 × 0.81 + offsetY = 327.3pt → offsetY = -325pt.
    // - 정션뷰(정사각) 카드 257×257pt, x 72..329pt, y 528..785pt(탭바 바로 위).

    /// 차선 안내 세로 위치 프리셋 기본값.
    static let defaultLanePreset = "bottom"
    /// 차선 안내 좌우 오프셋 기본값(pt). 0.7.140부터 화면 가로 정중앙(0)이 기본값이다.
    static let defaultLaneOffsetX: Double = 0
    /// 차선 안내 상하 오프셋 기본값(pt). 프리셋 "bottom"(81%)과 합쳐 중심 327.3pt.
    static let defaultLaneOffsetY: Double = -325
    /// 차선 안내 배율 기본값. IMG_9695의 3차선(셀 폭 ≈ 28pt, 높이 ≈ 54pt)에 맞춘 0.94.
    static let defaultLaneScale: Double = 0.94

    /// 정션뷰 기준 너비(컨테이너 폭의 61%, 최대 300pt).
    /// 402pt 화면에서 이미지 245pt + 카드 여백 12pt = 257pt(IMG_9695 정사각 카드와 동일).
    static let junctionWidthFraction: CGFloat = 0.61
    static let junctionMaxWidth: CGFloat = 300
    /// 정션뷰 높이 상한(컨테이너 높이의 58%).
    static let junctionMaxHeightFraction: CGFloat = 0.58

    /// 정션뷰 비율별 세로 위치 프리셋 기본값. 모두 "하단"(81%)에서 시작한다.
    static let defaultJunctionPreset = "bottom"
    /// 정션뷰 비율별 좌우 오프셋 기본값(pt). 가로 정중앙.
    static let defaultJunctionOffsetX: Double = 0
    /// 정션뷰 비율별 상하 오프셋 기본값(pt).
    /// - 정사각: 중심 656.5pt → 카드 527.9..785.1pt(IMG_9695와 같은 자리, 탭바 위)
    /// - 가로형: 같은 중심에서 카드 572.7..740.3pt
    /// - 세로형: 기본 배율 0.70으로 줄여 카드 517.7..787.2pt(탭바에 안 걸리게)
    static func defaultJunctionOffsetY(_ kind: JunctionAspectKind) -> Double {
        switch kind {
        case .square: return 4
        case .landscape: return 4
        case .portrait: return 0
        }
    }
    /// 정션뷰 비율별 배율 기본값. 정사각·가로형은 1.0, 세로형은 0.70.
    static func defaultJunctionScale(_ kind: JunctionAspectKind) -> Double {
        switch kind {
        case .square: return 1.0
        case .landscape: return 1.0
        case .portrait: return 0.70
        }
    }

    static func clampScale(_ value: Double) -> Double {
        min(max(value, scaleRange.lowerBound), scaleRange.upperBound)
    }

    static func clampOffsetX(_ value: Double) -> Double {
        min(max(value, -offsetXLimit), offsetXLimit)
    }

    static func clampOffsetY(_ value: Double) -> Double {
        min(max(value, -offsetYLimit), offsetYLimit)
    }

    /// 정션뷰 카드의 높이/너비 비(원본 종횡비).
    static func junctionHeightOverWidth(_ image: UIImage) -> CGFloat {
        guard image.size.width > 0, image.size.height > 0 else { return 330.0 / 520.0 }
        return image.size.height / image.size.width
    }

    /// 기준 너비에 배율을 곱하고, 이미지 원본 비율로 높이를 잡아
    /// 화면 높이의 58%를 넘으면 비율을 유지한 채 줄인다.
    static func junctionWidth(containerSize: CGSize, image: UIImage, scale: Double) -> CGFloat {
        let aspect = junctionHeightOverWidth(image)
        let baseWidth = min(max(containerSize.width, 1) * junctionWidthFraction, junctionMaxWidth)
        var width = baseWidth * CGFloat(clampScale(scale))
        let maxHeight = max(120, containerSize.height * junctionMaxHeightFraction)
        if width * aspect > maxHeight {
            width = maxHeight / aspect
        }
        return max(60, width)
    }

    static func xOffset(_ offsetX: Double) -> CGFloat {
        CGFloat(clampOffsetX(offsetX))
    }

    static func yOffset(containerSize: CGSize, preset: String, offsetY: Double) -> CGFloat {
        containerSize.height * (RouteOverlayPreset.fraction(preset) - 0.5) + CGFloat(clampOffsetY(offsetY))
    }

    /// 화면 중심에서의 세로 오프셋(centerY offset)을 가장 가까운 프리셋과 남은 오프셋으로 나눈다.
    /// 드래그한 위치를 저장할 때 쓴다.
    static func descriptor(forCenterYOffset yOffset: CGFloat, containerHeight: CGFloat) -> (preset: String, offsetY: Double) {
        guard containerHeight > 0 else { return ("top", 0) }
        let targetFraction = Double(yOffset / containerHeight) + 0.5
        let nearest = RouteOverlayPreset.options.min {
            abs(RouteOverlayPreset.fraction($0) - targetFraction) < abs(RouteOverlayPreset.fraction($1) - targetFraction)
        } ?? "top"
        let base = containerHeight * (RouteOverlayPreset.fraction(nearest) - 0.5)
        let residual = Double(yOffset - base)
        return (nearest, clampOffsetY(residual))
    }
}

// MARK: - 계기판 공용 오버레이 레이어

/// 화면 위에 정션뷰·차선 안내를 설정된 위치·크기대로 띄운다.
/// 터치는 통과시켜 아래 버튼·스크롤을 막지 않는다.
struct RouteGuideOverlayLayer: View {
    var junctionImage: UIImage?
    var laneInfos: [RouteLaneInfo]
    var containerSize: CGSize

    @AppStorage(DriveSettingsKey.junctionGuideEnabled) private var junctionEnabled = true
    @AppStorage(DriveSettingsKey.laneGuideEnabled) private var laneEnabled = true
    @AppStorage(DriveSettingsKey.laneGuidePreset) private var lanePreset = RouteGuideMetrics.defaultLanePreset
    @AppStorage(DriveSettingsKey.laneGuideOffsetX) private var laneOffsetX = RouteGuideMetrics.defaultLaneOffsetX
    @AppStorage(DriveSettingsKey.laneGuideOffsetY) private var laneOffsetY = RouteGuideMetrics.defaultLaneOffsetY
    @AppStorage(DriveSettingsKey.laneGuideScale) private var laneScale = RouteGuideMetrics.defaultLaneScale

    var body: some View {
        let shownJunction: UIImage? = junctionEnabled ? junctionImage : nil
        let shownLanes: [RouteLaneInfo] = laneEnabled ? laneInfos : []
        ZStack {
            if let image = shownJunction {
                let kind = JunctionAspectKind.kind(for: image.size)
                JunctionGuideOverlayItem(image: image,
                                         containerSize: containerSize,
                                         kind: kind,
                                         isSample: false)
                    .id(kind)
            }
            if !shownLanes.isEmpty {
                LaneGuideView(lanes: shownLanes,
                              scale: CGFloat(RouteGuideMetrics.clampScale(laneScale)))
                    .offset(x: RouteGuideMetrics.xOffset(laneOffsetX),
                            y: RouteGuideMetrics.yOffset(containerSize: containerSize,
                                                         preset: lanePreset,
                                                         offsetY: laneOffsetY))
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .allowsHitTesting(false)
    }
}

/// 정션뷰 이미지의 비율 타입(가로형·세로형·정사각)에 저장된 위치·오프셋·크기로 카드를 띄운다.
private struct JunctionGuideOverlayItem: View {
    let image: UIImage
    let containerSize: CGSize
    let kind: JunctionAspectKind
    let isSample: Bool

    @AppStorage private var preset: String
    @AppStorage private var offsetX: Double
    @AppStorage private var offsetY: Double
    @AppStorage private var scale: Double

    init(image: UIImage, containerSize: CGSize, kind: JunctionAspectKind, isSample: Bool) {
        self.image = image
        self.containerSize = containerSize
        self.kind = kind
        self.isSample = isSample
        _preset = AppStorage(wrappedValue: RouteGuideMetrics.defaultJunctionPreset,
                             DriveSettingsKey.junctionGuidePresetKey(kind))
        _offsetX = AppStorage(wrappedValue: RouteGuideMetrics.defaultJunctionOffsetX,
                              DriveSettingsKey.junctionGuideOffsetXKey(kind))
        _offsetY = AppStorage(wrappedValue: RouteGuideMetrics.defaultJunctionOffsetY(kind),
                              DriveSettingsKey.junctionGuideOffsetYKey(kind))
        _scale = AppStorage(wrappedValue: RouteGuideMetrics.defaultJunctionScale(kind),
                            DriveSettingsKey.junctionGuideScaleKey(kind))
    }

    var body: some View {
        JunctionGuideCard(image: image,
                          width: RouteGuideMetrics.junctionWidth(containerSize: containerSize,
                                                                 image: image,
                                                                 scale: scale),
                          isSample: isSample)
            .offset(x: RouteGuideMetrics.xOffset(offsetX),
                    y: RouteGuideMetrics.yOffset(containerSize: containerSize,
                                                 preset: preset,
                                                 offsetY: offsetY))
    }
}

// MARK: - 샘플 콘텐츠 (계기판 배치 편집기용)

enum SampleGuideContent {
    /// 10차선 샘플(0.7.138): 실제 도로에서 나올 수 있는 가장 넓은 차선 수를 대표한다.
    /// 좌회전 포켓, 좌회전, 직진 추천(초록 유도선), 일반 직진, 직진+우회전,
    /// 버스전용(하늘색 유도선), 우회전 등 다양한 차선 조합을 담는다.
    /// scale 1.0에서 차선 줄 폭이 약 345pt(좌우 패딩 포함 369pt)로 아이폰 화면 폭 안에 들어온다.
    static let sampleLaneInfos: [RouteLaneInfo] = [
        // 1. 좌회전 포켓
        RouteLaneInfo(turnType: LaneTurnBit.leftTurn, highlightType: 0, suggest: 0,
                      pocketType: 1, busType: 0, facilityType: 0, colorType: -1),
        // 2. 좌회전
        RouteLaneInfo(turnType: LaneTurnBit.leftTurn, highlightType: 0, suggest: 0,
                      pocketType: 0, busType: 0, facilityType: 0, colorType: -1),
        // 3. 좌회전 + 직진 추천(초록 유도선)
        RouteLaneInfo(turnType: LaneTurnBit.leftTurn | LaneTurnBit.straight, highlightType: 1, suggest: 1,
                      pocketType: 0, busType: 0, facilityType: 0, colorType: 2),
        // 4. 직진 추천(초록 유도선)
        RouteLaneInfo(turnType: LaneTurnBit.straight, highlightType: 1, suggest: 1,
                      pocketType: 0, busType: 0, facilityType: 0, colorType: 2),
        // 5. 일반 직진
        RouteLaneInfo(turnType: LaneTurnBit.straight, highlightType: 0, suggest: 0,
                      pocketType: 0, busType: 0, facilityType: 0, colorType: -1),
        // 6. 일반 직진
        RouteLaneInfo(turnType: LaneTurnBit.straight, highlightType: 0, suggest: 0,
                      pocketType: 0, busType: 0, facilityType: 0, colorType: -1),
        // 7. 직진 + 우회전
        RouteLaneInfo(turnType: LaneTurnBit.straight | LaneTurnBit.rightTurn, highlightType: 0, suggest: 0,
                      pocketType: 0, busType: 0, facilityType: 0, colorType: -1),
        // 8. 직진 + 우회전
        RouteLaneInfo(turnType: LaneTurnBit.straight | LaneTurnBit.rightTurn, highlightType: 0, suggest: 0,
                      pocketType: 0, busType: 0, facilityType: 0, colorType: -1),
        // 9. 버스전용 직진(하늘색 유도선)
        RouteLaneInfo(turnType: LaneTurnBit.straight, highlightType: 0, suggest: 0,
                      pocketType: 0, busType: 1, facilityType: 0, colorType: 3),
        // 10. 우회전
        RouteLaneInfo(turnType: LaneTurnBit.rightTurn, highlightType: 0, suggest: 0,
                      pocketType: 0, busType: 0, facilityType: 0, colorType: -1)
    ]

    private static var junctionCache: [String: UIImage] = [:]

    /// 샘플 정션뷰 도식 이미지(가로형/세로형/정사각). 실제 이미지 비율이 제각각이어도
    /// 카드가 원본 비율대로 맞추는지 확인할 수 있게 세 가지 비율을 제공한다.
    static func junctionImage(aspect: String) -> UIImage {
        let key = GuideSampleAspect.normalized(aspect)
        if let cached = junctionCache[key] { return cached }
        let size: CGSize
        switch key {
        case "portrait": size = CGSize(width: 320, height: 480)
        case "square": size = CGSize(width: 400, height: 400)
        default: size = CGSize(width: 520, height: 330)
        }
        let image = drawJunction(size: size, aspect: key)
        junctionCache[key] = image
        return image
    }

    /// 교차로 확대도 도식: 세로 도로에서 올라와 왼쪽으로 꺾이는 파란 경로선 + 차로 구분선·직진 화살표.
    private static func drawJunction(size: CGSize, aspect: String) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let W = size.width, H = size.height
            let cg = ctx.cgContext
            let minSide = min(W, H)
            let roadColor = UIColor(white: 0.24, alpha: 1.0)
            let cx = W * (aspect == "portrait" ? 0.55 : 0.52)
            let cy = H * (aspect == "portrait" ? 0.36 : 0.44)
            let vRoadW = aspect == "portrait" ? W * 0.46 : min(W * 0.34, H * 0.46)
            let hRoadH = aspect == "portrait" ? H * 0.20 : min(W * 0.28, H * 0.34)

            // 도로면
            cg.setFillColor(roadColor.cgColor)
            cg.fill(CGRect(x: cx - vRoadW / 2, y: 0, width: vRoadW, height: H))
            cg.fill(CGRect(x: 0, y: cy - hRoadH / 2, width: W, height: hRoadH))

            // 차로 구분선(점선)
            let divider = UIColor(white: 0.85, alpha: 0.38)
            let lineW = max(1.5, minSide * 0.010)
            let dash: [CGFloat] = [minSide * 0.035, minSide * 0.028]
            func dashed(_ a: CGPoint, _ b: CGPoint) {
                cg.saveGState()
                cg.setStrokeColor(divider.cgColor)
                cg.setLineWidth(lineW)
                cg.setLineDash(phase: 0, lengths: dash)
                cg.move(to: a)
                cg.addLine(to: b)
                cg.strokePath()
                cg.restoreGState()
            }
            let vx = vRoadW * 0.17
            let hy = hRoadH * 0.17
            dashed(CGPoint(x: cx - vx, y: 2), CGPoint(x: cx - vx, y: cy - hRoadH / 2 - 4))
            dashed(CGPoint(x: cx - vx, y: cy + hRoadH / 2 + 4), CGPoint(x: cx - vx, y: H - 2))
            dashed(CGPoint(x: cx + vx, y: 2), CGPoint(x: cx + vx, y: cy - hRoadH / 2 - 4))
            dashed(CGPoint(x: cx + vx, y: cy + hRoadH / 2 + 4), CGPoint(x: cx + vx, y: H - 2))
            dashed(CGPoint(x: 2, y: cy - hy), CGPoint(x: cx - vRoadW / 2 - 4, y: cy - hy))
            dashed(CGPoint(x: 2, y: cy + hy), CGPoint(x: cx - vRoadW / 2 - 4, y: cy + hy))

            // 파란 경로선: 아래에서 위로 → 교차로에서 왼쪽으로 꺾는다.
            let routeColor = UIColor(red: 0.18, green: 0.50, blue: 1.0, alpha: 1.0)
            let cornerR = min(vRoadW, hRoadH) * 0.42
            let tip = CGPoint(x: W * 0.05, y: cy)
            let headLen = minSide * 0.14
            let headHalf = minSide * 0.10
            let route = UIBezierPath()
            route.move(to: CGPoint(x: cx, y: H * 0.985))
            route.addLine(to: CGPoint(x: cx, y: cy + cornerR))
            route.addArc(withCenter: CGPoint(x: cx - cornerR, y: cy + cornerR), radius: cornerR,
                         startAngle: 0, endAngle: -.pi / 2, clockwise: false)
            route.addLine(to: CGPoint(x: tip.x + headLen - 2, y: cy))
            route.lineWidth = minSide * 0.075
            route.lineCapStyle = .round
            route.lineJoinStyle = .round
            routeColor.setStroke()
            route.stroke()
            let head = UIBezierPath()
            head.move(to: tip)
            head.addLine(to: CGPoint(x: tip.x + headLen, y: cy - headHalf))
            head.addLine(to: CGPoint(x: tip.x + headLen, y: cy + headHalf))
            head.close()
            routeColor.setFill()
            head.fill()

            // 옆 차로의 흰색 직진 화살표
            let laneCenter = cx + vRoadW * 0.30
            let white = UIColor(white: 0.92, alpha: 0.85)
            let stem = UIBezierPath()
            stem.move(to: CGPoint(x: laneCenter, y: H * 0.95))
            stem.addLine(to: CGPoint(x: laneCenter, y: H * 0.82))
            stem.lineWidth = minSide * 0.035
            stem.lineCapStyle = .round
            white.setStroke()
            stem.stroke()
            let arrowHead = UIBezierPath()
            arrowHead.move(to: CGPoint(x: laneCenter, y: H * 0.75))
            arrowHead.addLine(to: CGPoint(x: laneCenter - minSide * 0.05, y: H * 0.83))
            arrowHead.addLine(to: CGPoint(x: laneCenter + minSide * 0.05, y: H * 0.83))
            arrowHead.close()
            white.setFill()
            arrowHead.fill()
        }
    }
}
