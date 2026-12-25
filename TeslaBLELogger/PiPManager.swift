import AVFoundation
import AVKit
import CoreMedia
import SwiftUI
import UIKit

// MARK: - 공유 주행 상태 (대시보드 뷰와 무관하게 유지)
//
// PiP·라이브 액티비티처럼 화면 밖 표시가 읽는 값은 여기 모아 둔다.
// 차량 속도(BLE 샘플)와 폰 GPS 속도를 각각 받아, GPS를 우선으로 보여 준다
// (2026-12-18 사용자 확정: "gps우선으로").
// 단속 카메라는 카카오 안전운행(KakaoSafetyService.shared)을 우선하고
// 없으면 OSM(SpeedCameraService.shared), 도로 제한속도는
// SpeedLimitService.shared에서 PiP 타이머가 직접 읽는다.

@MainActor
final class DriveLiveState: ObservableObject {
    static let shared = DriveLiveState()

    // 아래 네 값은 이 클래스 안에서만 읽는 원본 속도·시각이라 @Published로 전파하지
    // 않는다(0.7.165). 화면이 보는 건 블렌딩된 smoothedSpeedKmh뿐인데, 전에는
    // 샘플·GPS마다 시각 대입만으로 대시보드가 다시 그려졌다.
    private(set) var vehicleSpeedKmh: Double?
    private var vehicleUpdatedAt: Date = .distantPast
    private(set) var gpsSpeedKmh: Double?
    private var gpsUpdatedAt: Date = .distantPast
    /// 마지막 GPS 수평 정확도(m). 음수면 측정 불가.
    private var gpsHorizontalAccuracy: Double = -1
    /// 마지막 GPS 속도 정확도(m/s). 음수면 측정 불가.
    private var gpsSpeedAccuracy: Double = -1
    /// 블렌딩·스무딩을 거친 표시 속도. 소스가 바뀌어도 출렁이지 않게
    /// 목표 속도를 향해 짧은 시간상수로 따라간다.
    @Published private(set) var smoothedSpeedKmh: Double?
    private var smoothedUpdatedAt: Date = .distantPast
    /// 기어 표시(P/R/N/D/-). 차량 샘플마다 AppModel이 갱신한다.
    @Published private(set) var gearLabel: String = "-"
    /// 배터리 잔량(%). 경로 안내가 없을 때 PiP 하단 정보 바에 쓴다.
    @Published private(set) var batteryPercent: Int?
    /// 기록 중인 이번 구간 거리(km). 기록 중이 아니면 nil.
    @Published private(set) var activeTripDistanceKm: Double?
    /// 차량 BLE 샘플이 살아 있는지(AppModel.isBLESampleFresh, 0.7.120).
    /// false('연결 대기 중')면 폰 GPS 속도를 차량 속도처럼 표시하지 않고 `-`(nil)로 둔다.
    @Published private(set) var isVehicleConnected = false

    private init() {}

    /// 차량 BLE 연결 여부를 반영한다(0.7.120).
    /// 끊기면 계기판·PiP·잠금화면 속도를 폰 GPS로 채우지 않고 비운다.
    func updateVehicleConnected(_ connected: Bool) {
        guard isVehicleConnected != connected else { return }
        isVehicleConnected = connected
        recomputeDisplaySpeed()
    }

    func updateVehicleSpeed(_ kmh: Double?) {
        guard let kmh else { return }
        let speed = max(0, kmh)
        // 같은 값이어도 @Published를 덮어쓰지 않아 불필요한 뷰 갱신을 막는다(0.7.139).
        if vehicleSpeedKmh != speed { vehicleSpeedKmh = speed }
        vehicleUpdatedAt = Date()
        recomputeDisplaySpeed()
    }

    /// CLLocation.speed(m/s). 음수면 측정 불가라 무시한다.
    /// 정확도도 함께 받아, GPS가 약해지면 BLE로 빠르게 넘기는 판단에 쓴다.
    func updateGPSSpeed(metersPerSecond: Double,
                        horizontalAccuracy: Double = -1,
                        speedAccuracy: Double = -1) {
        // 정확도가 나빠진 사실 자체는 속도값이 없어도 기록한다.
        // 그래야 터널 진입처럼 속도 측정이 끊기는 순간 BLE로 바로 넘어간다.
        gpsHorizontalAccuracy = horizontalAccuracy
        gpsSpeedAccuracy = speedAccuracy
        if metersPerSecond >= 0 {
            let speed = metersPerSecond * 3.6
            if gpsSpeedKmh != speed { gpsSpeedKmh = speed }
            gpsUpdatedAt = Date()
        }
        recomputeDisplaySpeed()
    }

    /// PiP 왼쪽 기어 배지(P/R/N/D).
    func updateGear(_ gear: Gear) {
        // unknown 샘플로 PiP 기어 배지를 '-'로 지우지 않는다.
        guard gear != .unknown else { return }
        let label = gear.label
        if gearLabel != label { gearLabel = label }
    }

    /// PiP 하단 정보 바의 배터리 잔량.
    func updateBattery(_ percent: Int?) {
        if batteryPercent != percent { batteryPercent = percent }
    }

    /// PiP 하단 정보 바의 이번 구간 거리(기록 중이 아니면 nil).
    func updateActiveTripDistance(_ km: Double?) {
        if activeTripDistanceKm != km { activeTripDistanceKm = km }
    }

    /// 표시할 속도 — **GPS 우선**(2026-12-18 확정)이되, GPS 정확도가
    /// 나빠지거나 갱신이 늦어지면 10초를 기다리지 않고 BLE 속도로 빠르게
    /// 넘어간다(0.7.89). 전환은 가중 블렌딩 + 스무딩으로 출렁임을 막는다.
    /// 둘 다 오래됐으면 nil(오래된 속도를 현재 속도처럼 보여 주지 않는다).
    var displaySpeedKmh: Double? {
        // BLE 미연결('연결 대기 중')에는 폰 GPS 속도(걸음 속도)를 차량 속도로 보여 주지 않는다(0.7.120).
        guard isVehicleConnected else { return nil }
        let now = Date()
        let gpsFresh = gpsSpeedKmh != nil && now.timeIntervalSince(gpsUpdatedAt) < 10
        let vehicleFresh = vehicleSpeedKmh != nil && now.timeIntervalSince(vehicleUpdatedAt) < 10
        guard gpsFresh || vehicleFresh else { return nil }
        // 갱신은 GPS/BLE 업데이트 쪽에서만 한다. 뷰가 읽는 도중
        // @Published를 바꾸면 SwiftUI 경고·루프가 생길 수 있다.
        return smoothedSpeedKmh
    }

    /// 0.2초(5Hz) 일정 거리 보간에 쓰는 최신 주행 속도(0.7.109).
    /// 테슬라 BLE 연결로 실시간 속도가 들어오고 있으면 그 값을 우선하고(주행 폴링 0.2초),
    /// 연결이 없거나 끊겼으면 폰 GPS 속도를 쓴다. 둘 다 오래됐으면 nil.
    var interpolationSpeedKmh: Double? {
        let now = Date()
        if let vehicle = vehicleSpeedKmh, now.timeIntervalSince(vehicleUpdatedAt) < 3 {
            return vehicle
        }
        if let gps = gpsSpeedKmh, now.timeIntervalSince(gpsUpdatedAt) < 10 {
            return gps
        }
        if let vehicle = vehicleSpeedKmh, now.timeIntervalSince(vehicleUpdatedAt) < 10 {
            return vehicle
        }
        return nil
    }

    /// GPS 신뢰 가중치(0~1). 정확도·신선도가 나빠질수록 0에 가까워져
    /// BLE 속도로 자연스럽게 넘어간다. 경계에서 갑자기 바뀌지 않도록
    /// 구간을 두고 선형으로 줄인다(히스테리시스 역할).
    private func gpsWeight(now: Date) -> Double {
        guard gpsSpeedKmh != nil else { return 0 }
        let age = now.timeIntervalSince(gpsUpdatedAt)
        // 갱신 신선도: 1.5초까지 온전, 3초면 0 (예전 10초 대기 제거)
        let ageWeight: Double
        if age <= 1.5 {
            ageWeight = 1
        } else if age >= 3 {
            ageWeight = 0
        } else {
            ageWeight = 1 - (age - 1.5) / 1.5
        }
        // 수평 정확도: 15m 이하면 온전, 50m 이상이면 0
        let accuracyWeight: Double
        if gpsHorizontalAccuracy < 0 {
            accuracyWeight = 0
        } else if gpsHorizontalAccuracy <= 15 {
            accuracyWeight = 1
        } else if gpsHorizontalAccuracy >= 50 {
            accuracyWeight = 0
        } else {
            accuracyWeight = 1 - (gpsHorizontalAccuracy - 15) / 35
        }
        // 속도 정확도: 1m/s 이하면 온전, 3m/s 이상이면 0. 측정 불가(-1)는
        // 수평 정확도만으로 판단한다(기기·상황에 따라 비어 있을 수 있음).
        let speedAccuracyWeight: Double
        if gpsSpeedAccuracy < 0 {
            speedAccuracyWeight = 1
        } else if gpsSpeedAccuracy <= 1 {
            speedAccuracyWeight = 1
        } else if gpsSpeedAccuracy >= 3 {
            speedAccuracyWeight = 0
        } else {
            speedAccuracyWeight = 1 - (gpsSpeedAccuracy - 1) / 2
        }
        return min(ageWeight, accuracyWeight, speedAccuracyWeight)
    }

    /// 표시 속도가 실제로 바뀔 때만 @Published에 대입한다(0.7.139).
    private func setSmoothedSpeed(_ value: Double?) {
        if smoothedSpeedKmh != value { smoothedSpeedKmh = value }
    }

    /// 목표 속도를 정해 스무딩 값을 그쪽으로 이동시킨다.
    /// BLE는 주행 중 0.2초 주기라 GPS가 끊겨도 이 함수가 계속 불려
    /// 전환이 진행된다.
    private func recomputeDisplaySpeed(now: Date = Date()) {
        guard isVehicleConnected else {
            setSmoothedSpeed(nil)
            smoothedUpdatedAt = now
            return
        }
        let vehicleFresh = vehicleSpeedKmh != nil
            && now.timeIntervalSince(vehicleUpdatedAt) < 5
        let weight = gpsWeight(now: now)
        let target: Double?
        if let gpsSpeedKmh, weight > 0, vehicleFresh, let vehicleSpeedKmh {
            target = gpsSpeedKmh * weight + vehicleSpeedKmh * (1 - weight)
        } else if let gpsSpeedKmh, weight > 0 {
            target = gpsSpeedKmh
        } else if vehicleFresh {
            target = vehicleSpeedKmh
        } else if let gpsSpeedKmh, now.timeIntervalSince(gpsUpdatedAt) < 10 {
            // BLE까지 없으면 약한 GPS라도 마지막 수단으로 쓴다.
            target = gpsSpeedKmh
        } else if let vehicleSpeedKmh, now.timeIntervalSince(vehicleUpdatedAt) < 10 {
            target = vehicleSpeedKmh
        } else {
            target = nil
        }
        guard let target else {
            setSmoothedSpeed(nil)
            smoothedUpdatedAt = now
            return
        }
        guard let current = smoothedSpeedKmh else {
            setSmoothedSpeed(target)
            smoothedUpdatedAt = now
            return
        }
        let dt = now.timeIntervalSince(smoothedUpdatedAt)
        smoothedUpdatedAt = now
        // 큰 점프(출발·재연결)는 바로 맞추고, 평소엔 시간상수 0.3초로
        // 따라가 소스 전환·mph 계단(BLE 약 1.6km/h 단위)을 부드럽게 한다.
        if dt > 2 || abs(target - current) > 30 {
            setSmoothedSpeed(target)
            return
        }
        let alpha = 1 - exp(-max(dt, 0) / 0.3)
        setSmoothedSpeed(current + (target - current) * alpha)
    }
}

// MARK: - PiP 1안 · 좌우 분할 균형형 (원형 게이지 제외)
//
// 2026-12-18 사용자 선택: 3가지 시안 중 1안(좌우 분할 균형형), 단 왼쪽 원형 게이지는 뺀다.
// - 왼쪽: 큰 현재 속도 숫자 + km/h + 아래 기어 배지(P/R/N/D).
//         평소엔 다크 카드, 단속구간 진입·과속 주의 시 붉은 계열 테두리/배경 강조.
// - 오른쪽 (평소 주행): 위쪽 파란 TBT 카드(화살표 + 거리 + 안내 + 다음 안내 1줄),
//         아래쪽 도착 정보 바(HH:mm 도착 · X.X km, 경로가 없으면 배터리/이번 구간).
// - 오른쪽 (단속구간): 위쪽 단속 경고 카드(CameraAlertIcon 표지판 + 남은 거리 배지 +
//         '전방 단속' / '과속 주의' 또는 '정속 주행'), 아래쪽 콤팩트 TBT 바.
// 경로 안내는 RouteGuideService.shared를, 기어·배터리·이번 구간은 DriveLiveState를 읽는다.

struct PiPFrameState: Equatable {
    var speedText: String
    var isOverSpeed: Bool
    var gearText: String
    var cameraLimitKmh: Int?
    var cameraDistanceM: Double?
    var isSection: Bool
    var isBackward: Bool
    var sectionAvgSpeedKmh: Int?
    var roadLimitKmh: Int?
    // 경로 안내(TBT)
    var nextGuidance: String?
    /// 카카오 guides[].type(화살표 세분화용)
    var nextGuideType: Int?
    /// 카카오내비 SDK(KNRGCode) 화살표(0.7.117). 있으면 nextGuideType보다 우선한다.
    var nextSymbol: String?
    var nextDistanceM: Double?
    var secondGuidance: String?
    var secondGuideType: Int?
    var secondSymbol: String?
    var secondDistanceM: Double?
    /// 도착 예정 시각("HH:mm"). 경로가 없으면 nil.
    var arrivalTimeText: String?
    /// 남은 거리(km). 경로가 없으면 nil.
    var remainingKm: Double?
    // 경로가 없을 때 하단 정보 바에 보여 줄 값
    var batteryPercent: Int?
    var tripDistanceKm: Double?
    /// 단속구간에서 설정 퍼센테이지 이상 속도인지. 경고음 옵션과 무관하게 번쩍인다.
    var overSpeedFlashActive: Bool = false
    /// 번쩍임 위상(0.5초마다 토글). 프레임 상태에 포함돼 값이 바뀔 때마다 다시 그린다.
    var flashOn: Bool = false
}

struct PiPMinimalView: View {
    let state: PiPFrameState

    /// 렌더 캔버스. PiP 창 가로세로 비율이 이 비율(16:9)을 따른다.
    static let canvasSize = CGSize(width: 480, height: 270)

    // 색 (시안 1안 그대로)
    private static let cardBg = Color(red: 20.0 / 255.0, green: 25.0 / 255.0, blue: 34.0 / 255.0)
    private static let cardStroke = Color(red: 48.0 / 255.0, green: 58.0 / 255.0, blue: 78.0 / 255.0)
    private static let alertBg = Color(red: 28.0 / 255.0, green: 20.0 / 255.0, blue: 24.0 / 255.0)
    private static let alertStroke = Color(red: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0)
    private static let tbtBlue = Color(red: 29.0 / 255.0, green: 78.0 / 255.0, blue: 216.0 / 255.0)
    private static let infoBg = Color(red: 28.0 / 255.0, green: 35.0 / 255.0, blue: 48.0 / 255.0)
    private static let gearBg = Color(red: 30.0 / 255.0, green: 41.0 / 255.0, blue: 59.0 / 255.0)
    private static let gearBlue = Color(red: 96.0 / 255.0, green: 165.0 / 255.0, blue: 250.0 / 255.0)
    private static let gearAlertBg = Color(red: 69.0 / 255.0, green: 26.0 / 255.0, blue: 30.0 / 255.0)
    private static let lightRed = Color(red: 254.0 / 255.0, green: 202.0 / 255.0, blue: 202.0 / 255.0)
    private static let redAccent = Color(red: 248.0 / 255.0, green: 113.0 / 255.0, blue: 113.0 / 255.0)
    private static let cameraCardBg = Color(red: 45.0 / 255.0, green: 22.0 / 255.0, blue: 28.0 / 255.0)
    private static let cameraCardStroke = Color(red: 185.0 / 255.0, green: 28.0 / 255.0, blue: 28.0 / 255.0)
    private static let cameraTitle = Color(red: 254.0 / 255.0, green: 226.0 / 255.0, blue: 226.0 / 255.0)
    private static let calmGreen = Color(red: 134.0 / 255.0, green: 239.0 / 255.0, blue: 172.0 / 255.0)
    private static let tbtSub = Color(red: 191.0 / 255.0, green: 219.0 / 255.0, blue: 254.0 / 255.0)
    private static let infoText = Color(red: 203.0 / 255.0, green: 213.0 / 255.0, blue: 225.0 / 255.0)

    private var hasCamera: Bool { state.cameraDistanceM != nil }
    /// 카드 전체 붉은 강조는 설정 퍼센테이지 이상 속도(번쩍임 조건)에서만.
    /// 카메라가 잡혔다는 이유만으로는 붉어지지 않는다(0.7.77).
    private var isAlertMode: Bool { state.overSpeedFlashActive }

    /// 과속 번쩍임의 켜진 위상인지.
    private var isFlashingOn: Bool { state.overSpeedFlashActive && state.flashOn }

    var body: some View {
        ZStack {
            // 과속 번쩍임: 전체 사각형이 빨갛게 번쩍인다(경고음 옵션과 무관).
            (isFlashingOn ? Self.alertStroke.opacity(0.55)
                : isAlertMode ? Self.alertBg : Self.cardBg)
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(isAlertMode || state.overSpeedFlashActive ? Self.alertStroke : Self.cardStroke,
                              lineWidth: isFlashingOn ? 6 : isAlertMode ? 3 : 2)
                .padding(2.5)
            HStack(alignment: .center, spacing: 0) {
                leftColumn
                    .frame(width: 170, height: 234)
                rightColumn
            }
            .padding(.leading, 14)
            .padding(.trailing, 22)
            .padding(.vertical, 18)
        }
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    // MARK: 왼쪽 — 속도 숫자 + 기어 배지 (원형 게이지 없음)

    private var leftColumn: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Text(state.speedText)
                .font(.system(size: 82, weight: .heavy))
                .foregroundStyle(state.isOverSpeed ? Self.lightRed : Color.white)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.45)
            Text("km/h")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(state.isOverSpeed ? Self.redAccent : Color.white.opacity(0.56))
                .padding(.top, -4)
            Text(state.gearText)
                .font(.system(size: 17, weight: .heavy))
                .foregroundStyle(isAlertMode ? Self.redAccent : Self.gearBlue)
                .frame(width: 46, height: 29)
                .background(isAlertMode ? Self.gearAlertBg : Self.gearBg)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 16)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 오른쪽 — 평소(TBT + 도착 정보) / 단속구간(단속 카드 + 콤팩트 TBT)

    private var rightColumn: some View {
        Group {
            if hasCamera {
                VStack(spacing: 12) {
                    cameraCard
                        .frame(height: 144)
                    compactTBTCard
                        .frame(height: 78)
                }
            } else {
                VStack(spacing: 14) {
                    tbtCard
                        .frame(height: 150)
                    infoBar
                        .frame(height: 70)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 평소 주행 위쪽 파란 TBT 카드.
    private var tbtCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let guidance = state.nextGuidance {
                HStack(alignment: .center, spacing: 8) {
                    TurnIcon(symbol: state.nextSymbol
                                ?? RouteGuide.symbolName(type: state.nextGuideType, guidance: guidance),
                             size: 27, weight: .heavy)
                        .foregroundStyle(Color.white)
                        .frame(width: 30)
                    Text(Self.bigDistanceText(state.nextDistanceM ?? 0))
                        .font(.system(size: 37, weight: .heavy))
                        .foregroundStyle(Color.white)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                Text(guidance)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.top, 6)
                if let second = state.secondGuidance, !second.isEmpty {
                    Text("다음 \(Self.compactDistanceText(state.secondDistanceM ?? 0)) \(second)")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Self.tbtSub)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.top, 4)
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 24, weight: .heavy))
                        .foregroundStyle(Color.white.opacity(0.9))
                    Text("경로 안내 없음")
                        .font(.system(size: 25, weight: .heavy))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Text("목적지를 보내면 여기에 안내가 떠요")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Self.tbtSub)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.top, 6)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Self.tbtBlue)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// 평소 주행 아래쪽 도착 정보 바.
    private var infoBar: some View {
        HStack(spacing: 0) {
            Text(infoBarText)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Self.infoText)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.infoBg)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var infoBarText: String {
        if let arrival = state.arrivalTimeText, let km = state.remainingKm {
            return "\(arrival) 도착 · \(String(format: "%.1f km", km))"
        }
        var parts: [String] = []
        if let battery = state.batteryPercent { parts.append("배터리 \(battery)%") }
        if let trip = state.tripDistanceKm { parts.append(String(format: "이번 구간 %.1f km", trip)) }
        if parts.isEmpty, let limit = state.roadLimitKmh { parts.append("제한속도 \(limit) km/h") }
        return parts.isEmpty ? "경로 안내 없음" : parts.joined(separator: " · ")
    }

    /// 단속구간 위쪽 단속 경고 카드.
    private var cameraCard: some View {
        HStack(spacing: 12) {
            CameraAlertIcon(
                limitKmh: state.cameraLimitKmh ?? state.roadLimitKmh,
                distanceM: state.cameraDistanceM,
                isSection: state.isSection,
                isBackward: state.isBackward,
                sectionAvgSpeedKmh: state.sectionAvgSpeedKmh,
                // 구간 표지판은 위 평균속도 머리까지 붙어 세로로 길어지므로 지름을 줄여
                // 카드 높이(144) 안에 들어오게 한다. 일반·후면은 크게.
                diameter: state.isSection ? 60 : 74)
            VStack(alignment: .leading, spacing: 6) {
                Text("전방 단속")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Self.cameraTitle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(state.isOverSpeed ? "과속 주의" : "정속 주행")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(state.isOverSpeed ? Self.redAccent : Self.calmGreen)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.cameraCardBg)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Self.cameraCardStroke, lineWidth: 2)
        )
    }

    /// 단속구간 아래쪽 콤팩트 TBT 바.
    private var compactTBTCard: some View {
        HStack(spacing: 8) {
            if let guidance = state.nextGuidance {
                TurnIcon(symbol: state.nextSymbol
                            ?? RouteGuide.symbolName(type: state.nextGuideType, guidance: guidance),
                         size: 21, weight: .heavy)
                    .foregroundStyle(Color.white)
                Text("\(Self.compactDistanceText(state.nextDistanceM ?? 0)) \(guidance)")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Color.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                Image(systemName: "arrow.up")
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(Color.white.opacity(0.9))
                Text("경로 안내 없음")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Self.tbtBlue)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: 표시 도우미

    private static func bigDistanceText(_ meters: Double) -> String {
        meters >= 1000
            ? String(format: "%.1f km", meters / 1000)
            : "\(Int(meters.rounded())) m"
    }

    private static func compactDistanceText(_ meters: Double) -> String {
        meters >= 1000
            ? String(format: "%.1fkm", meters / 1000)
            : "\(Int(meters.rounded()))m"
    }

}

/// AVSampleBufferDisplayLayer를 레이어로 갖는 호스트 뷰.
/// PiP 자동 시작(canStartPictureInPictureAutomaticallyFromInline)은
/// 인라인 콘텐츠가 화면에 있어야 동작하므로, 켜진 동안 키 윈도우에 붙여 둔다.
final class PiPHostView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var sampleBufferDisplayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }
}

// MARK: - PiP 매니저
//
// AVPictureInPictureController + AVSampleBufferDisplayLayer에
// SwiftUI 뷰(PiPMinimalView)를 ImageRenderer로 그려 4fps 프레임으로 넣는다.
// 타이머가 공유 상태(DriveLiveState·카카오/OSM 단속·제한속도)를 직접 읽으므로
// 대시보드 뷰가 떠 있지 않거나 앱이 백그라운드여도 갱신된다.
// 오디오 세션은 .playback + .mixWithOthers라 재생 중인 음악이 줄거나 끊기지 않는다.
// 재생 컨트롤은 requiresLinearPlayback + 비공개 키 controlsStyle=1로 숨기기를
// 시도한다(닫기·복원 버튼은 남긴다). 키가 없는 OS에서는 건너뛰고 PiP는 그대로 동작한다.

@MainActor
final class PiPManager: NSObject, ObservableObject,
    AVPictureInPictureControllerDelegate,
    AVPictureInPictureSampleBufferPlaybackDelegate {
    static let shared = PiPManager()

    @Published private(set) var statusText = "꺼짐"
    @Published private(set) var isActive = false
    @Published private(set) var isEnabled: Bool
    /// 주행 중인지(차량 기어 D·R 또는 구간 기록 중). AppModel이 샘플마다 갱신한다.
    /// 자동 PiP는 주행 중일 때만 준비·표시하고, 주차(P)로 돌아오면 자동으로 내린다.
    @Published private(set) var isDriving = false
    /// 설정된 경로가 있는지(경유 경로·앱 길안내·목적지 전송 준비 중). AppModel이 샘플·초마다 갱신한다.
    /// 자동 PiP는 주행 중이어도 경로가 있을 때만 준비·표시하고, 경로가 없어지면 바로 내린다.
    @Published private(set) var hasActiveRoute = false
    /// 설정의 '지금 표시해 보기'로 직접 띄운 경우. 주차 중에도 유지한다.
    private var manualSession = false

    private var controller: AVPictureInPictureController?
    private var hostView: PiPHostView?
    private var timer: Timer?
    private var lastFrameState: PiPFrameState?
    private var lastFrameAt: Date = .distantPast
    private var possibleCheckWork: DispatchWorkItem?

    private override init() {
        isEnabled = DriveSettings.pipEnabled
        super.init()
    }

    // MARK: 켜기/끄기

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: DriveSettingsKey.pipEnabled)
        manualSession = false
        if enabled {
            // 주차 중이거나 설정된 경로가 없으면 인라인 호스트를 붙이지 않는다(자동 시작 조건이 생기지 않게).
            if isDriving, hasActiveRoute {
                prepare()
            } else {
                statusText = "켜짐 · 주행을 시작하면 표시해요"
            }
        } else {
            teardown()
        }
    }

    /// 주행 여부가 바뀔 때 AppModel이 부른다(기어 D·R 또는 구간 기록 중).
    /// 주행이 시작되면 미리 무장하고, 주차로 돌아오면 자동 PiP를 내린다.
    func updateDriving(_ driving: Bool) {
        guard isDriving != driving else { return }
        isDriving = driving
        if driving {
            // 주행이 시작되면 수동 테스트 세션은 끝난 것으로 본다(주차 시 자동으로 내려가게).
            manualSession = false
            // 앱이 앞에 있을 때만 준비한다(백그라운드에서 오디오 세션을 새로 잡지 않도록).
            if UIApplication.shared.applicationState == .active {
                prepareIfEnabled()
            }
        } else {
            stopForParked()
        }
    }

    /// 앱이 앞에 올라올 때·목적지 전송 성공 때 불러 PiP를 무장 상태로 둔다.
    /// 주행 중이 아니거나 설정된 경로가 없으면 아무것도 하지 않는다 — 집·주차 중이나
    /// 경로 없이 주행할 때 PiP가 뜨지 않게.
    func prepareIfEnabled() {
        guard isEnabled, manualSession || (isDriving && hasActiveRoute) else { return }
        prepare()
    }

    /// 앱이 포그라운드로 복귀했을 때(scenePhase == .active) 부른다(0.7.131).
    /// PiP 자체의 전체화면 버튼과 달리 다이나믹 아일랜드·앱 아이콘 등으로 돌아오면
    /// iOS가 PiP를 닫아 주지 않아 앱 화면 위에 그대로 남으므로, 표시 중이면 직접 닫고
    /// 다시 무장한다. 수동 테스트(`showNow`)도 앱이 앞에 있을 때 띄우는 것이라 방해받지 않는다.
    func appDidBecomeActive() {
        if let controller, controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
            manualSession = false
            isActive = false
            if isEnabled {
                statusText = (isDriving && hasActiveRoute)
                    ? "켜짐 · 홈·다른 앱으로 나가면 자동으로 떠요"
                    : "대기 중 · 주행을 시작하면 표시해요"
            } else {
                statusText = "꺼짐"
            }
        }
        prepareIfEnabled()
    }

    /// 설정된 경로 유무가 바뀔 때 AppModel이 부른다.
    /// 주행 중에 경로가 새로 설정되면 무장하고, 경로가 없어지면 자동 PiP를 즉시 내린다.
    func updateRouteActive(_ active: Bool) {
        guard hasActiveRoute != active else { return }
        hasActiveRoute = active
        if active {
            // 앱이 앞에 있을 때만 준비한다(백그라운드에서 오디오 세션을 새로 잡지 않도록).
            if isDriving, UIApplication.shared.applicationState == .active {
                prepareIfEnabled()
            }
        } else {
            stopForNoRoute()
        }
    }

    /// 설정의 "지금 표시해 보기". 꺼져 있으면 켜고 바로 띄운다(주차 중 테스트용).
    func showNow() {
        if !isEnabled { setEnabled(true) }
        manualSession = true
        prepare()
        renderFrame(force: true)
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            statusText = "표시 중"
            return
        }
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
            statusText = "표시 시작 중..."
        } else {
            statusText = "아직 표시할 수 없어요. 잠시 뒤 다시 눌러 주세요"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.isEnabled,
                      let controller = self.controller,
                      !controller.isPictureInPictureActive,
                      controller.isPictureInPicturePossible else { return }
                self.renderFrame(force: true)
                controller.startPictureInPicture()
            }
        }
    }

    /// 홈·다른 앱으로 나갈 때. 자동 시작(canStart...FromInline)이 기본 경로이고,
    /// 여기서 한 번 더 직접 시작을 시도해 자동 시작이 안 걸리는 경우를 받친다.
    func appWillResignActive() {
        // 주행 중이고 설정된 경로가 있을 때만 자동으로 띄운다(수동 테스트 세션은 예외).
        guard isEnabled, manualSession || (isDriving && hasActiveRoute),
              let controller, !controller.isPictureInPictureActive else { return }
        renderFrame(force: true)
        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }

    // MARK: 준비

    private func prepare() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            statusText = "이 기기에서는 PiP를 쓸 수 없어요"
            return
        }
        configureAudioSession()
        guard let host = attachHostViewIfNeeded() else {
            statusText = "화면 준비 중이에요. 앱을 다시 열면 표시돼요"
            return
        }
        if controller == nil {
            let layer = host.sampleBufferDisplayLayer
            layer.videoGravity = .resizeAspect
            layer.backgroundColor = UIColor.black.cgColor
            if let timebase = makeHostTimebase() {
                layer.controlTimebase = timebase
            }
            let source = AVPictureInPictureController.ContentSource(
                sampleBufferDisplayLayer: layer, playbackDelegate: self)
            let pip = AVPictureInPictureController(contentSource: source)
            pip.delegate = self
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            pip.requiresLinearPlayback = true
            // 재생/일시정지·탐색·진행바 숨김 시도(비공개 키). 닫기·복원은 남는다.
            // 키가 없는 OS에서 KVC 예외로 죽지 않게 응답 여부부터 확인한다.
            if pip.responds(to: NSSelectorFromString("controlsStyle")) {
                pip.setValue(1, forKey: "controlsStyle")
            }
            controller = pip
        }
        startTimer()
        renderFrame(force: true)
        if !isActive {
            statusText = "켜짐 · 홈·다른 앱으로 나가면 자동으로 떠요"
        }
        schedulePossibleCheck()
    }

    private func teardown() {
        possibleCheckWork?.cancel()
        timer?.invalidate()
        timer = nil
        if let controller, controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        }
        controller = nil
        hostView?.removeFromSuperview()
        hostView = nil
        lastFrameState = nil
        isActive = false
        statusText = "꺼짐"
    }

    /// 주행이 끝났을 때(P·기록 종료) 자동 PiP를 내리고 무장을 푼다.
    /// 설정(켜짐)은 그대로 두어 다음 주행에서 다시 준비된다.
    private func stopForParked() {
        guard !manualSession else { return }
        guard controller != nil || hostView != nil || isActive else { return }
        teardown()
        if isEnabled { statusText = "대기 중 · 주행을 시작하면 표시해요" }
    }

    /// 설정된 경로가 사라졌을 때(도착·경로 취소) 자동 PiP를 즉시 내리고 무장을 푼다.
    /// 설정(켜짐)은 그대로 두어 다음 경로에서 다시 준비된다.
    private func stopForNoRoute() {
        guard !manualSession else { return }
        guard controller != nil || hostView != nil || isActive else { return }
        teardown()
        if isEnabled { statusText = "대기 중 · 경로를 설정하면 표시해요" }
    }

    private func configureAudioSession() {
        // 음악 유지: .mixWithOthers라 다른 앱 소리를 줄이지(ducking) 않는다.
        // 경고음(AlertSound)도 같은 카테고리를 써서 서로 세션을 뺏지 않는다.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    private func attachHostViewIfNeeded() -> PiPHostView? {
        if let hostView, hostView.window != nil { return hostView }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else {
            return nil
        }
        let host = hostView ?? PiPHostView()
        // 인라인 미리보기가 화면을 가리지 않게 거의 투명하게 둔다.
        // 이 상태로 PiP 시작이 불가능하면 아래 점검에서 실제로 보이게 올린다.
        host.alpha = 0.01
        host.isUserInteractionEnabled = false
        host.backgroundColor = .black
        host.layer.cornerRadius = 12
        host.layer.masksToBounds = true
        let size = CGSize(width: 160, height: 90)
        host.frame = CGRect(x: window.bounds.width - size.width - 12,
                            y: window.bounds.height - size.height - 96,
                            width: size.width, height: size.height)
        host.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
        window.addSubview(host)
        hostView = host
        return host
    }

    /// 투명한 호스트로 PiP 시작이 안 되면 미리보기를 실제로 보이게 올려
    /// 자동 시작 조건(인라인 콘텐츠가 화면에 있음)을 만족시킨다.
    private func schedulePossibleCheck() {
        possibleCheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isEnabled, !self.isActive,
                  let controller = self.controller else { return }
            if !controller.isPictureInPicturePossible, let host = self.hostView,
               host.alpha < 1 {
                host.alpha = 1
                self.renderFrame(force: true)
                self.statusText = "켜짐 · 오른쪽 아래 미리보기가 홈으로 나가면 PiP로 떠요"
            }
        }
        possibleCheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
    }

    private func makeHostTimebase() -> CMTimebase? {
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase)
        guard status == noErr, let timebase else { return nil }
        // 타임베이스의 현재 시각을 호스트 클록과 맞춘다. 이걸 빼면 타임베이스가
        // 0초에서 시작하는데 샘플 PTS는 호스트 클록(수만 초)이라, 레이어가
        // "아직 올 때가 아닌 프레임"으로 보고 영원히 검게만 남는다.
        CMTimebaseSetTime(timebase, time: CMClockGetTime(CMClockGetHostTimeClock()))
        CMTimebaseSetRate(timebase, rate: 1.0)
        return timebase
    }

    // MARK: 프레임 렌더링 (타이머가 공유 상태를 직접 읽는다)

    private func startTimer() {
        guard timer == nil else { return }
        // 4fps. 백그라운드에서도 돌게 common 모드에 넣는다.
        // 0.7.144: 매 틱 새 Task를 만들지 않고 메인 런루프에서 MainActor 작업을 바로 호출한다
        // (PiP 창이 없거나 앱이 앞에 있을 때는 renderFrame이 바로 빠져나간다).
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.renderFrame(force: false) }
            } else {
                Task { @MainActor in self?.renderFrame(force: false) }
            }
        }
        // 허용오차를 둬 다른 타이머와 웨이크업을 합칠 수 있게 한다(0.7.165).
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 도착 예정 시각 표시 형식. 프레임마다 새로 만들지 않게 한 번만 만든다.
    private static let arrivalFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private func currentFrameState() -> PiPFrameState {
        let speed = DriveLiveState.shared.displaySpeedKmh
        // BLE 미연결('연결 대기 중')에는 PiP에도 단속 표시를 띄우지 않는다(0.7.120).
        let camera: CameraAlert? = DriveSettings.cameraAlerts && DriveLiveState.shared.isVehicleConnected
            ? (KakaoSafetyService.shared.alert ?? SpeedCameraService.shared.alert)
            : nil
        let roadLimit = SpeedLimitService.shared.limitKmh
        let limit = camera?.limitKmh ?? roadLimit
        // 과속 표시도 번쩍임과 같은 기준: 설정 퍼센테이지 이상 속도에서만.
        let over = limit.map { (speed ?? 0) >= Double($0) * DriveSettings.overSpeedFactor }
            ?? false
        // 과속 번쩍임: 단속구간에서 설정 퍼센테이지 이상 속도면 경고음 옵션이
        // 꺼져 있어도 무조건 번쩍인다. 위상은 0.5초마다 토글하고 프레임 상태에
        // 포함시켜, 타이머(0.25초)마다 상태가 달라져 다시 그려지게 한다.
        // 깜빡임은 경고음과 같은 단일 판정(OverSpeedWarning, 설정 퍼센트)을 본다(0.7.135).
        let flashActive = OverSpeedWarning.shared.isActive
        let flashOn = flashActive
            && Int(Date().timeIntervalSince1970 / 0.5) % 2 == 0
        // 경로 안내(TBT·도착 정보)는 대시보드와 같은 공유 서비스에서 읽는다.
        let guide = RouteGuideService.shared.guide
        let arrivalText = guide.map {
            Self.arrivalFormatter.string(from: Date().addingTimeInterval($0.durationSec))
        }
        return PiPFrameState(
            speedText: speed.map { "\(Int($0.rounded()))" } ?? "-",
            isOverSpeed: over,
            gearText: DriveLiveState.shared.gearLabel,
            cameraLimitKmh: camera?.limitKmh,
            cameraDistanceM: camera.map {
                $0.isSection ? Double($0.sectionRemainM ?? Int($0.distanceM)) : $0.distanceM
            },
            isSection: camera?.isSection ?? false,
            isBackward: camera?.isBackward ?? false,
            sectionAvgSpeedKmh: camera?.sectionAvgSpeedKmh,
            roadLimitKmh: roadLimit,
            nextGuidance: guide?.nextGuidance,
            nextGuideType: guide?.nextGuideType,
            nextSymbol: guide?.nextSymbol,
            nextDistanceM: guide?.nextDistanceM,
            secondGuidance: guide?.secondGuidance,
            secondGuideType: guide?.secondGuideType,
            secondSymbol: guide?.secondSymbol,
            secondDistanceM: guide?.secondDistanceM,
            arrivalTimeText: arrivalText,
            remainingKm: guide.map { $0.remainingM / 1000 },
            batteryPercent: DriveLiveState.shared.batteryPercent,
            tripDistanceKm: DriveLiveState.shared.activeTripDistanceKm,
            overSpeedFlashActive: flashActive,
            flashOn: flashOn)
    }

    private func renderFrame(force: Bool) {
        guard isEnabled, let host = hostView else { return }
        // 0.7.139: 앱이 앞에 떠 있고 PiP 창이 실제로 보이지 않을 때는 0.25초 타이머마다
        // ImageRenderer·CVPixelBuffer를 만들지 않는다. 시작 직전·백그라운드 진입(force: true)과
        // PiP 표시 중(isPictureInPictureActive)에는 그대로 렌더한다.
        if !force {
            let pipActive = controller?.isPictureInPictureActive == true
            let appInactive = UIApplication.shared.applicationState != .active
            guard pipActive || appInactive else { return }
        }
        let state = currentFrameState()
        // 값이 그대로면 다시 그리지 않는다. 다만 레이어가 비지 않게 2초마다 한 번은 넣는다.
        if !force, state == lastFrameState,
           Date().timeIntervalSince(lastFrameAt) < 2 {
            return
        }
        let renderer = ImageRenderer(content: PiPMinimalView(state: state))
        renderer.proposedSize = ProposedViewSize(PiPMinimalView.canvasSize)
        renderer.scale = 1
        guard let image = renderer.uiImage, let cgImage = image.cgImage,
              let buffer = makeSampleBuffer(cgImage: cgImage) else { return }
        let layer = host.sampleBufferDisplayLayer
        if layer.status == .failed {
            layer.flush()
        }
        layer.enqueue(buffer)
        lastFrameState = state
        lastFrameAt = Date()
    }

    private func makeSampleBuffer(cgImage: CGImage) -> CMSampleBuffer? {
        let width = cgImage.width
        let height = cgImage.height
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            // 실기기 PiP는 하드웨어 합성 경로를 타므로 IOSurface 백킹이 없으면
            // 픽셀을 못 받아 검은 화면만 나온다. (빈 딕셔너리 = 기본 IOSurface 속성)
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: width, height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription) == noErr,
            let formatDescription else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 4),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
            formatDescription: formatDescription, sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer) == noErr,
            let sampleBuffer else { return nil }
        // PTS가 호스트 클록 현재 시각이고 타임베이스도 같은 시각에서 1배속으로 흐르므로
        // 바로 표시된다. 표시 시점을 OS에 맡기지 않고 즉시 그리도록 표시 속성을 단다.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer,
                                                                    createIfNecessary: true),
           CFArrayGetCount(attachments) > 0,
           let raw = CFArrayGetValueAtIndex(attachments, 0) {
            // 배열 안의 첨부 딕셔너리는 CFMutableDictionary라 그 자리에서 고쳐야 한다.
            let attachment = unsafeBitCast(raw, to: CFMutableDictionary.self)
            CFDictionarySetValue(
                attachment,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sampleBuffer
    }

    // MARK: AVPictureInPictureControllerDelegate

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in PiPManager.shared.statusText = "표시 시작 중..." }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            PiPManager.shared.isActive = true
            PiPManager.shared.statusText = "표시 중"
            PiPManager.shared.renderFrame(force: true)
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in
            PiPManager.shared.isActive = false
            PiPManager.shared.statusText = "표시 실패: \(message)"
        }
    }

    nonisolated func pictureInPictureControllerWillStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in PiPManager.shared.isActive = false }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            PiPManager.shared.isActive = false
            // 수동 테스트로 띄운 PiP가 닫히면 무장을 풀고, 주차 중이면 인라인도 정리한다.
            if PiPManager.shared.manualSession {
                PiPManager.shared.manualSession = false
                if !PiPManager.shared.isDriving {
                    PiPManager.shared.teardown()
                    if PiPManager.shared.isEnabled {
                        PiPManager.shared.statusText = "대기 중 · 주행을 시작하면 표시해요"
                    }
                    return
                }
            }
            if PiPManager.shared.isEnabled, PiPManager.shared.isDriving,
               PiPManager.shared.hasActiveRoute {
                PiPManager.shared.statusText = "켜짐 · 홈·다른 앱으로 나가면 다시 떠요"
                PiPManager.shared.renderFrame(force: true)
            }
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }

    // MARK: AVPictureInPictureSampleBufferPlaybackDelegate
    // 실시간 표시라 항상 재생 중·라이브 구간으로 답한다.

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool) {
        // 속도 표시는 멈추지 않는다. 상태만 다시 알린다.
        Task { @MainActor in
            PiPManager.shared.controller?.invalidatePlaybackState()
            PiPManager.shared.renderFrame(force: true)
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    nonisolated func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(
        _ pictureInPictureController: AVPictureInPictureController) -> Bool {
        // 음악 등 다른 앱 소리를 막지 않는다.
        false
    }
}
