import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - TBT 화살표 (한국식 세로 유턴 아이콘)
//
// 카카오 guides[].type=3 또는 안내 문구에 "유턴"이 있으면 SF Symbol
// `arrow.uturn.left`(옆으로 누운 ↩) 대신 한국 도로표지판·내비게이션과 같은
// 세로 유턴 모양(오른쪽 아래에서 위로 올라가 반원을 그리고 왼쪽 아래로 내려오는 화살표)을
// 직접 그린다. 나머지 방향은 지금처럼 SF Symbol을 그대로 쓴다.
//
// 메인 배너(Dashboard)·그다음 안내·경로 상세 목록·내비 모드(NaviMode)·PiP(PiPManager)·
// 잠금화면 위젯(DriveLogWidget)이 모두 이 파일의 `TurnIcon`을 쓴다.
// PiP는 `ImageRenderer(PiPMinimalView(...))`로 SwiftUI 뷰를 그대로 UIImage로 만들므로
// 커스텀 Shape도 그대로 렌더링된다. 직접 UIImage가 필요할 때는 `TurnIcon.uiImage`를 쓴다.

/// 유턴 화살표를 뜻하는 내부 토큰. SF Symbol 이름이 아니므로 `TurnIcon`에서만 해석한다.
enum TurnSymbol {
    static let uturn = "drivelog.turn.uturn"

    static func isUturn(_ symbol: String) -> Bool { symbol == uturn }
}

/// TBT 위치가 모두 쓰는 화살표 뷰. 유턴이면 커스텀 세로 유턴, 그 밖에는 SF Symbol을
/// 같은 크기·굵기로 그린다. 색은 주위에서 적용한 `.foregroundStyle(...)`을 따른다.
struct TurnIcon: View {
    let symbol: String
    let size: CGFloat
    var weight: Font.Weight = .bold

    var body: some View {
        if TurnSymbol.isUturn(symbol) {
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
