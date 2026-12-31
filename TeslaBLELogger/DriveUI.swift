import SwiftUI

// MARK: - 시안 공통 테마
//
// 2026-12-16 사용자가 보낸 5장 시안(주행·목적지·차계부·설정)에 맞춘 다크 테마.
// 색/간격/컴포넌트만 모아 두고, 화면 로직은 각 뷰 파일에 그대로 둔다.

enum DriveTheme {
    // 배경/카드 (시안의 거의 검정 배경 + 살짝 밝은 카드)
    static let background = Color(red: 0.035, green: 0.039, blue: 0.051)
    static let card = Color(red: 0.086, green: 0.094, blue: 0.113)
    static let cardRaised = Color(red: 0.125, green: 0.137, blue: 0.161)
    static let field = Color(red: 0.106, green: 0.114, blue: 0.133)

    // 포인트 색
    static let blue = Color(red: 0.180, green: 0.427, blue: 0.980)
    static let blueDeep = Color(red: 0.098, green: 0.239, blue: 0.608)
    static let green = Color(red: 0.133, green: 0.780, blue: 0.427)
    static let greenDeep = Color(red: 0.071, green: 0.412, blue: 0.243)
    static let red = Color(red: 0.949, green: 0.282, blue: 0.302)
    static let orange = Color(red: 1.000, green: 0.620, blue: 0.098)

    // 글자
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.56)
    static let textTertiary = Color.white.opacity(0.34)

    static let stroke = Color.white.opacity(0.07)
    static let radius: CGFloat = 18
}

// MARK: - 앱 설정 키 (설정 탭 ↔ 주행 화면 공유)
//
// @AppStorage로 저장하고, 뷰 밖(알림음·카메라 안내)에서는 DriveSettings로 읽는다.
// 기본값은 지금까지의 동작과 같게 두어, 설정을 건드리지 않으면 체감이 바뀌지 않는다.

enum DriveSettingsKey {
    static let cameraAlerts = "settings.cameraAlerts"
    static let voiceGuide = "settings.voiceGuide"
    static let overSpeedPercent = "settings.overSpeedPercent"
    static let googleDriveAutoBackup = "settings.googleDriveAutoBackup"
    /// 공공데이터포털 인증키 (휴게소 충전기 조회). 비어 있으면 커넥터 아이콘만 보여 준다.
    static let dataGoKrKey = "settings.dataGoKrKey"
    /// 한국도로공사 고속도로 공공데이터 인증키 (휴게소 코드·노선·방면 확인). data.go.kr 키와 별개다.
    static let exDataKey = "settings.exDataKey"
    /// 앱을 열거나 포그라운드로 올라올 때 VIN이 있으면 알아서 연결·기록 시작.
    /// 단축어(drivelog://start)는 이 설정과 상관없이 항상 시작한다.
    static let autoConnectOnLaunch = "settings.autoConnectOnLaunch"
    /// 다른 앱 위에 속도·단속 아이콘을 PiP로 띄울지. 기본값 true.
    static let pipEnabled = "settings.pipEnabled"
    /// 기어·속도·단위 스타일(0.7.147): "italic"(1안) · "rounded"(2안, 기본) · "mono"(3안).
    static let speedClusterStyle = "settings.speedClusterStyle"

    /// 고속도로 단속 안내 거리(m). 기본값 1,200m.
    static let highwayCameraAlertDistance = "settings.highwayCameraAlertDistance"
    /// 국도·시내 단속 안내 거리(m). 기본값 600m.
    static let localCameraAlertDistance = "settings.localCameraAlertDistance"

    /// 경유지 자동 전환 거리(km). 경유지까지 이 거리 안으로 들어오면 다음 목적지를 자동 전송한다.
    /// 기본값 2km, 범위 2~10km.
    static let waypointAutoSwitchKm = "settings.waypointAutoSwitchKm"
    /// 고속도로(고속화도로) 경유지 자동 전환 거리(km)(0.7.161). 자동 등록 경유지가 고속도로에 있으면 이 거리 전에
    /// 다음 목적지를 자동 전송한다. 기본값 5km, 범위 2~10km.
    static let highwayWaypointAutoSwitchKm = "settings.highwayWaypointAutoSwitchKm"
    /// 카카오 추천경로 중간 지점을 경유지로 자동 등록할지(0.7.157). 새 설치 기준 기본값 true(이미 저장한 값은 그대로).
    static let autoRouteWaypoints = "settings.autoRouteWaypoints"

    // 정션뷰(교차로 확대도) · 차선 안내 오버레이 (0.7.112 → 0.7.113 비율별 설정)
    /// 정션뷰(교차로 확대 이미지) 표시. 기본값 true.
    static let junctionGuideEnabled = "settings.junctionGuideEnabled"
    /// 0.7.112까지 쓰던 정션뷰 공용 키. 0.7.113부터 비율별 키로 나뉘었고,
    /// 예전에 저장해 둔 값은 `DriveSettings.migrateJunctionAspectSettingsIfNeeded()`가 한 번 복사한다.
    static let junctionGuidePreset = "settings.junctionGuidePreset"
    static let junctionGuideOffsetX = "settings.junctionGuideOffsetX"
    static let junctionGuideOffsetY = "settings.junctionGuideOffsetY"
    static let junctionGuideScale = "settings.junctionGuideScale"
    /// 정션뷰 비율별 설정 마이그레이션 완료 표시.
    static let junctionAspectMigrationMarker = "settings.junctionAspectSettingsMigrated"
    /// 비율별 정션뷰 세로 위치 프리셋("top"·"middle"·"bottom"). 기본값 "top".
    static func junctionGuidePresetKey(_ kind: JunctionAspectKind) -> String {
        "settings.junctionGuide.\(kind.rawValue).preset"
    }
    /// 비율별 정션뷰 좌우 오프셋(pt).
    static func junctionGuideOffsetXKey(_ kind: JunctionAspectKind) -> String {
        "settings.junctionGuide.\(kind.rawValue).offsetX"
    }
    /// 비율별 정션뷰 상하 오프셋(pt).
    static func junctionGuideOffsetYKey(_ kind: JunctionAspectKind) -> String {
        "settings.junctionGuide.\(kind.rawValue).offsetY"
    }
    /// 비율별 정션뷰 배율. 0.55~1.35, 기본값 1.0.
    static func junctionGuideScaleKey(_ kind: JunctionAspectKind) -> String {
        "settings.junctionGuide.\(kind.rawValue).scale"
    }
    /// 차선 안내 표시. 기본값 true.
    static let laneGuideEnabled = "settings.laneGuideEnabled"
    /// 차선 안내 세로 위치 프리셋("top"·"middle"·"bottom"). 기본값 "bottom".
    static let laneGuidePreset = "settings.laneGuidePreset"
    /// 차선 안내 좌우 오프셋(pt). -220~220, 기본값 0(화면 가로 정중앙, 0.7.140).
    static let laneGuideOffsetX = "settings.laneGuideOffsetX"
    /// 0.7.140: 예전 기본값(-24)으로 저장된 차선 안내 좌우 오프셋을 정중앙(0)으로 한 번 옮긴다.
    static let laneOffsetCenterMigrationMarker = "migration.laneOffsetXCenter_0_7_140"
    /// 차선 안내 상하 오프셋(pt). 한계 ±420, 0.7.142 기본값 -325(프리셋 하단 + IMG_9695 자리).
    static let laneGuideOffsetY = "settings.laneGuideOffsetY"
    /// 차선 안내 배율. 0.55~1.35, 0.7.142 기본값 0.94.
    static let laneGuideScale = "settings.laneGuideScale"
    /// 0.7.142: IMG_9695 구도 맞춤 1회 마이그레이션 완료 표시.
    static let img9695LayoutMigrationMarker = "migration.img9695Layout_0_7_142"
    /// 편집기 샘플 정션뷰 비율("wide"·"portrait"·"square"). 기본값 "wide".
    static let guideSampleAspect = "settings.guideSampleAspect"

    // 카카오내비 설정처럼 음성 안내를 항목별로 켜고 끈다(마스터는 voiceGuide).
    /// 과속·신호·구간·후면 단속 카메라 안내. 기본값 true.
    static let voiceCamera = "settings.voiceCamera"
    /// 제한속도 초과 경고음·멘트. 기본값 true.
    static let voiceOverSpeed = "settings.voiceOverSpeed"
    /// 어린이보호구역 안내. 기본값 true.
    static let voiceSchoolZone = "settings.voiceSchoolZone"
    /// 버스전용차로 안내. 기본값 true.
    static let voiceBusLane = "settings.voiceBusLane"
    /// 교차로·방향 전환 안내. 기본값 true.
    static let voiceTurn = "settings.voiceTurn"
    /// 경로 이탈·경로 변경 안내. 기본값 true.
    static let voiceRoute = "settings.voiceRoute"
    /// 높이제한·중량제한·터널·휴게소 등 기타 시설·주의 안내. 기본값 false.
    static let voiceFacility = "settings.voiceFacility"
    /// 안내 시작·종료 멘트("안내를 시작합니다"·"안내를 종료합니다"). 기본값 true.
    /// 음성 안내 멘트 마스터(voiceGuide)와 별개로 동작해, 마스터가 꺼져 있어도 이 값만 따로 켜고 끈다.
    static let voiceStartEnd = "settings.voiceStartEnd"

    /// 내비 화면(KNNaviView) 주야간 테마: "auto"(일출·일몰 자동, 기본) · "day" · "night"(0.7.144).
    static let naviThemeMode = "settings.naviThemeMode"

    /// 내비 안내 멘트 볼륨(0.0~1.0). 기본값 1.0.
    static let voiceVolume = "settings.voiceVolume"
    /// 경고음(단속·과속 경고) 볼륨(0.0~1.0). 기본값 1.0.
    static let alertVolume = "settings.alertVolume"

    // 단속 안내 아이콘 종류별 크기·위치 (0.7.128)
    /// 단속 아이콘 배율(70~140%). 기본값은 `DriveSettings.defaultCameraPlacement(_:)`.
    static func cameraScaleKey(_ kind: CameraAlertKind) -> String {
        "settings.cameraAlert.\(kind.rawValue).scale"
    }
    /// 단속 아이콘 좌우 오프셋(pt, -80~80).
    static func cameraOffsetXKey(_ kind: CameraAlertKind) -> String {
        "settings.cameraAlert.\(kind.rawValue).offsetX"
    }
    /// 단속 아이콘 상하 오프셋(pt, -80~80).
    static func cameraOffsetYKey(_ kind: CameraAlertKind) -> String {
        "settings.cameraAlert.\(kind.rawValue).offsetY"
    }

    // Assisted Driving 배지 위치 (0.8.24)
    /// Assisted Driving 배지 좌우 오프셋(pt). 게이지 정사각 중심 기준, 기본 0.
    static let assistedDrivingBadgeOffsetX = "settings.assistedDrivingBadge.offsetX"
    /// Assisted Driving 배지 상하 오프셋(pt). 게이지 정사각 중심 기준, 기본 -72.5(속도 블록 기어 행 자리).
    static let assistedDrivingBadgeOffsetY = "settings.assistedDrivingBadge.offsetY"
    /// Assisted Driving 배지 크기 배율(0.8.27). 기본 1(현재 크기).
    static let assistedDrivingBadgeScale = "settings.assistedDrivingBadge.scale"
}

/// 주행 화면 우하단에 표시되는 단속 안내 아이콘 종류(0.7.128).
/// 종류마다 크기(%)와 좌우·상하 오프셋(pt)을 따로 저장한다.
/// 0.7.130부터 구간단속은 평균속도 상자(`sectionAvg`)와 구간 표지판(`section`) 두 파트로 나눠 따로 배치한다.
enum CameraAlertKind: String, CaseIterable, Hashable {
    case general, section, sectionAvg, backward, limitSign

    var label: String {
        switch self {
        case .general: return "일반 단속"
        case .section: return "구간 단속"
        case .sectionAvg: return "평균속도"
        case .backward: return "후면 단속"
        case .limitSign: return "제한속도"
        }
    }

    /// 실제 주행 화면에서 이 종류가 쓰는 기본 원 지름(pt).
    var baseDiameter: CGFloat {
        switch self {
        case .general: return CameraIconStyle.generalDiameter
        case .section, .sectionAvg, .backward: return CameraIconStyle.sectionDiameter
        case .limitSign: return 100
        }
    }

    /// 세그먼트 등에 쓰는 (값, 표시 이름) 목록.
    static var options: [(value: CameraAlertKind, label: String)] {
        allCases.map { (value: $0, label: $0.label) }
    }
}

/// 단속 아이콘의 크기 배율과 우하단 기준 위치에서의 오프셋(pt).
struct CameraAlertPlacement: Equatable {
    var scale: Double
    var dx: Double
    var dy: Double
}

/// 단속 아이콘 크기·위치 범위와 크기 단계.
enum CameraAlertMetrics {
    static let scaleRange: ClosedRange<Double> = 70...140
    /// 좌우 이동 범위(pt). 기본 기준점이 게이지 우하단이라 왼쪽은 게이지를 넘어
    /// 화면 왼쪽 끝까지 옮길 수 있게 넉넉히 둔다(0.7.130).
    static let offsetXRange: ClosedRange<Double> = -280...120
    /// 상하 이동 범위(pt). 위쪽은 TBT 배너 위 화면 끝까지 옮길 수 있게 넉넉히 둔다(0.7.130).
    static let offsetYRange: ClosedRange<Double> = -340...120
    /// 모서리 핸들로 맞춘 크기를 1% 단위로 반올림할 때 쓴다(0.7.130).
    static let scaleStep: Double = 1

    static func clampScale(_ value: Double) -> Double {
        min(max(value, scaleRange.lowerBound), scaleRange.upperBound)
    }

    static func clampOffsetX(_ value: Double) -> Double {
        min(max(value, offsetXRange.lowerBound), offsetXRange.upperBound)
    }

    static func clampOffsetY(_ value: Double) -> Double {
        min(max(value, offsetYRange.lowerBound), offsetYRange.upperBound)
    }

}

/// Assisted Driving 배지 위치 범위와 기본값(0.8.24).
/// 배지는 게이지 정사각(실사용·편집기 공용)의 정중앙을 기준으로 좌우·상하 오프셋(pt)만큼 옮긴다.
/// 기본값은 예전처럼 속도 블록(P R N D·속도·km/h, 220×169)의 기어 행(위 12pt) 자리다.
enum AssistedDrivingBadgeMetrics {
    /// 좌우 이동 범위(pt). 기본 위치(가로 정중앙)에서 좌우로 옮길 수 있는 한계.
    static let offsetXRange: ClosedRange<Double> = -160...160
    /// 상하 이동 범위(pt). 기본 위치(위쪽 기어 행)에서 목적지 카드~하단 카드까지 옮길 수 있는 한계.
    static let offsetYRange: ClosedRange<Double> = -220...220
    /// 기본 좌우 오프셋(pt). 가로 정중앙.
    static let defaultOffsetX: Double = 0
    /// 기본 상하 오프셋(pt). 169pt 속도 블록 중심에서 기어 행(24pt) 중심까지: -(169/2) + (24/2) = -72.5.
    static let defaultOffsetY: Double = -72.5

    static func clampOffsetX(_ value: Double) -> Double {
        min(max(value, offsetXRange.lowerBound), offsetXRange.upperBound)
    }

    static func clampOffsetY(_ value: Double) -> Double {
        min(max(value, offsetYRange.lowerBound), offsetYRange.upperBound)
    }

    /// 배지 크기 배율 범위와 기본값(0.8.27). 기본 1 = 기존 크기 그대로.
    static let scaleRange: ClosedRange<Double> = 0.6...1.8
    static let defaultScale: Double = 1

    static func clampScale(_ value: Double) -> Double {
        min(max(value, scaleRange.lowerBound), scaleRange.upperBound)
    }
}

/// 정션뷰 이미지의 가로/세로 비율 분류. 위치·오프셋·크기 설정을 비율별로 따로 저장한다.
/// aspect = width / height 기준: 가로형 > 1.15, 세로형 < 0.85, 그 사이는 정사각.
enum JunctionAspectKind: String, CaseIterable, Hashable {
    case landscape, portrait, square

    var label: String {
        switch self {
        case .landscape: return "가로형"
        case .portrait: return "세로형"
        case .square: return "정사각"
        }
    }

    /// 이미지 크기에서 비율 타입을 판별한다.
    static func kind(for size: CGSize) -> JunctionAspectKind {
        guard size.width > 0, size.height > 0 else { return .landscape }
        let aspect = size.width / size.height
        if aspect > 1.15 { return .landscape }
        if aspect < 0.85 { return .portrait }
        return .square
    }

    /// 저장된 문자열을 분류로 바꾼다(0.7.112의 샘플 비율 값 "wide" 포함).
    static func normalized(_ raw: String) -> JunctionAspectKind {
        switch raw {
        case "portrait": return .portrait
        case "square": return .square
        case "landscape", "wide": return .landscape
        default: return .landscape
        }
    }

    /// 세그먼트 등에 쓰는 (값, 표시 이름) 목록.
    static var options: [(value: String, label: String)] {
        allCases.map { (value: $0.rawValue, label: $0.label) }
    }
}

enum DriveSettings {
    static var cameraAlerts: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.cameraAlerts) as? Bool ?? true
    }
    static var voiceGuide: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.voiceGuide) as? Bool ?? true
    }
    /// 제한속도 대비 초과 비율(%). 기본 10%.
    static var overSpeedPercent: Int {
        UserDefaults.standard.object(forKey: DriveSettingsKey.overSpeedPercent) as? Int ?? 10
    }
    /// 주행이 확정될 때 구글 드라이브로 CSV를 자동 백업할지. 기본값 true.
    static var googleDriveAutoBackup: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.googleDriveAutoBackup) as? Bool ?? true
    }
    /// 공공데이터포털 인증키. 없으면 빈 문자열.
    static var dataGoKrKey: String {
        UserDefaults.standard.string(forKey: DriveSettingsKey.dataGoKrKey) ?? ""
    }
    /// 한국도로공사 인증키. 없으면 빈 문자열.
    static var exDataKey: String {
        UserDefaults.standard.string(forKey: DriveSettingsKey.exDataKey) ?? ""
    }
    /// 앱을 열 때 자동으로 연결·기록을 시작할지. 기본값 true.
    static var autoConnectOnLaunch: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.autoConnectOnLaunch) as? Bool ?? true
    }
    /// PiP 플로팅 표시를 켤지. 기본값 true.
    static var pipEnabled: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.pipEnabled) as? Bool ?? true
    }
    /// 기어·속도·단위 스타일. 설정값이 없거나 알 수 없는 값이면 기본 노출값(rounded)을 쓴다.
    static var speedClusterStyle: SpeedClusterStyle {
        SpeedClusterStyle.displayed(rawValue: UserDefaults.standard.string(forKey: DriveSettingsKey.speedClusterStyle))
    }
    /// 계기판 스타일 마이그레이션(0.8.8): 예전에 보존해 둔 "classic" 저장값을
    /// 기본 노출값(2안 rounded)으로 한 번 옮긴다.
    static func migrateLegacySpeedClusterStyle() {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: DriveSettingsKey.speedClusterStyle) == "classic" {
            defaults.set(SpeedClusterStyle.defaultStyle.rawValue, forKey: DriveSettingsKey.speedClusterStyle)
        }
    }
    /// 0.7.113 마이그레이션: 0.7.112까지 정션뷰 공용 키 하나에 저장하던 위치·크기를
    /// 비율별(가로형·세로형·정사각) 키로 한 번 복사하고, 샘플 비율 값 "wide"를 "landscape"로 옮긴다.
    static func migrateJunctionAspectSettingsIfNeeded() {
        let defaults = UserDefaults.standard
        let marker = DriveSettingsKey.junctionAspectMigrationMarker
        if let raw = defaults.string(forKey: DriveSettingsKey.guideSampleAspect), raw == "wide" {
            defaults.set(JunctionAspectKind.landscape.rawValue, forKey: DriveSettingsKey.guideSampleAspect)
        }
        guard defaults.object(forKey: marker) == nil else { return }
        let oldPreset = defaults.string(forKey: DriveSettingsKey.junctionGuidePreset)
        let oldOffsetX = (defaults.object(forKey: DriveSettingsKey.junctionGuideOffsetX) as? NSNumber)?.doubleValue
        let oldOffsetY = (defaults.object(forKey: DriveSettingsKey.junctionGuideOffsetY) as? NSNumber)?.doubleValue
        let oldScale = (defaults.object(forKey: DriveSettingsKey.junctionGuideScale) as? NSNumber)?.doubleValue
        for kind in JunctionAspectKind.allCases {
            let presetKey = DriveSettingsKey.junctionGuidePresetKey(kind)
            let offsetXKey = DriveSettingsKey.junctionGuideOffsetXKey(kind)
            let offsetYKey = DriveSettingsKey.junctionGuideOffsetYKey(kind)
            let scaleKey = DriveSettingsKey.junctionGuideScaleKey(kind)
            if defaults.object(forKey: presetKey) == nil, let oldPreset {
                defaults.set(oldPreset, forKey: presetKey)
            }
            if defaults.object(forKey: offsetXKey) == nil, let oldOffsetX {
                defaults.set(oldOffsetX, forKey: offsetXKey)
            }
            if defaults.object(forKey: offsetYKey) == nil, let oldOffsetY {
                defaults.set(oldOffsetY, forKey: offsetYKey)
            }
            if defaults.object(forKey: scaleKey) == nil, let oldScale {
                defaults.set(oldScale, forKey: scaleKey)
            }
        }
        defaults.set(true, forKey: marker)
    }
    /// 0.7.140 마이그레이션: 차선 안내 기본 가로 위치가 정중앙(0)으로 바뀌면서, 기존 설치 기기에
    /// 예전 기본값(-24)으로 저장돼 있는 값만 0으로 옮긴다. 사용자가 다른 위치로 옮긴 값은 유지한다.
    static func migrateLaneOffsetCenterIfNeeded() {
        let defaults = UserDefaults.standard
        let marker = DriveSettingsKey.laneOffsetCenterMigrationMarker
        guard defaults.object(forKey: marker) == nil else { return }
        if let saved = (defaults.object(forKey: DriveSettingsKey.laneGuideOffsetX) as? NSNumber)?.doubleValue,
           abs(saved - (-24.0)) < 0.001 {
            defaults.set(0.0, forKey: DriveSettingsKey.laneGuideOffsetX)
        }
        defaults.set(true, forKey: marker)
    }
    /// 0.7.142 마이그레이션: 0.7.141에서 상단 목적지 카드가 46pt 줄어든 채로 차선 위치가
    /// 저장돼 차선 안내가 P R N D를 정면으로 덮었다(photo-98c5942). 앱 첫 실행 시 차선 안내
    /// 위치·크기와 정션뷰 비율별 위치·크기를 IMG_9695 구도의 새 기본값으로 한 번 맞춘다.
    /// 이후에는 편집기에서 다시 자유롭게 조절할 수 있다.
    static func migrateIMG9695LayoutIfNeeded() {
        let defaults = UserDefaults.standard
        let marker = DriveSettingsKey.img9695LayoutMigrationMarker
        guard defaults.object(forKey: marker) == nil else { return }
        defaults.set(RouteGuideMetrics.defaultLanePreset, forKey: DriveSettingsKey.laneGuidePreset)
        defaults.set(RouteGuideMetrics.defaultLaneOffsetX, forKey: DriveSettingsKey.laneGuideOffsetX)
        defaults.set(RouteGuideMetrics.defaultLaneOffsetY, forKey: DriveSettingsKey.laneGuideOffsetY)
        defaults.set(RouteGuideMetrics.defaultLaneScale, forKey: DriveSettingsKey.laneGuideScale)
        for kind in JunctionAspectKind.allCases {
            defaults.set(RouteGuideMetrics.defaultJunctionPreset,
                         forKey: DriveSettingsKey.junctionGuidePresetKey(kind))
            defaults.set(RouteGuideMetrics.defaultJunctionOffsetX,
                         forKey: DriveSettingsKey.junctionGuideOffsetXKey(kind))
            defaults.set(RouteGuideMetrics.defaultJunctionOffsetY(kind),
                         forKey: DriveSettingsKey.junctionGuideOffsetYKey(kind))
            defaults.set(RouteGuideMetrics.defaultJunctionScale(kind),
                         forKey: DriveSettingsKey.junctionGuideScaleKey(kind))
        }
        defaults.set(true, forKey: marker)
    }
    /// 0.7.113 / 0.7.142: 정션뷰 비율 하나의 위치·크기를 기본값으로 되돌린다.
    static func resetJunctionAspect(_ kind: JunctionAspectKind) {
        let defaults = UserDefaults.standard
        defaults.set(RouteGuideMetrics.defaultJunctionPreset, forKey: DriveSettingsKey.junctionGuidePresetKey(kind))
        defaults.set(RouteGuideMetrics.defaultJunctionOffsetX, forKey: DriveSettingsKey.junctionGuideOffsetXKey(kind))
        defaults.set(RouteGuideMetrics.defaultJunctionOffsetY(kind), forKey: DriveSettingsKey.junctionGuideOffsetYKey(kind))
        defaults.set(RouteGuideMetrics.defaultJunctionScale(kind), forKey: DriveSettingsKey.junctionGuideScaleKey(kind))
    }
    /// 단속 안내 종류별 기본 배치(0.7.128). 차선 안내와 겹치지 않게 조정한 값.
    static func defaultCameraPlacement(_ kind: CameraAlertKind) -> CameraAlertPlacement {
        switch kind {
        case .general: return CameraAlertPlacement(scale: 95, dx: 36, dy: 28)
        case .section: return CameraAlertPlacement(scale: 92, dx: 40, dy: 34)
        // 평균속도 상자는 구간 표지판 바로 위(기존 한 몸통일 때와 같은 자리)에 놓는다(0.7.130).
        case .sectionAvg: return CameraAlertPlacement(scale: 92, dx: 40, dy: -58)
        case .backward: return CameraAlertPlacement(scale: 100, dx: 36, dy: 30)
        case .limitSign: return CameraAlertPlacement(scale: 95, dx: 10, dy: 10)
        }
    }
    // 0.7.139: 0.2초마다 그려지는 단속 아이콘이 UserDefaults를 반복 조회하지 않도록
    // 5종 CameraAlertKind의 배치를 메모리에 캐시한다(변경·초기화 때 갱신).
    private static var cameraPlacementCache: [CameraAlertKind: CameraAlertPlacement] = [:]
    private static let cameraPlacementLock = NSLock()

    /// 저장된 단속 아이콘 배치. 값이 없으면 종류별 기본값, 있으면 범위 안으로 클램핑한다.
    static func cameraPlacement(_ kind: CameraAlertKind) -> CameraAlertPlacement {
        cameraPlacementLock.lock()
        defer { cameraPlacementLock.unlock() }
        if let cached = cameraPlacementCache[kind] { return cached }
        let defaults = UserDefaults.standard
        let fallback = defaultCameraPlacement(kind)
        let scale = (defaults.object(forKey: DriveSettingsKey.cameraScaleKey(kind)) as? NSNumber)?.doubleValue ?? fallback.scale
        let dx = (defaults.object(forKey: DriveSettingsKey.cameraOffsetXKey(kind)) as? NSNumber)?.doubleValue ?? fallback.dx
        let dy = (defaults.object(forKey: DriveSettingsKey.cameraOffsetYKey(kind)) as? NSNumber)?.doubleValue ?? fallback.dy
        let placement = CameraAlertPlacement(scale: CameraAlertMetrics.clampScale(scale),
                                             dx: CameraAlertMetrics.clampOffsetX(dx),
                                             dy: CameraAlertMetrics.clampOffsetY(dy))
        cameraPlacementCache[kind] = placement
        return placement
    }
    /// 편집기에서 바꾼 단속 아이콘 배치를 저장하고 메모리 캐시도 바로 갱신한다(0.7.139).
    static func saveCameraPlacement(_ placement: CameraAlertPlacement, for kind: CameraAlertKind) {
        let defaults = UserDefaults.standard
        defaults.set(placement.scale, forKey: DriveSettingsKey.cameraScaleKey(kind))
        defaults.set(placement.dx, forKey: DriveSettingsKey.cameraOffsetXKey(kind))
        defaults.set(placement.dy, forKey: DriveSettingsKey.cameraOffsetYKey(kind))
        cameraPlacementLock.lock()
        cameraPlacementCache[kind] = CameraAlertPlacement(
            scale: CameraAlertMetrics.clampScale(placement.scale),
            dx: CameraAlertMetrics.clampOffsetX(placement.dx),
            dy: CameraAlertMetrics.clampOffsetY(placement.dy))
        cameraPlacementLock.unlock()
    }
    /// 단속 아이콘 한 종류의 크기·위치를 기본값으로 되돌린다.
    static func resetCameraPlacement(_ kind: CameraAlertKind) {
        let defaults = UserDefaults.standard
        let fallback = defaultCameraPlacement(kind)
        defaults.set(fallback.scale, forKey: DriveSettingsKey.cameraScaleKey(kind))
        defaults.set(fallback.dx, forKey: DriveSettingsKey.cameraOffsetXKey(kind))
        defaults.set(fallback.dy, forKey: DriveSettingsKey.cameraOffsetYKey(kind))
        cameraPlacementLock.lock()
        cameraPlacementCache[kind] = fallback
        cameraPlacementLock.unlock()
    }
    /// Assisted Driving 배지 위치를 기본값(가로 정중앙, 속도 블록 기어 행 자리)으로 되돌린다(0.8.24).
    static func resetAssistedDrivingBadgePlacement() {
        let defaults = UserDefaults.standard
        defaults.set(AssistedDrivingBadgeMetrics.defaultOffsetX,
                     forKey: DriveSettingsKey.assistedDrivingBadgeOffsetX)
        defaults.set(AssistedDrivingBadgeMetrics.defaultOffsetY,
                     forKey: DriveSettingsKey.assistedDrivingBadgeOffsetY)
        defaults.set(AssistedDrivingBadgeMetrics.defaultScale,
                     forKey: DriveSettingsKey.assistedDrivingBadgeScale)
    }
    /// 고속도로 단속 안내 거리(m). 기본값 1,200m.
    static var highwayCameraAlertDistance: Int {
        UserDefaults.standard.object(forKey: DriveSettingsKey.highwayCameraAlertDistance) as? Int
            ?? CameraAlertDistance.highwayDefault
    }
    /// 국도·시내 단속 안내 거리(m). 기본값 600m.
    static var localCameraAlertDistance: Int {
        UserDefaults.standard.object(forKey: DriveSettingsKey.localCameraAlertDistance) as? Int
            ?? CameraAlertDistance.localDefault
    }
    /// 경유지 자동 전환 거리(km). 2~10km로 클램핑해 반환하고, 값이 없으면 2km.
    static var waypointAutoSwitchKm: Double {
        let saved = UserDefaults.standard.object(forKey: DriveSettingsKey.waypointAutoSwitchKm) as? Double
        return min(max(saved ?? 2, 2), 10)
    }
    /// 음성 안내 세부 항목. 마스터(`voiceGuide`)가 켜져 있을 때만 의미가 있다.
    static var voiceCamera: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.voiceCamera) as? Bool ?? true
    }
    static var voiceOverSpeed: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.voiceOverSpeed) as? Bool ?? true
    }
    static var voiceSchoolZone: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.voiceSchoolZone) as? Bool ?? true
    }
    static var voiceBusLane: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.voiceBusLane) as? Bool ?? true
    }
    static var voiceTurn: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.voiceTurn) as? Bool ?? true
    }
    static var voiceRoute: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.voiceRoute) as? Bool ?? true
    }
    /// 높이제한·중량제한·터널·휴게소 같은 시설·주의 안내는 기본으로 끈다.
    static var voiceFacility: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.voiceFacility) as? Bool ?? false
    }
    /// 안내 시작·종료 멘트. 기본값 true이고 `voiceGuide` 마스터와 무관하게 읽는다.
    static var voiceStartEnd: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.voiceStartEnd) as? Bool ?? true
    }
    /// 내비 화면 테마 설정 값("auto"·"day"·"night"). 기본값은 자동.
    static var naviThemeMode: String {
        UserDefaults.standard.string(forKey: DriveSettingsKey.naviThemeMode) ?? NaviThemeMode.auto.rawValue
    }
    /// 내비 안내 멘트 볼륨. 0.0~1.0으로 클램핑해 반환하고, 값이 없으면 1.0.
    static var voiceVolume: Double {
        clampedVolume(DriveSettingsKey.voiceVolume)
    }
    /// 경고음 볼륨. 0.0~1.0으로 클램핑해 반환하고, 값이 없으면 1.0.
    static var alertVolume: Double {
        clampedVolume(DriveSettingsKey.alertVolume)
    }
    /// 저장된 볼륨 값을 0.0...1.0으로 클램핑해 읽는다. 저장 값이 없으면 기본 1.0.
    private static func clampedVolume(_ key: String) -> Double {
        guard let number = UserDefaults.standard.object(forKey: key) as? NSNumber else { return 1.0 }
        return min(1.0, max(0.0, number.doubleValue))
    }
    /// 제한속도에 곱하는 초과 허용 배율. 예) 10% → 1.10
    static var overSpeedFactor: Double {
        1 + Double(max(0, overSpeedPercent)) / 100
    }
}

// MARK: - 내비 주야간 자동 전환 (0.7.144)

/// 내비 화면(KNNaviView) 주야간 모드. 기본값은 자동.
enum NaviThemeMode: String, CaseIterable {
    case auto, day, night

    var label: String {
        switch self {
        case .auto: return "자동"
        case .day: return "주간"
        case .night: return "야간"
        }
    }
}

/// 서울 기준 일출·일몰 시각으로 내비 주야간을 자동 판정한다.
/// 시각은 근사식(태양 적위·시간각)으로 계산하며, 1~2분 오차는 허용한다.
enum NaviTheme {
    private static let seoulTimezone = TimeZone(identifier: "Asia/Seoul") ?? .current

    static func mode(rawValue: String) -> NaviThemeMode {
        NaviThemeMode(rawValue: rawValue) ?? .auto
    }

    /// 그날의 일출·일몰 시각(서울 자정부터의 분).
    static func sunriseSunsetMinutes(for date: Date = Date()) -> (sunrise: Double, sunset: Double) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = seoulTimezone
        let dayOfYear = Double(calendar.ordinality(of: .day, in: .year, for: date) ?? 172)
        // 서울 위도 37.55°, 태양 적위 근사식(춘분·추분을 기준으로 한 사인 곡선).
        let latitude = 37.55 * Double.pi / 180.0
        let declination = 23.44 * Double.pi / 180.0 * sin(2.0 * Double.pi * (dayOfYear - 81.0) / 365.0)
        let cosH = (cos(90.833 * Double.pi / 180.0) - sin(latitude) * sin(declination))
            / (cos(latitude) * cos(declination))
        let hourAngleDeg = acos(min(1.0, max(-1.0, cosH))) * 180.0 / Double.pi
        // 서울(동경 126.9°)의 태양 정오는 KST 12시 32분쯤이다.
        let solarNoonMinutes = 12.0 * 60.0 + 32.0
        let halfDayMinutes = hourAngleDeg / 15.0 * 60.0
        return (solarNoonMinutes - halfDayMinutes, solarNoonMinutes + halfDayMinutes)
    }

    /// 지금 시각이 야간인지. 자동 모드는 서울 일출 전~일몰 이후를 야간으로 본다.
    static func isDark(modeRaw: String, date: Date = Date()) -> Bool {
        switch mode(rawValue: modeRaw) {
        case .day: return false
        case .night: return true
        case .auto:
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = seoulTimezone
            let comps = calendar.dateComponents([.hour, .minute], from: date)
            let minutes = Double((comps.hour ?? 12) * 60 + (comps.minute ?? 0))
            let times = sunriseSunsetMinutes(for: date)
            return minutes < times.sunrise || minutes >= times.sunset
        }
    }

    /// 자동 모드에서 다음에 주간/야간이 바뀌는 시각(일출 또는 일몰).
    static func nextChange(after date: Date = Date()) -> Date? {
        guard mode(rawValue: DriveSettings.naviThemeMode) == .auto else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = seoulTimezone
        let startOfToday = calendar.startOfDay(for: date)
        let times = sunriseSunsetMinutes(for: date)
        if let sunrise = calendar.date(byAdding: .second, value: Int(times.sunrise * 60), to: startOfToday),
           sunrise > date {
            return sunrise
        }
        if let sunset = calendar.date(byAdding: .second, value: Int(times.sunset * 60), to: startOfToday),
           sunset > date {
            return sunset
        }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday
        let tomorrowTimes = sunriseSunsetMinutes(for: tomorrow)
        return calendar.date(byAdding: .second, value: Int(tomorrowTimes.sunrise * 60), to: tomorrow)
    }
}

// MARK: - 단속 안내 거리 기준 (2026-12-18 요청)
//
// 고속도로·자동차전용도로(카메라 제한속도 90km/h 이상 포함)는 길게, 국도·시내는 짧게
// 앞에서 단속 카메라를 띄운다. 거리는 설정 탭에서 고른다.

enum CameraAlertDistance {
    static let highwayChoices = [800, 1000, 1200, 1500]
    static let localChoices = [400, 600, 800, 1000]
    static let highwayDefault = 1200
    static let localDefault = 600
    /// 고속도로 기준으로 볼 제한속도(km/h).
    static let highwaySpeedLimitKmh = 90

    /// 카메라 제한속도가 90km/h 이상이거나, 현재 도로가 고속도로·자동차전용도로이면 고속도로 기준.
    static func isHighway(limitKmh: Int?, roadIsHighway: Bool = false) -> Bool {
        roadIsHighway || (limitKmh ?? 0) >= highwaySpeedLimitKmh
    }

    /// 고속도로/국도·시내 설정에 따른 최대 안내 거리(m).
    static func maxDistance(isHighway: Bool) -> Double {
        Double(isHighway ? DriveSettings.highwayCameraAlertDistance : DriveSettings.localCameraAlertDistance)
    }

    /// "1,200m" 같은 선택지 표시.
    static func label(_ meters: Int) -> String {
        if meters >= 1000 {
            return "\(meters / 1000),\(String(format: "%03d", meters % 1000))m"
        }
        return "\(meters)m"
    }
}

// MARK: - 공통 컴포넌트

/// 화면 위쪽 큰 제목 + 한 줄 설명.
struct DriveScreenHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 32, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(DriveTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 카드 묶음 위 작은 회색 섹션 제목.
struct DriveSectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(DriveTheme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
    }
}

/// 둥근 카드. 시안의 회색 카드 묶음.
struct DriveCard<Content: View>: View {
    var spacing: CGFloat = 12
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: DriveTheme.radius, style: .continuous))
    }
}

struct DriveHairline: View {
    var body: some View {
        Rectangle()
            .fill(DriveTheme.stroke)
            .frame(height: 1)
    }
}

/// 제목/설명 + 오른쪽 상태값 한 줄. (카드 안 구분선과 함께 쓴다)
struct DriveInfoRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 제목/설명 + 초록 토글. 시안의 설정 토글 줄.
struct DriveToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(DriveTheme.green)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 눌러서 펼치는 줄 (제목 + 오른쪽 화살표).
struct DriveDisclosureRow: View {
    let title: String
    var subtitle: String? = nil
    let isExpanded: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DriveTheme.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.down")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(DriveTheme.textTertiary)
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 작은 라벨 배지 (업무용/개인용/준비 중 등).
struct DriveBadge: View {
    let text: String
    var background: Color = DriveTheme.cardRaised
    var foreground: Color = .white

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// 숫자 + 설명 타일 (차계부 상단 요약).
struct DriveStatTile: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 19, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// 두세 개 중 하나를 고르는 큰 세그먼트. 선택된 쪽만 색이 채워진다.
struct DriveSegmented<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    var tint: Color = DriveTheme.blue
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { selection = option.value }
                } label: {
                    Text(option.label)
                        .font(.system(size: 16, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .foregroundStyle(selection == option.value ? Color.white : DriveTheme.textSecondary)
                        .background(selection == option.value ? tint : DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// 카드 안 강조 버튼 (파랑/초록/빨강).
struct DrivePrimaryButton: View {
    let title: String
    var tint: Color = DriveTheme.blue
    var enabled: Bool = true
    var showsProgress: Bool = false
    /// 활성(탭 가능)이지만 흐리게 보여 줄 때. 차량 미연결처럼 탭하면 안내를 띄울 버튼에 쓴다(0.7.179).
    var dimmed: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if showsProgress {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                }
                Text(title)
                    .font(.system(size: 17, weight: .heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(tint)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled || showsProgress ? (dimmed ? 0.45 : 1) : 0.45)
    }
}

/// 카드 안 보조 버튼 (회색). 강조 버튼 옆에 나란히 둔다(0.7.121).
struct DriveSecondaryButton: View {
    let title: String
    /// 활성(탭 가능)이지만 흐리게 보여 줄 때(차량 미연결 — 탭하면 안내). 0.7.179.
    var dimmed: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .heavy))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(DriveTheme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(DriveTheme.cardRaised)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(dimmed ? 0.45 : 1)
    }
}

/// 글자만 있는 작은 버튼 줄.
struct DriveTextButton: View {
    let title: String
    var tint: Color = DriveTheme.blue
    var enabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(enabled ? tint : DriveTheme.textTertiary)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// 다크 입력칸 스타일.
struct DriveFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 15))
            .foregroundStyle(DriveTheme.textPrimary)
            .tint(DriveTheme.blue)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(DriveTheme.field)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

extension View {
    func driveField() -> some View {
        modifier(DriveFieldStyle())
    }
}
