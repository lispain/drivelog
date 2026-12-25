import SwiftUI

/// 단속 아이콘의 확정 시각 값(사용자 확정, 2026-12-17 미리보기 기준).
///
/// 값은 모두 **원 지름(diameter)에 대한 비율**이라 어떤 크기로 그려도 같은 모양이 유지된다.
/// 임시 튜닝 화면에서 맞춘 "수치 복사" 값을 그대로 고정했다. 앱·PiP·위젯(`DriveLogWidget`)이
/// 모두 이 상수를 쓰므로 어디서 그려도 같은 모양이 된다.
enum CameraIconStyle {
    // 일반 단속
    /// 테두리 두께(지름 대비). 지름 100일 때 6.5pt.
    static let generalRingRatio: CGFloat = 0.065
    /// 일반 단속 숫자 크기 배율. 기준 크기(1자리 0.56·2자리 0.48·3자리 0.40)에 곱한다.
    static let generalNumberScale: CGFloat = 0.900
    /// 일반 단속 숫자 가로/세로 오프셋(지름 대비). 튜닝 수치 그대로(거의 가운데).
    static let generalNumberDX: CGFloat = 0.002
    static let generalNumberDY: CGFloat = 0.004
    /// 주행 화면(속도계 오른쪽 아래)에서 쓰는 일반 단속 아이콘 지름.
    static let generalDiameter: CGFloat = 94.2

    // 구간 단속
    /// 테두리 두께(지름 대비). 지름 100일 때 6.0pt.
    static let sectionRingRatio: CGFloat = 0.060
    /// "구간" 글자 크기 배율. 기준 0.24에 곱한다.
    static let sectionLabelScale: CGFloat = 0.960
    /// "구간" 글자 세로 오프셋(지름 대비).
    /// 튜닝에서는 "기준 −12%에 더해집니다"였고 확정 수치는 −7.4%였으므로
    /// 합계 −0.12 + (−0.074) = **−0.194** 가 미리보기와 같은 위치다.
    static let sectionLabelDY: CGFloat = -0.194
    /// 구간 제한속도 숫자 크기 배율. 기준 0.41에 곱한다.
    static let sectionNumberScale: CGFloat = 1.010
    /// 구간 제한속도 숫자 세로 오프셋(지름 대비).
    /// 튜닝에서는 "기준 +17%에 더해집니다"였고 확정 수치는 −5.6%였으므로
    /// 합계 +0.17 + (−0.056) = **+0.114** 가 미리보기와 같은 위치다.
    static let sectionNumberDY: CGFloat = 0.114
    /// 주행 화면에서 쓰는 구간 단속 아이콘 지름.
    static let sectionDiameter: CGFloat = 94.0
}

/// 과속단속/구간단속 알림 아이콘 (사용자 확정값, 2026-12-17).
///
/// 모든 수치는 `CameraIconStyle`의 확정 상수를 그대로 쓴다(임시 튜닝 UI 없음).
/// - 일반: 테두리 6.5%, 숫자 90.0%, 위치 (0.2%, 0.4%)
/// - 구간: 테두리 6.0%, "구간" 96.0% · 세로 -19.4%, 숫자 101.0% · 세로 +11.4%
/// - 후면: 구간과 같은 구성 그대로 라벨만 "후면"(테두리·글자 크기·위치·숫자 모두 구간과 동일)
/// 현재 속도는 아이콘에 넣지 않는다.
struct CameraAlertIcon: View {
    let limitKmh: Int?
    /// 남은 거리(m). nil이면 아래 빨간 배지를 그리지 않는다(표지판만).
    var distanceM: Double? = nil
    var isSection: Bool = false
    /// 뒤에서 찍는 후면 단속. `isSection`이 참이면 구간 표시가 우선이라 쓰이지 않는다.
    var isBackward: Bool = false
    var sectionAvgSpeedKmh: Int? = nil
    var diameter: CGFloat = 100
    /// 다이나믹 아일랜드처럼 공간이 작을 때 검은 평균속도 상단을 뺀다(원만 표시).
    var showsSectionHeader: Bool = true

    /// 상단 라벨(구간·후면)을 쓰는 모양인지. 후면은 구간과 완전히 같은 구성으로 그린다.
    private var usesTopLabel: Bool { isSection || isBackward }

    private var ringWidth: CGFloat {
        // 진단 24 이전과 같은 하한(4pt)을 둔다. 위젯의 작은 원(22~52pt)에서도 테두리가 보이게 한다.
        max(4, diameter * (usesTopLabel ? CameraIconStyle.sectionRingRatio : CameraIconStyle.generalRingRatio))
    }
    private var red: Color { Color(red: 0.949, green: 0.282, blue: 0.302) }

    /// 일반 단속 제한속도 숫자 크기: 기본 비율 × 배율(90.0%).
    private var generalNumberSize: CGFloat {
        let base: CGFloat
        switch String(limitKmh ?? 0).count {
        case 1: base = 0.56
        case 2: base = 0.48
        default: base = 0.40
        }
        return diameter * base * CameraIconStyle.generalNumberScale
    }

    var body: some View {
        VStack(spacing: 0) {
            if isSection && showsSectionHeader {
                sectionHeader
                    .padding(.bottom, -diameter * 0.18)
                    .zIndex(0)
            }
            sign
                .zIndex(1)
            if let distanceM {
                distanceBadge(distanceM)
                    .padding(.top, -diameter * 0.13)
                    .zIndex(2)
            }
        }
        .fixedSize()
    }

    /// 구간단속 검은 상단: 평균속도 글자 + 노란 평균 숫자.
    private var sectionHeader: some View {
        CameraSectionAvgBox(avgSpeedKmh: sectionAvgSpeedKmh, diameter: diameter)
    }

    /// 흰 원 + 빨간 테두리 표지판.
    private var sign: some View {
        ZStack {
            Circle().fill(Color.white)
            Circle().strokeBorder(red, lineWidth: ringWidth)
            if usesTopLabel {
                // 상단 라벨: 구간 / 후면 — 기본 0.24 × 96.0%, 세로 -19.4%.
                Text(isSection ? "구간" : "후면")
                    .font(.system(size: diameter * 0.24 * CameraIconStyle.sectionLabelScale, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .offset(x: 0, y: diameter * CameraIconStyle.sectionLabelDY)
                // 아래 숫자: 기본 0.41 × 101.0%, 세로 +11.4%.
                Text(limitKmh.map { "\($0)" } ?? "-")
                    .font(.system(size: diameter * 0.41 * CameraIconStyle.sectionNumberScale, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: diameter * 0.66)
                    .offset(x: 0, y: diameter * CameraIconStyle.sectionNumberDY)
            } else {
                // 일반 숫자: 90.0%, 가로 0.2%·세로 0.4%, 굵기 600.
                Text(limitKmh.map { "\($0)" } ?? "-")
                    .font(.system(size: generalNumberSize, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: diameter * 0.66)
                    .offset(x: diameter * CameraIconStyle.generalNumberDX,
                            y: diameter * CameraIconStyle.generalNumberDY)
            }
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: Color.black.opacity(0.35), radius: 6, x: 0, y: 2)
    }

    /// 아래 빨간 배지: 남은 거리 (예: 13m, 4.6km).
    private func distanceBadge(_ meters: Double) -> some View {
        Text(Self.distanceText(meters))
            .font(.system(size: diameter * 0.24, weight: .heavy))
            .foregroundStyle(Color.white)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, diameter * 0.14)
            .frame(minWidth: diameter * 1.08, minHeight: diameter * 0.38)
            .background(red)
            .clipShape(RoundedRectangle(cornerRadius: diameter * 0.09, style: .continuous))
            .shadow(color: Color.black.opacity(0.3), radius: 4, x: 0, y: 2)
    }

    static func distanceText(_ meters: Double) -> String {
        meters >= 1000
            ? String(format: "%.1fkm", meters / 1000)
            : "\(Int(meters.rounded()))m"
    }
}

/// 구간단속 평균속도 표시(0.7.130: 구간 표지판과 분리해 따로 배치·크기 조절).
/// 배경 없이 투명하게 "평균속도" 글자 + 노란 평균 숫자만 표시한다(0.7.134).
struct CameraSectionAvgBox: View {
    var avgSpeedKmh: Int?
    var diameter: CGFloat = 100

    var body: some View {
        VStack(spacing: diameter * 0.01) {
            Text("평균속도")
                .font(.system(size: diameter * 0.20, weight: .bold))
                .foregroundStyle(Color.white)
                .shadow(color: Color.black.opacity(0.6), radius: 3, x: 0, y: 1)
            Text(avgSpeedKmh.map { "\($0)" } ?? "-")
                .font(.system(size: diameter * 0.34, weight: .heavy))
                .foregroundStyle(Color.yellow)
                .monospacedDigit()
                .shadow(color: Color.black.opacity(0.6), radius: 3, x: 0, y: 1)
        }
        .lineLimit(1)
        .padding(.top, diameter * 0.08)
        .padding(.bottom, diameter * 0.22)
        .frame(width: diameter * 1.04)
    }
}

