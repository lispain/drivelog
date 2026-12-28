import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - TBT 화살표 (한국식 세로 유턴 · 회전교차로 시계판 아이콘)
//
// 카카오 guides[].type=3 또는 안내 문구에 "유턴"이 있으면 SF Symbol
// `arrow.uturn.left`(옆으로 누운 ↩) 대신 한국 도로표지판·내비게이션과 같은
// 세로 유턴 모양(오른쪽 아래에서 위로 올라가 반원을 그리고 왼쪽 아래로 내려오는 화살표)을
// 직접 그린다. 회전교차로 출구 안내(코드 30~41·70~81, 안내 문구 "회전교차로 N시 방향")는
// 출구 시각(1~12시)을 담은 시계판 아이콘을 그린다(0.8.12). 나머지 방향은 지금처럼 SF Symbol을 그대로 쓴다.
//
// 메인 배너(Dashboard)·그다음 안내·경로 상세 목록·내비 모드(NaviMode)·PiP(PiPManager)·
// 잠금화면 위젯(DriveLogWidget)이 모두 이 파일의 `TurnIcon`을 쓴다.
// PiP는 `ImageRenderer(PiPMinimalView(...))`로 SwiftUI 뷰를 그대로 UIImage로 만들므로
// 커스텀 Shape도 그대로 렌더링된다. 직접 UIImage가 필요할 때는 `TurnIcon.uiImage`를 쓴다.

/// 유턴·회전교차로 화살표를 뜻하는 내부 토큰. SF Symbol 이름이 아니므로 `TurnIcon`에서만 해석한다.
enum TurnSymbol {
    static let uturn = "drivelog.turn.uturn"
    /// 회전교차로 출구 시각(1~12시)을 담은 토큰의 앞부분. 예: `drivelog.roundabout.3`.
    private static let roundaboutPrefix = "drivelog.roundabout."

    static func isUturn(_ symbol: String) -> Bool { symbol == uturn }

    /// 회전교차로 출구 시각(1~12시, 12시는 직진 맞은편) 토큰.
    static func roundabout(hour: Int) -> String {
        "\(roundaboutPrefix)\(min(12, max(1, hour)))"
    }

    /// 토큰에서 회전교차로 출구 시각을 읽는다. 회전교차로 토큰이 아니면 nil.
    static func roundaboutHour(_ symbol: String) -> Int? {
        guard symbol.hasPrefix(roundaboutPrefix) else { return nil }
        guard let hour = Int(symbol.dropFirst(roundaboutPrefix.count)), (1...12).contains(hour) else { return nil }
        return hour
    }

    /// 안내 문구("회전교차로 3시 방향"·"로터리 11시 방향")에서 출구 시각을 읽는다.
    /// "11시"가 "1시"를, "12시"가 "2시"를 포함하므로 12시부터 내려가며 먼저 찾는다.
    static func roundaboutHour(in guidance: String) -> Int? {
        guard guidance.contains("회전교차로") || guidance.contains("로터리") else { return nil }
        for hour in stride(from: 12, through: 1, by: -1) where guidance.contains("\(hour)시") {
            return hour
        }
        return nil
    }
}

/// TBT 위치가 모두 쓰는 화살표 뷰. 유턴이면 커스텀 세로 유턴, 회전교차로면 출구 시계판,
/// 그 밖에는 SF Symbol을 같은 크기·굵기로 그린다. 색은 주위에서 적용한 `.foregroundStyle(...)`을 따른다.
struct TurnIcon: View {
    let symbol: String
    let size: CGFloat
    var weight: Font.Weight = .bold

    var body: some View {
        if let hour = TurnSymbol.roundaboutHour(symbol) {
            KoreanRoundaboutIcon(hour: hour, size: size, weight: weight)
        } else if TurnSymbol.isUturn(symbol) {
            KoreanUturnIcon(size: size, weight: weight)
        } else {
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
        }
    }
}

#if canImport(UIKit)
extension TurnIcon {
    /// SwiftUI 뷰를 거치지 않고 UIImage가 바로 필요한 곳(예: PiP 프레임 직접 합성)을 위한 렌더러.
    @MainActor
    static func uiImage(symbol: String, size: CGFloat, weight: Font.Weight = .bold,
                        color: UIColor = .white) -> UIImage? {
        let view = TurnIcon(symbol: symbol, size: size, weight: weight)
            .foregroundStyle(Color(color))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        return renderer.uiImage
    }
}
#endif

/// 한국식 세로 유턴 아이콘.
/// 100×100 기준 좌표에 그려 어떤 크기로도 같은 모양을 유지한다.
/// 오른쪽 아래(82, 85)에서 위로 올라가 위쪽 반원(중심 54, 41 · 반지름 28)을 그리고
/// 왼쪽 아래(26, 71)로 내려와 아래를 가리키는 삼각 화살촉으로 끝난다.
struct KoreanUturnIcon: View {
    let size: CGFloat
    var weight: Font.Weight = .bold

    /// SF Symbol 굵기와 맞춘 선 두께(정사각형 한 변 대비).
    private var strokeWidth: CGFloat {
        let ratio: CGFloat
        switch weight {
        case .heavy, .black: ratio = 0.13
        case .bold: ratio = 0.115
        case .semibold: ratio = 0.10
        default: ratio = 0.09
        }
        return size * ratio
    }

    var body: some View {
        ZStack {
            KoreanUturnStemShape()
                .stroke(ForegroundStyle(),
                        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
            KoreanUturnHeadShape()
                .fill(ForegroundStyle())
        }
        .frame(width: size, height: size)
    }
}

/// 100×100 기준 좌표를 화면 사각형 안 정사각형(가운데 정렬)으로 옮긴다.
private func uturnUnitPoint(_ x: CGFloat, _ y: CGFloat, in rect: CGRect) -> CGPoint {
    let side = min(rect.width, rect.height)
    let scale = side / 100
    let originX = rect.midX - side / 2
    let originY = rect.midY - side / 2
    return CGPoint(x: originX + x * scale, y: originY + y * scale)
}

/// 유턴의 세로줄과 위쪽 반원(화살촉 제외) 중심선.
struct KoreanUturnStemShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { uturnUnitPoint(x, y, in: rect) }
        // 반지름 28 반원을 네 조각 베지어 대신 두 조각(위쪽 반원)으로 그린다.
        let kappa: CGFloat = 28 * 0.5522847498
        var path = Path()
        // 오른쪽 아래에서 위로 올라간다.
        path.move(to: p(82, 85))
        path.addLine(to: p(82, 41))
        // 반원: 오른쪽(82, 41) → 꼭대기(54, 13) → 왼쪽(26, 41).
        path.addCurve(to: p(54, 13), control1: p(82, 41 - kappa), control2: p(54 + kappa, 13))
        path.addCurve(to: p(26, 41), control1: p(54 - kappa, 13), control2: p(26, 41 - kappa))
        // 왼쪽 아래로 내려온다(화살촉 안쪽까지).
        path.addLine(to: p(26, 71))
        return path
    }
}

/// 아래를 가리키는 삼각 화살촉.
struct KoreanUturnHeadShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { uturnUnitPoint(x, y, in: rect) }
        var path = Path()
        path.move(to: p(26, 93))
        path.addLine(to: p(11.5, 67.5))
        path.addLine(to: p(40.5, 67.5))
        path.closeSubpath()
        return path
    }
}

// MARK: - 회전교차로 출구 시계판 아이콘 (0.8.12)

/// 회전교차로 출구 시계판 아이콘.
/// 깔끔한 시안 그대로 100×100 기준 좌표에 그린다: 가는 반투명 원형 트랙(아직 안 지나간 부분),
/// 6시 진입점에서 출구 시각까지 반시계 방향으로 도는 굵은 진행 호, 출구 방향 바깥쪽 화살촉.
/// 색은 주위 `.foregroundStyle`을 따르고 트랙만 불투명도를 낮춰(32%) PiP·다이내믹 아일랜드·위젯의
/// 작은 크기에서도 갈 길과 트랙이 또렷이 구분된다.
struct KoreanRoundaboutIcon: View {
    let hour: Int
    let size: CGFloat
    var weight: Font.Weight = .bold

    /// 트랙·진행 호의 불투명도. 트랙만 낮추고 진행 호·화살촉·진입점은 100%로 그린다.
    private static let trackOpacity: Double = 0.32

    /// SF Symbol 굵기와 맞춘 선 두께(화면 pt). 작은 크기에서는 최소 1.2pt를 보장한다.
    private var lineWidth: CGFloat {
        let ratio: CGFloat
        switch weight {
        case .heavy, .black: ratio = 0.072
        case .bold: ratio = 0.0645
        case .semibold: ratio = 0.057
        default: ratio = 0.051
        }
        return max(size * ratio, 1.2)
    }

    /// 원 두께를 원 반지름에 대한 비율로. 화살촉 연결부가 이 두께에 맞춰진다.
    private var thicknessRatio: CGFloat {
        let radiusInPoints = size * RoundaboutGeometry.radius / RoundaboutGeometry.unitSide
        return radiusInPoints > 0 ? lineWidth / radiusInPoints : 0.215
    }

    var body: some View {
        ZStack {
            RoundaboutTrackShape()
                .stroke(ForegroundStyle(),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                .opacity(Self.trackOpacity)
            RoundaboutRouteShape(hour: hour)
                .stroke(ForegroundStyle(),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            RoundaboutArrowShape(hour: hour, thicknessRatio: thicknessRatio)
                .fill(ForegroundStyle())
            RoundaboutEntryDotShape()
                .fill(ForegroundStyle())
        }
        .frame(width: size, height: size)
    }
}

/// 100×100 기준 좌표(원 중심 50,50 · 중심선 반지름 30)를 화면 사각형 안 정사각형으로 옮긴다.
/// 화살촉 끝 반지름이 약 47.5라 프레임(반지름 50) 밖으로 잘리지 않는다.
private enum RoundaboutGeometry {
    static let unitSide: CGFloat = 100
    static let radius: CGFloat = 30

    static func map(_ x: CGFloat, _ y: CGFloat, in rect: CGRect) -> CGPoint {
        let scale = min(rect.width, rect.height) / unitSide
        return CGPoint(x: rect.midX + (x - 50) * scale, y: rect.midY + (y - 50) * scale)
    }

    /// 12시 = 0°, 시계 방향 30° 간격인 시계판 각도 위의 점.
    static func point(hourDeg deg: CGFloat, radius r: CGFloat, in rect: CGRect) -> CGPoint {
        let angle = (deg - 90) * .pi / 180
        return map(50 + r * cos(angle), 50 + r * sin(angle), in: rect)
    }
}

/// 아직 지나가지 않은 회전교차로 트랙(전체 원).
struct RoundaboutTrackShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let scale = min(rect.width, rect.height) / RoundaboutGeometry.unitSide
        let r = RoundaboutGeometry.radius * scale
        path.addEllipse(in: CGRect(x: rect.midX - r, y: rect.midY - r, width: r * 2, height: r * 2))
        return path
    }
}

/// 6시 진입점에서 출구 시각까지 반시계 방향으로 도는 진행 호.
struct RoundaboutRouteShape: Shape {
    let hour: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let exitDeg = CGFloat((hour % 12) * 30)
        let entryDeg: CGFloat = 180
        var span = (entryDeg - exitDeg).truncatingRemainder(dividingBy: 360)
        if span <= 0 { span += 360 }
        let steps = max(16, Int(span / 3))
        for step in 0...steps {
            let deg = entryDeg - span * CGFloat(step) / CGFloat(steps)
            let p = RoundaboutGeometry.point(hourDeg: deg, radius: RoundaboutGeometry.radius, in: rect)
            if step == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }
}

/// 출구 방향 바깥쪽으로 뻗는 화살촉. 밑동이 원 두께에 맞춰 붙어 진행 호와 매끄럽게 이어진다.
struct RoundaboutArrowShape: Shape {
    let hour: Int
    let thicknessRatio: CGFloat

    func path(in rect: CGRect) -> Path {
        let exitDeg = CGFloat((hour % 12) * 30)
        let theta = exitDeg * .pi / 180
        let ux = sin(theta), uy = -cos(theta)   // 원 중심에서 출구 방향으로 나가는 단위벡터
        let px = cos(theta), py = sin(theta)    // 진행 방향에 수직
        let r = RoundaboutGeometry.radius
        let w = r * thicknessRatio
        let headLen = r * 0.56
        let headW = r * 0.50
        let baseR = r + w * 0.10
        let tipR = baseR + headLen
        func pt(_ radial: CGFloat, _ lateral: CGFloat) -> CGPoint {
            RoundaboutGeometry.map(50 + ux * radial + px * lateral,
                                   50 + uy * radial + py * lateral, in: rect)
        }
        var path = Path()
        path.move(to: pt(tipR, 0))
        path.addLine(to: pt(baseR, headW / 2))
        path.addLine(to: pt(r - w * 0.5, w * 0.5))
        path.addLine(to: pt(r - w * 0.5, -w * 0.5))
        path.addLine(to: pt(baseR, -headW / 2))
        path.closeSubpath()
        return path
    }
}

/// 6시 진입점의 점. 반투명 트랙 위에 진한 점으로 진입 위치를 표시한다.
struct RoundaboutEntryDotShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / RoundaboutGeometry.unitSide
        let c = RoundaboutGeometry.point(hourDeg: 180, radius: RoundaboutGeometry.radius, in: rect)
        let rad = RoundaboutGeometry.radius * 0.16 * scale
        var path = Path()
        path.addEllipse(in: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2))
        return path
    }
}

