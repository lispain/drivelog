import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 실제 주행 경로 기준 단속 카메라 필터
//
// 카카오 안전운행 모드는 목적지 없이 돌아서 실제 주행 경로를 모른 채 주변/예측 경로의
// 단속 카메라까지 화면과 음성으로 안내한다. 그래서 고속도로 본선 주행 중에도 진출 램프·
// 옆길(빠지는 길) 카메라 멘트가 그대로 나왔다.
// shouldPlayVoiceGuide는 카카오 SDK 백그라운드 스레드에서 동기로 불리므로 @MainActor 상태를
// 직접 읽을 수 없다. NSLock으로 보호되는 스냅샷을 두고 양쪽이 같은 값을 본다.
//  - route: RouteGuideService(카카오 길찾기 REST)의 실제 안내 경로선(routePoints)
//  - lastKatec: KNSDK가 알려 준 현위치 KATEC 좌표
//  - currentLatLon: 그 현위치에 대응하는 폰 GPS의 WGS84 좌표
//  - roadIsHighway: 지금 달리는 도로가 고속도로·자동차전용도로인지
//  - hasActiveAlert: 화면·PiP에 표시 중인 단속 배지(alert)가 있는지
final class ActiveRouteSafetyFilter {
    static let shared = ActiveRouteSafetyFilter()

    struct Snapshot {
        var route: RoutePolyline
        var lastKatec: (x: Double, y: Double)?
        var currentLatLon: (lat: Double, lon: Double)?
        var roadIsHighway: Bool
        var hasActiveAlert: Bool
        /// 화면 단속 배지가 마지막으로 활성 상태였던 시각(0.7.119).
        /// 배지가 꺼진 뒤에도 유지해, 지점을 통과하며 SDK가 통과음(.alram)을 내는
        /// 순간 배지가 먼저 사라졌어도 음성을 허용할 수 있게 한다.
        var lastActiveAlertAt: Date?
        /// 지금 경로상 안내 목록(guideSafeties)에 들어 있는 카메라 키.
        /// 음성 필터가 화면처럼 '주변 목록에만 있는 카메라(!inGuide)'를 구분할 수 있게 한다.
        var guideSafetyKeys: Set<String>
        /// 차량 BLE 샘플이 살아 있는지(0.7.120). false('연결 대기 중')면 단속·내비 음성을 쉰다.
        var vehicleConnected: Bool
        /// 사용자가 직접 연 내비 모드(KNNaviView)가 붙어 있는지(0.7.120).
        /// 이때는 BLE가 끊겨도 카카오내비 안내를 그대로 유지한다.
        var naviModeActive: Bool
    }

    /// 경로선에서 이 거리(m)를 넘으면 실제 경로가 아닌 빠지는 길·옆길 카메라로 본다.
    static let offRouteThresholdM = 75.0
    /// 현위치에서 이 거리(m) 이상 먼 카메라는 정밀 대조 대상에서 뺀다.
    static let preciseRangeM = 3_000.0

    private let lock = NSLock()
    private var route = RoutePolyline()
    private var lastKatec: (x: Double, y: Double)?
    private var currentLatLon: (lat: Double, lon: Double)?
    private var roadIsHighway = false
    private var hasActiveAlert = false
    private var lastActiveAlertAt: Date?
    /// 0.8.7: SDK가 "안내를 종료합니다" 종료 멘트를 재생하도록 허용한 마지막 시각.
    /// guidanceGuideEnded 뒤 1.5초 동안 SDK가 같은 종료 멘트를 냈는지 확인해 앱 fallback TTS와
    /// 겹쳐 재생되지 않게 한다. shouldPlayVoiceGuide(배경 스레드)가 기록하고 메인 액터가 읽는다.
    private var lastEndGuideAt: Date?
    private var guideSafetyKeys: Set<String> = []
    private var vehicleConnected = false
    private var naviModeActive = false
    /// 지금 KNTrip 경로 주행 모드로 시작하려는 안내 세션 키(0.7.147).
    /// 자동 전환 경로는 전송 그룹 ID(자동 전환 중에는 같은 키라 시작 멘트를 생략),
    /// 그 밖에는 전송 그룹 ID + 정차지 단계(+ 경유지)로 만든다(0.7.155).
    private var tripSessionKey = ""
    /// 0.8.4: 자동 전환으로 다음 정차지(stopIndex > 0)에 넘어간 여정인지.
    /// true면 시작 멘트를 저장된 키와 무관하게 무조건 생략한다(자동 전환 때는 남은 경유지가
    /// 바뀌어 세션 키가 달라지므로 키 비교만으로는 막지 못한다).
    private var suppressStartGuideAnnouncement = false
    /// "안내를 시작합니다" 시작 멘트를 이미 한 번 재생한 안내 세션 키.
    /// 앱 재시작·저장 경로 복원·BLE 재연결로 같은 여정을 다시 시작해도 중복 재생하지 않도록
    /// UserDefaults에 저장해 둔다. 새 목적지 전송과 자동 전환이 꺼진 경유지 다음 단계 전환은
    /// 키가 달라져 다시 재생하고, 자동 전환으로 다음 목적지에 넘어갈 때는 같은 키라 생략한다(0.7.155).
    private var startGuideAnnouncedKey: String
    private static let startGuideAnnouncedKeyDefaultsKey = "kakao.startGuide.announcedSessionKey"
    /// 목적지 없는 안전운행 모드의 첫 시작(세션 키가 빈 상태)에서만 시작 멘트를 한 번 허용한다(0.8.4).
    /// 한 번 목적지 여정이 시작된 뒤에는 키가 잠시 비어 들어와도 시작 멘트를 생략한다.
    private var emptyKeyStartGuidePending = true

    private init() {
        startGuideAnnouncedKey = UserDefaults.standard.string(forKey: Self.startGuideAnnouncedKeyDefaultsKey) ?? ""
    }

    /// 지금 시작하려는 KNTrip 여정의 안내 세션 키를 맞춘다(0.7.147).
    /// suppressStartGuide가 true면(자동 전환 다음 정차지) 시작 멘트를 무조건 생략한다(0.8.4).
    func setTripSessionKey(_ key: String, suppressStartGuide: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        tripSessionKey = key
        suppressStartGuideAnnouncement = suppressStartGuide
        if !key.isEmpty { emptyKeyStartGuidePending = false }
    }

    /// 목적지 없는 안전운행 모드로 안내를 새로 시작할 때, 빈 세션 키의 시작 멘트를 한 번 허용하도록 표시한다(0.8.4).
    func allowEmptyKeyStartGuideOnce() {
        lock.lock(); defer { lock.unlock() }
        emptyKeyStartGuidePending = true
    }

    /// 안내 시작 멘트 재생 판정 결과(0.8.4). 호출한 쪽이 이유와 키를 진단 로그로 그대로 남길 수 있게 한다.
    enum StartGuideAnnouncementDecision: Equatable {
        case play(key: String, prev: String)
        case skipDuplicate(key: String)
        case skipAutoSwitchNextStop(key: String)
        case skipNoSessionKey

        var isAllowed: Bool {
            if case .play = self { return true }
            return false
        }
    }

    /// 안내 시작 멘트("안내를 시작합니다")를 지금 재생해도 되는지 판단한다(0.7.147·0.8.4).
    /// - 자동 전환 다음 정차지(suppressStartGuide)면 저장된 키와 무관하게 생략한다.
    /// - 같은 안내 세션 키로 이미 재생했으면 생략한다(중복 재생 방지).
    /// - 세션 키가 비어 있으면 목적지 없는 안전운행 모드의 첫 시작일 때만 허용한다.
    /// - 처음 보는 세션이면 허용하고, 이 키를 UserDefaults에 저장해 앱이 재시작돼도 기억한다.
    func consumeStartGuideAnnouncement() -> StartGuideAnnouncementDecision {
        lock.lock(); defer { lock.unlock() }
        let key = tripSessionKey
        let prev = startGuideAnnouncedKey
        if suppressStartGuideAnnouncement {
            return .skipAutoSwitchNextStop(key: key)
        }
        if key.isEmpty {
            guard emptyKeyStartGuidePending else { return .skipNoSessionKey }
            emptyKeyStartGuidePending = false
            return .play(key: key, prev: prev)
        }
        if prev == key { return .skipDuplicate(key: key) }
        startGuideAnnouncedKey = key
        UserDefaults.standard.set(key, forKey: Self.startGuideAnnouncedKeyDefaultsKey)
        return .play(key: key, prev: prev)
    }

    /// 0.8.7: SDK 종료 멘트를 재생하기로 한 시각을 기록한다.
    func noteEndGuidePlayed(at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        lastEndGuideAt = date
    }

    /// 0.8.7: endedAt보다 windowSeconds 전부터 지금 사이에 SDK 종료 멘트 재생 기록이 있는지.
    func hasRecentEndGuide(since endedAt: Date, windowSeconds: TimeInterval = 3.0) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let last = lastEndGuideAt else { return false }
        return last >= endedAt.addingTimeInterval(-windowSeconds)
    }

    /// 안내 세션을 멈출 때 종료 멘트 기록도 비운다(0.8.7).
    func resetEndGuideHistory() {
        lock.lock(); defer { lock.unlock() }
        lastEndGuideAt = nil
    }

    /// 차량 BLE 연결 여부(0.7.120). 끊기면(내비 모드가 아닐 때) 통과음 유예 포함 단속 음성 상태를 비운다.
    func setVehicleConnected(_ connected: Bool) {
        lock.lock(); defer { lock.unlock() }
        vehicleConnected = connected
        if !connected && !naviModeActive {
            hasActiveAlert = false
            lastActiveAlertAt = nil
        }
    }

    /// 내비 모드(KNNaviView)를 직접 연 상태(0.7.120).
    func setNaviModeActive(_ active: Bool) {
        lock.lock(); defer { lock.unlock() }
        naviModeActive = active
        if !active && !vehicleConnected {
            hasActiveAlert = false
            lastActiveAlertAt = nil
        }
    }

    /// 안내 경로가 설정·갱신·해제(nil)될 때마다 동기화한다. 경로가 없으면 빈 경로선.
    func setRoute(_ points: [RoutePoint]) {
        let polyline = points.count >= 2 ? RoutePolyline(points: points) : RoutePolyline()
        lock.lock(); defer { lock.unlock() }
        route = polyline
    }

    func updateLastKatec(x: Double, y: Double) {
        lock.lock(); defer { lock.unlock() }
        lastKatec = (x, y)
    }

    func updatePosition(lat: Double, lon: Double) {
        lock.lock(); defer { lock.unlock() }
        currentLatLon = (lat, lon)
    }

    func updateRoad(isHighway: Bool) {
        lock.lock(); defer { lock.unlock() }
        roadIsHighway = isHighway
    }

    func setHasActiveAlert(_ has: Bool) {
        lock.lock(); defer { lock.unlock() }
        hasActiveAlert = has
        // 배지가 활성인 동안은 계속 갱신하고, 꺼질 때(has=false)는 마지막 활성 시각을 남긴다.
        if has { lastActiveAlertAt = Date() }
    }

    /// 안내 세션을 멈출 때만 배지 이력 시각도 초기화한다(통과음 유예를 다음 세션까지 끌고 가지 않게).
    func resetActiveAlertHistory() {
        lock.lock(); defer { lock.unlock() }
        hasActiveAlert = false
        lastActiveAlertAt = nil
    }

    /// 경로상 안내 목록(guideSafeties)에 들어 있는 카메라 키를 맞춘다.
    func updateGuideSafetyKeys(_ keys: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        guideSafetyKeys = keys
    }

    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(route: route, lastKatec: lastKatec, currentLatLon: currentLatLon,
                        roadIsHighway: roadIsHighway,
                        hasActiveAlert: hasActiveAlert, lastActiveAlertAt: lastActiveAlertAt,
                        guideSafetyKeys: guideSafetyKeys,
                        vehicleConnected: vehicleConnected, naviModeActive: naviModeActive)
    }

    /// KATEC 좌표(x, y)의 단속 카메라가 지금 안내 중인 경로선에서 75m 넘게 벗어났는지.
    /// 경로선·KATEC 기준점·폰 GPS 위치 중 하나라도 없으면 판단하지 않는다(false).
    /// 현위치에서 3km 이상 먼 카메라도 정밀 대조 대상이 아니라 false.
    func isOffRoute(katecX: Double, katecY: Double) -> Bool {
        let snap = snapshot()
        guard snap.route.points.count >= 2,
              let katec = snap.lastKatec,
              let here = snap.currentLatLon else { return false }
        let dx = katecX - katec.x
        let dy = katecY - katec.y
        guard dx * dx + dy * dy < Self.preciseRangeM * Self.preciseRangeM else { return false }
        // KATEC은 미터 단위 평면 좌표라 현위치로부터의 오프셋을 위경도로 환산한다.
        let safetyLat = here.lat + dy / 111_320.0
        let safetyLon = here.lon + dx / (111_320.0 * cos(here.lat * .pi / 180.0))
        let offset = snap.route.project(lat: safetyLat, lon: safetyLon).offsetM
        return offset > Self.offRouteThresholdM
    }
}

/// KNSDK 경로 주행(KNTrip) 모드로 안내할 목적지.
struct KakaoTripDestination: Equatable {
    var name: String
    var latitude: Double
    var longitude: Double
    /// 주소(있으면 KNTrip 목적지·경유지 KNPOI에 함께 넘긴다).
    var address: String = ""
    /// 목적지 동일 판단 키(소수점 5자리 ≈ 1m).
    var key: String { String(format: "%.5f,%.5f", latitude, longitude) }
    /// 앱 화면·전송 기록이 쓰는 DestinationPlace 형태로 바꾼다.
    var place: DestinationPlace {
        DestinationPlace(name: name, roadAddress: address, lotAddress: "",
                         latitude: latitude, longitude: longitude)
    }
}

/// 내비 모드(KNNaviView) 안에서 고른 장소를 앱에서 어떻게 반영할지(0.7.118).
enum NaviPlaceRole: String, Equatable {
    /// 지금 최종 목적지는 그대로 두고 경유지로 앞에 추가한다.
    case waypoint
    /// 최종 목적지를 이 장소로 바꾼다.
    case destination
}

/// 내비 모드 안에서 경로가 새로 잡혔거나(충전기 버튼 등) 사용자가 목적지를 직접 골랐을 때
/// 경유지 여부와 업무용/개인용을 묻는 팝업 요청(0.7.118).
struct NaviPlacePrompt {
    enum Source {
        /// KNNaviView 내부 동작(충전기 버튼·내비 메뉴·경유지 추가 등)으로 경로가 바뀜.
        case sdkRouteChange
        /// 내비 모드 상단 목적지 검색·지도 롱터치로 사용자가 직접 골랐음.
        case manualSearch
    }
    let id = UUID()
    /// 대상 장소(새 목적지 또는 추가된 경유지).
    var place: DestinationPlace
    /// 팝업의 기본 선택(SDK가 경유지로 넣었으면 경유지, 목적지가 바뀌었으면 목적지).
    var suggestedRole: NaviPlaceRole
    /// 지금 앱 최종 목적지. nil이면 '경유지로 추가'는 고를 수 없다.
    var currentGoal: DestinationPlace?
    /// 집/회사 등 즐겨찾기에서 고른 경우의 종류.
    var kind: StopKind = .place
    var source: Source
    /// SDK가 잡은 여정의 목표·경유지 서명(같은 변경으로 팝업을 되풀이하지 않기 위함).
    var tripSignature: String?
    /// Only set for a verified route-detail facility on an active automatic queue.
    var activeRestInsertion: ActiveRestStopInsertion? = nil
}

/// 카카오내비 SDK(KNGuidance) 경로 안내가 알려 주는 실시간 TBT·남은 거리·도착 시간(0.7.117).
/// 계기판 상단 TBT 배너·요약 바가 내비 모드(KNNaviView)와 같은 경로·회전·거리·도착 시각을
/// 보여 주도록, KakaoSafetyService가 KNGuidance 델리게이트 콜백마다 이 값을 발행한다.
/// - curDirection → nextGuidance·nextSymbol·nextDistanceM (KNGuide_Route.curDirection)
/// - nextDirection → secondGuidance·secondSymbol·secondDistanceM (KNGuide_Route.nextDirection)
/// - remainDist·remainTime → remainingM·remainingSec (KNTrip_GuidanceExtension)
/// - mainDirectionList() → upcomingSteps (KNRoute, 경로 상세 목록)
struct SdkRouteGuide: Equatable {
    /// 안내 중인 목적지 이름.
    var destinationName: String
    /// 현재 회전 안내(KNGuide_Route.curDirection)의 문구·화살표·남은 거리·지점 이름.
    var nextGuidance: String
    var nextSymbol: String
    var nextDistanceM: Double
    var nextName: String
    /// 다음 회전 안내(KNGuide_Route.nextDirection).
    var secondGuidance: String
    var secondSymbol: String?
    var secondDistanceM: Double
    /// 목적지까지 남은 거리(m)와 남은 시간(초). 도착 예정 시각 = 지금 + remainingSec.
    var remainingM: Double
    var remainingSec: Double
    /// 경로 상세용 주요 회전구간 목록(가까운 순). RouteStep.symbol에 KNRGCode 아이콘.
    var upcomingSteps: [RouteStep]
    /// 현재 SDK 주경로의 요금소와 남은 예상 통행료. 실제 하이패스 결제 기록이 아니다.
    var tollGates: [RouteTollGate] = []
    var nextTollGate: RouteTollGate? = nil
    var expectedTollWon: Int? = nil
}

// MARK: - 카카오내비 KNSDK 안전운행 안내
//
// 카카오내비 길찾기 SDK(KNSDK-UI, SPM https://github.com/kakaomob/KNSDK-UI.git)로
// 단속카메라·구간단속·제한속도 안내를 받는다.
// - 목적지가 있으면: 같은 목적지로 KNTrip을 만들어 start(with: trip) 경로 주행 모드를 쓴다.
//   그러면 KNSDK가 실제 주행 경로 위의 단속·안전 정보만 안내한다.
// - 목적지가 없거나 KNTrip 생성에 실패하면: start(with: nil) 목적지 없는 안전운행 모드로
//   돌고, ActiveRouteSafetyFilter 경로선 필터가 안전장치로 빠지는 길 카메라를 거른다.
// 초기화에는 REST API 키가 아니라 같은 카카오 앱의 "네이티브 앱 키"가 필요하고,
// 카카오디벨로퍼스에 iOS 번들 ID(com.lispain.teslablelogger) 등록이 필요하다.
// 안내 세션 시작마다 /safety 사용량이 1건 차감되므로 시작/중지를 반복하지 않는다.

#if canImport(KNSDK)
import KNSDK

@MainActor
final class KakaoSafetyService: NSObject, ObservableObject,
    KNGuidance_SafetyGuideDelegate, KNGuidance_LocationGuideDelegate,
    KNGuidance_VoiceGuideDelegate, KNGuidance_RouteGuideDelegate,
    KNGuidance_GuideStateDelegate, KNGuidance_CitsGuideDelegate {
    /// PiP 타이머·AppModel이 대시보드 뷰 없이 직접 읽고 구동할 수 있게 공유한다.
    static let shared = KakaoSafetyService()
    /// 지금 경로 주행(KNTrip) 모드로 안내 중인 여정. 내비 모드(KNNaviView)를 만들 때 넘긴다.
    /// 목적지가 없거나 안전운행 모드로 돌아가면 nil.
    @Published private(set) var currentTrip: KNTrip?
    /// 카카오내비 SDK 경로 안내 중(tripKeyActive != nil)일 때의 실시간 TBT·남은 거리·도착 시간(0.7.117).
    /// 계기판 상단 TBT 배너·요약 바(RouteGuideService 경유)와 PiP·잠금화면이 이 값을 쓴다.
    /// 안전운행 모드이거나 KNTrip을 만드는 중·실패 시(경로 안내 전)에는 nil이다.
    @Published private(set) var sdkGuide: SdkRouteGuide?
    /// 내비 모드(KNNaviView) 안에서 경로가 바뀌었거나 목적지를 직접 골랐을 때 띄우는 팝업 요청(0.7.118).
    @Published var naviRoutePrompt: NaviPlacePrompt?
    /// 내비 모드(KNNaviView)가 떠 있으면 델리게이트 콜백을 그대로 전달한다(0.7.114).
    /// nonisolated 델리게이트 메서드에서도 닿도록 스레드 안전 상자에 weak로 둔다.
    private final class NaviViewBox: @unchecked Sendable {
        weak var view: KNNaviView?
    }
    nonisolated private let naviViewBox = NaviViewBox()
    @Published var alert: CameraAlert?
    @Published var statusText = ""
    /// 카카오 단속 안내가 실제로 돌고 있는지. 주행 화면 맨 윗줄 표시에 쓴다.
    @Published var isGuiding = false
    /// 사용자가 직접 연 내비 모드(KNNaviView)가 붙어 있는지(0.7.120).
    /// 이때는 BLE가 끊겨도 KNNaviView·카카오내비 음성 안내를 그대로 유지한다.
    private(set) var isNaviModeActive = false
    /// 차량 BLE 샘플이 살아 있는지(AppModel.isBLESampleFresh, 0.7.120).
    /// false('연결 대기 중')면 화면 단속 배지·음성·경고음을 멈춘다. KNSDK 안내 세션 자체는 끊지 않는다
    /// (세션 시작마다 사용량이 차감되고, 내비 모드 KNNaviView가 이 세션을 쓰기 때문).
    private(set) var isVehicleConnected = false
    /// 정션뷰(교차로 확대 이미지). KNGuidance_RouteGuideDelegate의 imgDirection.directionImg를 그대로 발행한다.
    /// 이미지가 없거나 안내가 끝나면 nil.
    @Published var junctionImage: UIImage?
    /// 차선 안내(좌→우 차로별 정보). KNGuide_Route.lane.laneInfos를 경량 모델로 옮겨 발행한다.
    @Published var laneInfos: [RouteLaneInfo] = []
    private(set) var isRunning = false
    private var initializedKey = ""
    private var initializationRetry = ProviderRetryGate()
    private var initializationGeneration = 0
    private var lastKatec: (x: Double, y: Double)?
    /// 경로상 안전정보와 주변 안전정보를 따로 보관해 합친다. 목적지 없는
    /// 안전운행 모드에서는 카메라가 주변 목록으로만 오는 경우가 있어,
    /// 한쪽만 보면 아이콘이 아예 안 뜰 수 있다.
    private var guideSafeties: [KNSafety] = []
    private var aroundSafeties: [KNSafety] = []
    var onLog: ((String) -> Void)?
    /// 내비 모드(KNNaviView)에서 SDK 경로 안내가 종료됐을 때(내비 안내 종료·도착 등)를 Dashboard에 알린다.
    /// 계기판이 REST 폴백으로 옛 목적지를 되살리지 않고 잠금화면·PiP 안내도 함께 끝내게 하기 위함이다(0.7.123).
    var onSdkGuideEnded: (() -> Void)?
    private var lastDiagText = ""
    private var lastDiagAt = Date.distantPast
    /// 지금 달리고 있는 도로 종별(경로 안내가 있을 때만 KNSDK가 알려 준다).
    private var currentRoadType: KNRoadType?
    /// 지금 달리고 있는 도로명(KNSDK 위치 안내). 도로 종별이 비어 있을 때 "고속" 포함 여부로 고속도로를 본다(0.7.130).
    private var currentRoadName: String?
    // Corroboration only: SDK map-matched position is not a raw GPS fix or
    // independent proof of the lane. Never use primary planned-route fallback.
    private var handoffRoadMatch: (name: String, x: Double, y: Double, receivedAt: Date)?
    /// 지금 고속도로(또는 자동차전용도로·도시고속도로)를 달리고 있는지(0.7.130).
    /// 경로 상세의 '휴게소만' 토글을 고속도로 진입 중에만 보여 줄 때 쓴다.
    @Published private(set) var isOnHighway = false
    /// 직전 구간 시점 카메라의 제한속도 캐시. KNSafety_Section에 제한속도가 비어 있을 때 쓴다.
    private var lastSectionLimitKmh: Int?
    /// 구간단속 진행 중 여부. 구간 안내 객체(KNSafety_Section)가 들어오면 켜고 구간이 끝나면 끈다.
    private var sectionActive = false
    /// 구간단속 남은 거리 실시간 보간 상태(0.7.108).
    /// didUpdateSafetyGuide가 준 (remainDist, 현위치 KATEC)를 기준점으로 저장하고,
    /// 위치 안내(didUpdate aLocationGuide)가 올 때마다 이동 거리만큼 차감해
    /// KNSafety_Section.remainDist가 고정돼 있는 사이에도 거리가 매초 부드럽게 줄어들게 한다.
    private var sectionProgress: SectionProgress?
    /// 같은 구간 안에서 원본 remainDist가 이만큼 넘게 바뀌면 재측정으로 보고 기준점을 다시 잡는다.
    private static let sectionProgressRebaseM: Double = 120
    /// 0.8.52: SDK 목록에서 사라진 뒤에만 쓰는 후면 단속 카메라 보수적 보조 유지 상태.
    private struct RearCameraHold {
        let key: String
        var roadSignature: String
        var name: String
        var limitKmh: Int?
        var anchorX: Double
        var anchorY: Double
        var anchorAt: Date
    }
    private var rearCameraHold: RearCameraHold?
    /// 마지막 위치 안내 수신 시각(신선한 위치 증거 판단용).
    private var lastLocationAt = Date.distantPast
    /// 0.8.52: 구간 시작·종점 점 카메라별 최소 직선거리(지나갔거나 멀어지는 후보 억제용).
    private var sectionCameraBestDistance: [String: Double] = [:]
    /// 0.8.52: 구간 시작 카메라를 실제로 관측한 최근 시각(실제 진입 확인용).
    private var lastSectionStartSeenAt = Date.distantPast
    /// 0.8.52: 실제 진행 객체(KNSafety_Section) 수신 뒤의 자체 평균 기록.
    private var sectionAverageTracker = SectionAverageTracker()
    /// 단속 배지가 꺼진 뒤에도 통과음(.alram, guideObj 없음)을 허용하는 시간(초, 0.7.119).
    /// 지점을 지나칠 때 SDK 통과음이 배지 소멸 직후에 오는 것을 받아 준다.
    nonisolated private static let alertSoundGraceSeconds: TimeInterval = 10

    /// 구간단속 남은 거리 보간 상태.
    private struct SectionProgress {
        /// 추적 중인 구간 안내 객체의 키(코드+좌표).
        var key: String
        /// 마지막으로 받은 원본 remainDist(m).
        var rawRemainM: Double
        /// 기준점의 남은 거리(m).
        var anchorRemainM: Double
        /// 기준점이 된 현위치 KATEC 좌표.
        var anchorKatec: (x: Double, y: Double)?
        /// 기준점 이후 누적 이동 거리(m).
        var traveledM: Double
        /// 화면에 쓸 현재 남은 거리(m).
        var remainM: Double { max(0, anchorRemainM - traveledM) }
    }
    /// 단속 거리 0.2초(5Hz) 표시 보간 상태(0.7.109).
    private var alertTicker: Timer?
    private var alertTickAt = Date()
    /// 마지막 기준점(위치·SDK 갱신) 이후 속도로 차감한 누적 거리(m).
    private var alertDecrementM: Double = 0
    /// 보간 기준점이 된 단속 후보의 키.
    private var alertCandidateKey = ""
    /// 기준점 후보의 차감 전 거리(m)·구간 남은 거리(m).
    private var alertBaseDistanceM: Double = 0
    private var alertBaseSectionRemainM: Int?

    /// updateAlert를 부른 계기. 위치·SDK 값이 새로 온 경우에만 표시 보간의 기준을 다시 잡는다.
    private enum AlertResync {
        /// 주변 목록 갱신 등 — 지금 표시 보간을 유지한다.
        case none
        /// didUpdate aLocationGuide — 실제 위치 기준으로 다시 잡는다.
        case position
        /// didUpdateSafetyGuide — SDK 값(구간 remainDist)이 새로 바뀐 경우에만 다시 잡는다.
        case sdk
    }
    /// KNTrip 경로 주행 모드로 안내할 목적지. nil이면 안전운행 모드다.
    private var tripDestination: KakaoTripDestination?
    /// 활성 경로 안내(목적지가 있는 KNTrip/SDK 안내) 중인지 — 백그라운드 위치 유지 판단용(0.7.147).
    var hasActiveTripDestination: Bool { tripDestination != nil }
    /// 지금 여정의 안내 세션 키(자동 전환은 전송 그룹 ID, 그 밖에는 전송 그룹#정차지 단계).
    /// 앱이 직접 만들어 넘기고, 없으면 목적지 키를 쓴다. 안내 시작 멘트 중복 재생 방지에 쓴다(0.7.147).
    private var tripSessionKey = ""
    /// 0.8.4: 자동 전환으로 다음 정차지(stopIndex > 0)에 넘어간 여정인지. true면 시작 멘트를 무조건 생략한다.
    private var tripSuppressStartGuide = false

    /// 실제로 guidance.start(with: trip)에 넣을 세션 키(경유지가 있으면 함께 넣는다).
    private func announcementKey(for destination: KakaoTripDestination, vias: [KakaoTripDestination]) -> String {
        let base = tripSessionKey.isEmpty ? destination.key : tripSessionKey
        guard !vias.isEmpty else { return base }
        return "\(base)|\(vias.map(\.key).joined(separator: ";"))"
    }
    /// 앱이 알고 있는 경유지 목록(최종 목적지 앞에 순서대로). 내비 모드에서 추가한 경유지도 포함한다(0.7.118).
    private var tripVias: [KakaoTripDestination] = []
    /// 마지막으로 확인한 SDK 여정(목표+경유지) 서명. 같은 변경으로 팝업을 되풀이하지 않는다(0.7.118).
    private var lastObservedNaviTripSignature = ""
    /// 팝업에서 취소한 SDK 경로 변경의 서명(0.7.121). 복원이 SDK에 반영되기 전에
    /// 같은 변경 여정 콜백이 다시 와도 팝업을 되풀이하지 않는다.
    private var suppressedNaviTripSignature = ""
    /// 지금 KNSDK가 경로 주행(KNTrip) 모드로 안내 중인 목적지 키.
    private var tripKeyActive: String?
    /// makeTrip 요청 중인 목적지 키(중복 요청 방지).
    private var tripMakingKey: String?
    /// 마지막 makeTrip 시도 목적지 키와 시각(같은 목적지 실패 시 재시도 간격 제한).
    private var tripLastAttemptKey: String?
    private var tripLastAttemptAt = Date.distantPast
    /// 앱이 의도적으로 경로를 갈아끼우는 중(guidance.start 호출 직후). 이때 SDK가 이전 안내에 대한
    /// guidanceGuideEnded를 보내도 외부 종료(내비 모드 X·도착)로 오인하지 않는다(0.7.123).
    private var isReplacingTrip = false
    /// 의도적 경로 교체 표시의 세대. 늦게 도착한 종료 콜백도 짧은 시간 동안 무시한다.
    private var replaceGuardToken = 0
    /// 0.8.7: 안내 종료 멘트 앱 fallback 대기 세대. 새 안내가 시작되거나 다음 종료가 들어오면 올려
    /// 이전에 예약한 1.5초 대기 작업을 버린다.
    private var endGuideFallbackToken = 0
    /// 0.8.7: 같은 안내 종료 이벤트에서 fallback을 중복 예약·재생하지 않기 위한 표시.
    /// 새 안내가 시작되면 다시 연다.
    private var endGuideFallbackHandled = false
    /// 0.8.7: SDK 종료 멘트가 없을 때 앱이 대신 종료 멘트를 내기까지 기다리는 시간(1.5초).
    private static let endGuideFallbackDelayNanos: UInt64 = 1_500_000_000
    /// 0.8.7: 이 시간(초) 안에 SDK 종료 멘트 재생 기록이 있으면 앱 fallback을 내지 않는다.
    private static let endGuideRecentWindowSeconds: TimeInterval = 3.0

    /// 새 안내가 시작되면 종료 멘트 fallback 가드를 다시 열고 대기 중인 예약을 취소한다(0.8.7).
    private func resetEndGuideFallback() {
        endGuideFallbackHandled = false
        endGuideFallbackToken += 1
    }

    /// 의도적 경로 교체(guidance.start(with:)) 직전에 부른다.
    /// SDK가 이전 안내에 대한 guidanceGuideEnded를 먼저 보낼 수 있어 잠깐 동안 외부 종료로 보지 않는다.
    private func beginTripReplacement() {
        replaceGuardToken += 1
        let token = replaceGuardToken
        isReplacingTrip = true
        resetEndGuideFallback()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, self.replaceGuardToken == token else { return }
            self.isReplacingTrip = false
        }
    }
    /// makeTrip 응답 세대. 목적지 변경·안전운행 복귀 때 올라가 늦은 응답을 버린다.
    private var tripGeneration = 0
    /// KNSDK 안내가 한 번이라도 시작됐는지(초기 makeTrip 실패 시 안전운행 시작 판단).
    private var guidanceActive = false
    /// 같은 목적지 makeTrip 실패 시 재시도 간격(초).
    private static let tripRetryInterval: TimeInterval = 15
    /// 0.8.11: 경로 상세를 만들 때 본 SDK 경로(routesOnGuide) 구조 서명. 바뀔 때만 진단 로그를 남긴다.
    private var lastRouteLegSignature = ""
    // 요금소 목록은 현재 SDK 주경로 객체가 바뀔 때만 추출한다. 경로 위 누적 위치
    // 차이만 계산하며 별도 길찾기/네트워크 요청이나 BLE 차량 명령은 하지 않는다.
    private var tollRoute: KNRoute?
    private var tollRouteTrip: KNTrip?
    private var tollRouteGeneration = 0
    private var tollGateCache: [LiveTollSupport.Gate] = []
    private var tollCatalogueAvailable = false
    private var tollCatalogueAttemptAt = Date.distantPast
    private var tollCatalogueAttempts = 0
    private var tollTracker = LiveTollSupport()
    private var tollRouteSuspended = false
    private var tollLastObservedAt: Date?
    private var tollEarliestObservation: Date?
    private var tollExpiryTask: Task<Void, Never>?

    /// 추천경로 확인 팝업이 KNSDK를 먼저 초기화한 경우, 같은 키로 다시 initialize하지 않도록 기록한다.
    func noteInitializedExternally(key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if initializedKey.isEmpty { initializedKey = trimmed }
        if initializedKey == trimmed { initializationRetry.reset() }
    }

    /// 네이티브 앱 키가 있으면 SDK 초기화 후 안전운행 모드를 시작한다.
    /// 이미 실행 중이면 아무것도 하지 않는다(세션 재시작 시 사용량 추가 차감 방지).
    func startIfNeeded(nativeKey: String) {
        let key = nativeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !isRunning else { return }
        guard initializationRetry.canAttempt(key: key, delay: 60) else { return }
        isRunning = true
        if initializedKey == key {
            startSafetyGuide()
            if !isRunning {
                initializationRetry.markFailure(key: key)
                onLog?("진단: 카카오 SDK 안내 시작 실패")
            }
            return
        }
        guard let sdk = KNSDK.sharedInstance() else {
            isRunning = false
            isGuiding = false
            initializationRetry.markFailure(key: key)
            statusText = "카카오 단속 안내 SDK를 시작하지 못했습니다."
            onLog?("진단: 카카오 SDK 초기화 실패 · SDK 없음")
            return
        }
        initializationGeneration += 1
        let generation = initializationGeneration
        statusText = "카카오 단속 안내 연결 중..."
        sdk.initialize(
            withAppKey: key,
            clientVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.7.4"
        ) { [weak self] error in
            Task { @MainActor in
                guard let self, self.initializationGeneration == generation, self.isRunning else { return }
                if let error {
                    self.isRunning = false
                    self.isGuiding = false
                    self.initializationRetry.markFailure(key: key)
                    self.statusText = "카카오 단속 안내 초기화 실패(\(error.code)). 네이티브 앱 키와 앱 등록 상태를 확인하세요."
                    self.onLog?("진단: 카카오 SDK 초기화 실패 · 코드 \(error.code) · 60초 후 재시도 가능")
                    return
                }
                self.initializationRetry.reset()
                self.initializedKey = key
                self.startSafetyGuide()
                if !self.isRunning {
                    self.initializationRetry.markFailure(key: key)
                    self.onLog?("진단: 카카오 SDK 안내 시작 실패")
                }
            }
        }
    }

    func stop() {
        handoffRoadMatch = nil
        guard isRunning else { return }
        initializationGeneration += 1
        KNSDK.sharedInstance()?.sharedGuidance()?.stop()
        isRunning = false
        isGuiding = false
        alert = nil
        statusText = ""
        sectionActive = false
        lastSectionLimitKmh = nil
        sectionProgress = nil
        rearCameraHold = nil
        lastLocationAt = .distantPast
        sectionCameraBestDistance = [:]
        lastSectionStartSeenAt = .distantPast
        sectionAverageTracker.reset()
        stopAlertTicker()
        alertCandidateKey = ""
        alertBaseSectionRemainM = nil
        clearRouteGuideDisplay()
        guideSafeties = []
        aroundSafeties = []
        ActiveRouteSafetyFilter.shared.updateGuideSafetyKeys([])
        tripGeneration += 1
        tripKeyActive = nil
        tripMakingKey = nil
        isReplacingTrip = false
        replaceGuardToken += 1
        tripVias = []
        lastObservedNaviTripSignature = ""
        suppressedNaviTripSignature = ""
        naviRoutePrompt = nil
        guidanceActive = false
        currentTrip = nil
        sdkGuide = nil
        ActiveRouteSafetyFilter.shared.resetActiveAlertHistory()
        ActiveRouteSafetyFilter.shared.resetEndGuideHistory()
        ActiveRouteSafetyFilter.shared.setTripSessionKey("")
        tripSessionKey = ""
        resetEndGuideFallback()
    }

    /// 차량 BLE 연결 여부를 반영한다(0.7.120).
    /// 끊기면('연결 대기 중') 단속 배지·표시 보간·통과음 유예를 비우고,
    /// 다시 연결되면 지금 받아 둔 단속 목록으로 배지를 바로 복원한다.
    func setVehicleConnected(_ connected: Bool) {
        guard isVehicleConnected != connected else { return }
        isVehicleConnected = connected
        ActiveRouteSafetyFilter.shared.setVehicleConnected(connected)
        if connected {
            if isGuiding { updateAlert(resync: .sdk) }
        } else {
            suppressAlertsForDisconnectIfNeeded()
        }
    }

    /// BLE 미연결('연결 대기 중')이면 단속 배지·경고음을 멈춘다.
    /// 사용자가 직접 연 내비 모드(KNNaviView)는 SDK 화면·음성이 이 세션을 쓰므로 유지한다.
    private func suppressAlertsForDisconnectIfNeeded() {
        guard !isNaviModeActive else { return }
        clearAlertForDisconnect()
    }

    /// 화면 단속 배지·0.2초 보간·통과음 유예를 모두 비운다.
    private func clearAlertForDisconnect() {
        alert = nil
        alertCandidateKey = ""
        alertDecrementM = 0
        alertBaseSectionRemainM = nil
        stopAlertTicker()
        sectionActive = false
        lastSectionLimitKmh = nil
        sectionProgress = nil
        rearCameraHold = nil
        lastLocationAt = .distantPast
        sectionCameraBestDistance = [:]
        lastSectionStartSeenAt = .distantPast
        sectionAverageTracker.reset()
        ActiveRouteSafetyFilter.shared.resetActiveAlertHistory()
    }

    private func startSafetyGuide() {
        guard let guidance = KNSDK.sharedInstance()?.sharedGuidance() else {
            isRunning = false
            isGuiding = false
            statusText = "카카오 단속 안내를 시작하지 못했습니다."
            return
        }
        guidance.safetyGuideDelegate = self
        guidance.locationGuideDelegate = self
        guidance.voiceGuideDelegate = self
        guidance.routeGuideDelegate = self
        // 내비 모드(KNNaviView)에 전달할 안내 상태·C-ITS 콜백도 받는다(0.7.114).
        guidance.guideStateDelegate = self
        guidance.citsGuideDelegate = self
        // 경로(방향) 안내 음성은 최소 빈도로, 단속·안전운행 안내는 전부 유지한다.
        // (Rare를 안전운행에도 걸면 단속 안내 지점이 줄어들므로 방향에만 건다)
        guidance.directionFreqModeNormalWay = .rare
        // 안전운행 빈도는 .often — 원거리(.far, 약 1.1km) 반복 멘트를 줄이고
        // 중거리(550m)·안내지점(0m) 위주로만 안내한다.
        guidance.safetyFreqModeNormalWay = .often
        isGuiding = true
        // 목적지 없이 시작하는 첫 안내는 기존처럼 시작 멘트를 막지 않는다.
        ActiveRouteSafetyFilter.shared.allowEmptyKeyStartGuideOnce()
        ActiveRouteSafetyFilter.shared.setTripSessionKey("")
        tripKeyActive = nil
        tripMakingKey = nil
        isReplacingTrip = false
        replaceGuardToken += 1
        tripLastAttemptKey = nil
        tripLastAttemptAt = .distantPast
        guidanceActive = false
        currentTrip = nil
        tripVias = []
        lastObservedNaviTripSignature = ""
        suppressedNaviTripSignature = ""
        naviRoutePrompt = nil
        sdkGuide = nil
        // 목적지가 있으면 같은 목적지로 KNTrip을 만들어 경로 주행 모드로 시작한다.
        // 목적지가 없거나 출발 위치가 아직 없으면 목적지 없는 안전운행 모드로 시작한다
        // (위치가 생기면 syncTripMode가 경로 주행 모드로 다시 전환한다).
        if let destination = tripDestination, startTrip(to: destination) {
            return
        }
        startSafetyMode()
    }

    // MARK: 목적지 경로 주행(KNTrip) 모드

    /// 앱이 안내 중인 실제 목적지를 넘긴다. KNSDK가 목적지 없는 안전운행 모드 대신
    /// 같은 목적지로 만든 KNTrip 경로를 따라 단속·안전 정보를 주도록 전환한다.
    func setTripDestination(name: String, latitude: Double, longitude: Double,
                            sessionKey: String? = nil, suppressStartGuide: Bool = false) {
        let changed = tripDestination?.key != String(format: "%.5f,%.5f", latitude, longitude)
        let destination = KakaoTripDestination(name: name, latitude: latitude, longitude: longitude,
                                               address: changed ? "" : (tripDestination?.address ?? ""))
        tripDestination = destination
        // 0.7.147: 안내 세션 키. 앱이 넘긴 키(전송 그룹#정차지 단계)가 있으면 그대로 쓰고,
        // 없으면 예전처럼 목적지 좌표 키를 쓴다(새 목적지일 때만 바꾼다).
        // 0.8.4: 자동 전환 다음 정차지(suppressStartGuide)여정 시작 멘트를 무조건 생략한다.
        if let sessionKey, !sessionKey.isEmpty {
            tripSessionKey = sessionKey
            tripSuppressStartGuide = suppressStartGuide
        } else if changed || tripSessionKey.isEmpty {
            tripSessionKey = destination.key
            tripSuppressStartGuide = suppressStartGuide
        }
        if changed {
            // 새 목적지: 내비 모드에서 따로 잡은 경유지·팝업 상태는 새 목적지 기준으로 초기화한다(0.7.118).
            tripVias = []
            lastObservedNaviTripSignature = ""
            suppressedNaviTripSignature = ""
            naviRoutePrompt = nil
            if sdkGuide != nil {
                // 새 목적지: 이전 SDK 경로 안내는 버리고, 새 KNTrip이 준비될 때까지 REST 안내를 폴백으로 쓴다.
                sdkGuide = nil
            }
        }
        syncTripMode()
    }

    /// 목적지 안내가 끝나면(도착·취소·경로 없음) 안전운행 모드로 복귀한다.
    func clearTripDestination() {
        guard tripDestination != nil else { return }
        tripDestination = nil
        tripSessionKey = ""
        tripSuppressStartGuide = false
        tripVias = []
        lastObservedNaviTripSignature = ""
        suppressedNaviTripSignature = ""
        naviRoutePrompt = nil
        syncTripMode()
    }

    /// 현재 목적지(tripDestination)와 KNSDK 안내 모드를 맞춘다.
    /// - 목적지가 있으면: KNTrip을 만들어 경로 주행 모드(start(with: trip))로 전환
    /// - 목적지가 없어지면: 즉시 안전운행 모드(start(with: nil))로 복귀
    /// - makeTrip 실패·위치 없음: 안전운행 모드를 유지(경로선 필터가 안전장치로 동작)
    private func syncTripMode() {
        guard isGuiding, let guidance = KNSDK.sharedInstance()?.sharedGuidance() else { return }
        guard let destination = tripDestination else {
            tripGeneration += 1
            tripMakingKey = nil
            guard tripKeyActive != nil else { return }
            // 목적지가 없어지거나 도착·경로 취소됨 → 즉시 안전운행 모드로 복귀한다.
            tripKeyActive = nil
            tripVias = []
            lastObservedNaviTripSignature = ""
            naviRoutePrompt = nil
            currentTrip = nil
            sdkGuide = nil
            ActiveRouteSafetyFilter.shared.setTripSessionKey("")
            beginTripReplacement()
            guidance.start(with: nil, priority: .recommand, avoidOptions: 0)
            guidanceActive = true
            clearRouteGuideDisplay()
            statusText = "카카오 단속 안내 중"
            onLog?("진단: 카카오 안내 목적지 없음 → 안전운행 모드")
            return
        }
        if tripKeyActive == destination.key {
            // A → B → A before makeTrip(B) completes: keep A and invalidate the old B callback.
            if let making = tripMakingKey, making != destination.key {
                tripGeneration += 1
                tripMakingKey = nil
                tripLastAttemptKey = nil
                tripLastAttemptAt = .distantPast
            }
            return
        }
        if tripMakingKey == destination.key { return }
        // 같은 목적지로 방금 실패했으면 잠시 뒤에 다시 시도한다(매 표본 재요청 방지).
        if tripLastAttemptKey == destination.key,
           Date().timeIntervalSince(tripLastAttemptAt) < Self.tripRetryInterval { return }
        startTrip(to: destination)
    }

    /// KNTrip 경로 주행 모드 시작을 요청한다. 출발지 좌표가 없으면 false.
    @discardableResult
    private func startTrip(to destination: KakaoTripDestination) -> Bool {
        guard let sdk = KNSDK.sharedInstance(), let startKatec = currentStartKatec(sdk) else {
            return false
        }
        let goalKatec = sdk.convertWGS84ToKATEC(withLongitude: destination.longitude,
                                               latitude: destination.latitude)
        let start = KNPOI(name: "현재 위치", x: startKatec.x, y: startKatec.y)
        let goal = KNPOI(name: destination.name, x: goalKatec.x, y: goalKatec.y,
                         address: destination.address)
        // 앱이 알고 있는 경유지(내비 모드에서 추가한 경유지 포함)도 함께 넘긴다(0.7.118).
        let vias = tripVias
        let viaPOIs: [KNPOI] = vias.map { via in
            let pos = sdk.convertWGS84ToKATEC(withLongitude: via.longitude, latitude: via.latitude)
            return KNPOI(name: via.name, x: pos.x, y: pos.y, address: via.address)
        }
        tripGeneration += 1
        let generation = tripGeneration
        tripMakingKey = destination.key
        tripLastAttemptKey = destination.key
        tripLastAttemptAt = Date()
        naviRoutePrompt = nil
        // 새 여정을 준비하는 동안은 이전 SDK 안내(이전 목적지·이전 경로)를 버리고 REST 안내를 폴백으로 쓴다.
        if sdkGuide != nil { sdkGuide = nil }
        statusText = "카카오 경로 안내 준비 중..."
        onLog?("진단: 카카오 경로 여정 생성 요청 · \(destination.name) (\(destination.key))\(vias.isEmpty ? "" : " · 경유지 \(vias.count)곳")")
        sdk.makeTrip(withStart: start, goal: goal, vias: viaPOIs.isEmpty ? nil : viaPOIs) { [weak self] error, trip in
            Task { @MainActor in
                guard let self, generation == self.tripGeneration,
                      self.tripDestination?.key == destination.key else { return }
                self.tripMakingKey = nil
                if let error {
                    self.onLog?("진단: 카카오 경로 여정 생성 실패(\(error.code)) · 안전운행 모드 유지")
                    self.revertToSafetyModeIfNeeded()
                    return
                }
                guard let trip, let guidance = KNSDK.sharedInstance()?.sharedGuidance() else {
                    self.revertToSafetyModeIfNeeded()
                    return
                }
                // 경로 산정도 전기차 기준으로 맞춘다: 1종 소형차 · 전기(Electric) · 하이패스 사용(0.7.115).
                // (KNSDKDef.h: KNCarType_1 = 0, KNCarFuel_Electric = 4)
                if let carType = KNCarType(rawValue: 0), let fuel = KNCarFuel(rawValue: 4) {
                    trip.routeConfig = KNRouteConfiguration(carType: carType, fuel: fuel, useHipass: true)
                }
                // 내비 모드(KNNaviView)가 쓰는 현재 여정. 내비 뷰는 이 값이 바뀌면 새 여정으로 다시 만든다.
                self.currentTrip = trip
                self.tripKeyActive = destination.key
                self.lastObservedNaviTripSignature = Self.tripSignature(goal: destination, vias: vias)
                // 이번 여정의 안내 세션 키를 음성 필터에 먼저 넘긴다(안내 시작 멘트 중복 방지, 0.7.147).
                ActiveRouteSafetyFilter.shared.setTripSessionKey(
                    self.announcementKey(for: destination, vias: vias),
                    suppressStartGuide: self.tripSuppressStartGuide)
                self.beginTripReplacement()
                guidance.start(with: trip, priority: .recommand, avoidOptions: 0)
                self.guidanceActive = true
                self.statusText = "카카오 경로 안내 중 · \(destination.name)"
                self.onLog?("진단: 카카오 경로 주행 모드 시작 · \(destination.name)\(vias.isEmpty ? "" : " · 경유지 \(vias.count)곳")")
            }
        }
        return true
    }

    /// 안내가 아직 시작 전이거나 옛 목적지 경로가 돌고 있을 때 안전운행 모드로 돌려놓는다.
    private func revertToSafetyModeIfNeeded() {
        guard isGuiding else { return }
        guard tripKeyActive != nil || !guidanceActive else { return }
        startSafetyMode()
    }

    /// 목적지 없는 안전운행 모드로 안내를 시작한다(start(with: nil)).
    private func startSafetyMode() {
        guard let guidance = KNSDK.sharedInstance()?.sharedGuidance() else { return }
        tripGeneration += 1
        tripMakingKey = nil
        tripKeyActive = nil
        tripVias = []
        lastObservedNaviTripSignature = ""
        suppressedNaviTripSignature = ""
        naviRoutePrompt = nil
        currentTrip = nil
        sdkGuide = nil
        clearRouteGuideDisplay()
        ActiveRouteSafetyFilter.shared.setTripSessionKey("")
        beginTripReplacement()
        guidance.start(with: nil, priority: .recommand, avoidOptions: 0)
        guidanceActive = true
        statusText = "카카오 단속 안내 중"
    }

    /// KNTrip 출발지 KATEC 좌표. 폰 GPS 최신 위치를 우선하고, 없으면 KNSDK 최근 GPS를 쓴다.
    private func currentStartKatec(_ sdk: KNSDK) -> IntPoint? {
        if let here = ActiveRouteSafetyFilter.shared.snapshot().currentLatLon {
            return sdk.convertWGS84ToKATEC(withLongitude: here.lon, latitude: here.lat)
        }
        let recent = sdk.sharedGpsManager().recentGpsData
        if recent.valid {
            return IntPoint(x: Int32(recent.pos.x.rounded()), y: Int32(recent.pos.y.rounded()))
        }
        return nil
    }

    // MARK: 내비 모드 경로 변경 감지·동기화 (0.7.118)

    /// KNPOI(KATEC)를 앱이 쓰는 목적지(WGS84)로 바꾼다.
    private func tripPlace(from poi: KNPOI) -> KakaoTripDestination? {
        guard let sdk = KNSDK.sharedInstance() else { return nil }
        let wgs = KNConvertKATECToWGS84(sdk, poi.pos.x, poi.pos.y)
        let name = poi.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = poi.address.trimmingCharacters(in: .whitespacesAndNewlines)
        return KakaoTripDestination(name: name.isEmpty ? address : name,
                                    latitude: wgs.y, longitude: wgs.x,
                                    address: address)
    }

    /// 목표·경유지 좌표로 만든 여정 서명(같은 변경을 두 번 물어보지 않기 위함).
    private static func tripSignature(goal: KakaoTripDestination,
                                      vias: [KakaoTripDestination]) -> String {
        let g = String(format: "%.4f,%.4f", goal.latitude, goal.longitude)
        let v = vias.map { String(format: "%.4f,%.4f", $0.latitude, $0.longitude) }.joined(separator: ";")
        return "\(g)|\(v)"
    }

    /// 같은 장소인지 좌표 근접(+이름)으로 본다. WGS84↔KATEC 반올림(1m 내외)을 감안해
    /// 아주 가까우면 좌표만으로, 조금 멀면 이름이 같을 때만 같은 곳으로 본다.
    private static func sameTripPlace(_ a: KakaoTripDestination, _ b: KakaoTripDestination) -> Bool {
        let meters = GeoMath.distanceM(lat1: a.latitude, lon1: a.longitude,
                                       lat2: b.latitude, lon2: b.longitude)
        if meters <= 6 { return true }
        guard meters <= 80 else { return false }
        let na = normalizedTripName(a.name)
        let nb = normalizedTripName(b.name)
        guard !na.isEmpty, !nb.isEmpty else { return false }
        return na == nb || na.contains(nb) || nb.contains(na)
    }

    private static func normalizedTripName(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace && !"()[]{}·.,-/\\'".contains($0) }
    }

    /// 지금 KNSDK가 들고 있는 여정(목표·경유지)이 앱이 요청한 목적지 상태와 같은지.
    private func isExpectedTrip(goal: KakaoTripDestination, vias: [KakaoTripDestination]) -> Bool {
        guard let expectedGoal = tripDestination,
              Self.sameTripPlace(goal, expectedGoal) else { return false }
        var remaining = tripVias
        guard remaining.count == vias.count else { return false }
        for via in vias {
            guard let index = remaining.firstIndex(where: { Self.sameTripPlace(via, $0) }) else { return false }
            remaining.remove(at: index)
        }
        // 순서가 달라도 같은 경유지 집합이면 SDK가 잡은 순서를 그대로 받아들인다.
        if tripVias != vias { tripVias = vias }
        return true
    }

    /// 경로 콜백(guidanceRouteChanged·didUpdateRoutes·guidanceGuideStarted) 때마다
    /// `guidance.trip`의 목적지·경유지를 앱이 알고 있는 상태와 대조한다.
    /// - 앱이 직접 시작한 여정이면 아무것도 하지 않는다(중복 팝업 없음).
    /// - KNNaviView 내부 동작(전기차 충전기 버튼·내비 메뉴·경유지 추가 등)으로 목표나 경유지가
    ///   새로 바뀐 경우에만 팝업 요청을 띄운다.
    private func inspectNaviTripChange() {
        guard isGuiding, tripMakingKey == nil else { return }
        guard let guidance = KNSDK.sharedInstance()?.sharedGuidance(), let trip = guidance.trip else { return }
        guard let goal = tripPlace(from: trip.goal) else { return }
        let vias = (trip.vias ?? []).compactMap { tripPlace(from: $0) }
        let signature = Self.tripSignature(goal: goal, vias: vias)

        // 1) 앱이 시작한 여정과 같으면 팝업 없음. (같은 여정 객체로 TBT 발행이 이어진다)
        if isExpectedTrip(goal: goal, vias: vias) {
            lastObservedNaviTripSignature = signature
            suppressedNaviTripSignature = ""
            if currentTrip !== trip { currentTrip = trip }
            if let pending = naviRoutePrompt, pending.tripSignature == signature {
                naviRoutePrompt = nil
            }
            return
        }
        // 2) 팝업에서 취소한 변경이 아직 SDK에 남아 있으면 다시 묻지 않는다(0.7.121).
        if suppressedNaviTripSignature == signature {
            return
        }
        // 3) 이미 확인·처리한 변경이면 같은 팝업을 되풀이하지 않는다.
        if lastObservedNaviTripSignature == signature {
            if currentTrip !== trip { currentTrip = trip }
            return
        }
        lastObservedNaviTripSignature = signature
        // SDK가 바꾼 여정으로 TBT·남은 거리(sdkGuide)가 이어지도록 현재 여정을 맞춰 둔다.
        if currentTrip !== trip { currentTrip = trip }

        let expectedGoal = tripDestination
        let expectedVias = tripVias
        let goalChanged = expectedGoal.map { !Self.sameTripPlace(goal, $0) } ?? true
        let addedVias = vias.filter { via in
            !expectedVias.contains(where: { Self.sameTripPlace(via, $0) })
        }
        if goalChanged {
            // 목적지 자체가 새로 잡혔다 → 기본을 '새 목적지로 변경'으로 물는다.
            naviRoutePrompt = NaviPlacePrompt(place: goal.place, suggestedRole: .destination,
                                              currentGoal: expectedGoal?.place, kind: .place,
                                              source: .sdkRouteChange, tripSignature: signature)
            onLog?("진단: 내비 뷰가 목적지 변경 감지 · \(goal.name)")
        } else if let via = addedVias.last {
            // 목표는 그대로, 경유지가 새로 추가됐다 → 기본을 '경유지로 추가'로 물는다.
            naviRoutePrompt = NaviPlacePrompt(place: via.place, suggestedRole: .waypoint,
                                              currentGoal: expectedGoal?.place, kind: .place,
                                              source: .sdkRouteChange, tripSignature: signature)
            onLog?("진단: 내비 뷰가 경유지 추가 감지 · \(via.name)")
        } else {
            // 경유지 삭제 등 장소 추가가 아닌 변경은 앱이 아는 경유지 목록만 조용히 맞춘다.
            tripVias = vias
            onLog?("진단: 내비 경로 변경(경유지 삭제 등) · \(goal.name) · 경유지 \(vias.count)곳")
        }
    }

    /// 내비 모드 좌하단 검색 버튼(0.7.145)·지도 롱터치로 고른 장소를 묻는 팝업을 띄운다(0.7.118).
    func presentNaviPlacePrompt(place: DestinationPlace, suggestedRole: NaviPlaceRole,
                                kind: StopKind = .place) {
        let currentGoal = tripDestination?.place
        naviRoutePrompt = NaviPlacePrompt(place: place, suggestedRole: suggestedRole,
                                          currentGoal: currentGoal, kind: kind,
                                          source: .manualSearch, tripSignature: nil)
    }

    /// 열린 팝업을 닫는다(선택 완료·취소).
    func finishNaviPrompt() {
        if naviRoutePrompt != nil { naviRoutePrompt = nil }
    }

    /// 내비 모드 팝업에서 취소했을 때(0.7.121) 팝업을 닫고 SDK 경로를 변경 전 앱 상태로 되돌린다.
    /// - 기존 앱 목적지가 있었으면 그 목적지·경유지로 KNTrip을 다시 맞춘다.
    /// - 없었으면(안전운행 모드에서 눌렀던 경우) 안전운행 모드로 돌아간다.
    /// - 취소 직후 SDK가 아직 변경된 여정을 들고 있어도 같은 팝업이 다시 뜨지 않게 그 서명을 무시한다.
    func cancelNaviRouteChange() {
        guard let prompt = naviRoutePrompt, prompt.source == .sdkRouteChange else {
            finishNaviPrompt()
            return
        }
        naviRoutePrompt = nil
        if let goal = tripDestination {
            syncNaviTrip(goal: goal.place, vias: tripVias.map(\.place), reason: "내비 경로 변경 취소")
        } else {
            startSafetyMode()
        }
        if let signature = prompt.tripSignature {
            suppressedNaviTripSignature = signature
        }
        onLog?("진단: 내비 경로 변경 취소 · \(prompt.place.name)")
    }

    /// 앱 목적지 상태(최종 목적지·경유지)를 KNSDK KNTrip과 일치시킨다(0.7.118).
    /// - KNNaviView가 이미 같은 목표·경유지로 안내 중이면 그대로 두고 앱 기대값만 맞춘다.
    /// - 사용자가 SDK와 다르게 고른 경우(목적지↔경유지 전환 등) 새 KNTrip을 만들어
    ///   guidance.start(with:)로 갈아 끼운다(KNNaviView는 currentTrip 변경으로 새 여정에 다시 붙는다).
    func syncNaviTrip(goal: DestinationPlace, vias: [DestinationPlace], reason: String,
                      sessionKey: String? = nil) {
        let goalDest = KakaoTripDestination(name: goal.name, latitude: goal.latitude,
                                            longitude: goal.longitude, address: goal.address)
        let viaDests = vias.map {
            KakaoTripDestination(name: $0.name, latitude: $0.latitude,
                                 longitude: $0.longitude, address: $0.address)
        }
        if let sessionKey, !sessionKey.isEmpty { tripSessionKey = sessionKey }
        tripVias = viaDests
        tripDestination = goalDest
        lastObservedNaviTripSignature = Self.tripSignature(goal: goalDest, vias: viaDests)
        guard isGuiding, let sdk = KNSDK.sharedInstance(),
              let guidance = KNSDK.sharedInstance()?.sharedGuidance() else { return }

        // 지금 SDK가 들고 있는 여정이 원하는 목표·경유지와 같으면 다시 만들지 않는다.
        if let current = guidance.trip {
            let curGoal = tripPlace(from: current.goal)
            let curVias = (current.vias ?? []).compactMap { tripPlace(from: $0) }
            let goalMatches = curGoal.map { Self.sameTripPlace($0, goalDest) } ?? false
            var viaMatches = curVias.count == viaDests.count
            if viaMatches {
                var remaining = viaDests
                for via in curVias {
                    guard let index = remaining.firstIndex(where: { Self.sameTripPlace(via, $0) }) else {
                        viaMatches = false; break
                    }
                    remaining.remove(at: index)
                }
            }
            if goalMatches, viaMatches {
                tripDestination = goalDest
                // 실제 SDK 경유지 순서를 그대로 인정한다.
                tripVias = curVias
                lastObservedNaviTripSignature = Self.tripSignature(goal: goalDest, vias: curVias)
                tripKeyActive = goalDest.key
                guidanceActive = true
                if currentTrip !== current { currentTrip = current }
                onLog?("진단: 내비 경로 유지 · \(reason) · \(goal.name)\(viaDests.isEmpty ? "" : " · 경유지 \(viaDests.count)곳")")
                return
            }
        }

        guard let startKatec = currentStartKatec(sdk) else {
            onLog?("진단: 내비 경로 동기화 보류(출발 위치 없음) · \(goal.name)")
            return
        }
        let start = KNPOI(name: "현재 위치", x: startKatec.x, y: startKatec.y)
        let goalKatec = sdk.convertWGS84ToKATEC(withLongitude: goalDest.longitude,
                                               latitude: goalDest.latitude)
        let goalPOI = KNPOI(name: goalDest.name, x: goalKatec.x, y: goalKatec.y,
                            address: goalDest.address)
        let viaPOIs: [KNPOI] = viaDests.map { via in
            let pos = sdk.convertWGS84ToKATEC(withLongitude: via.longitude, latitude: via.latitude)
            return KNPOI(name: via.name, x: pos.x, y: pos.y, address: via.address)
        }
        tripGeneration += 1
        let generation = tripGeneration
        tripMakingKey = goalDest.key
        tripLastAttemptKey = goalDest.key
        tripLastAttemptAt = Date()
        sdkGuide = nil
        statusText = "카카오 경로 안내 준비 중..."
        onLog?("진단: 내비 목적지 동기화 요청 · \(reason) · \(goalDest.name)\(viaPOIs.isEmpty ? "" : " · 경유지 \(viaDests.count)곳")")
        sdk.makeTrip(withStart: start, goal: goalPOI, vias: viaPOIs.isEmpty ? nil : viaPOIs) { [weak self] error, trip in
            Task { @MainActor in
                guard let self, generation == self.tripGeneration else { return }
                self.tripMakingKey = nil
                if let error {
                    self.onLog?("진단: 내비 목적지 여정 생성 실패(\(error.code)) · \(goalDest.name)")
                    return
                }
                guard let trip, let guidance = KNSDK.sharedInstance()?.sharedGuidance() else { return }
                if let carType = KNCarType(rawValue: 0), let fuel = KNCarFuel(rawValue: 4) {
                    trip.routeConfig = KNRouteConfiguration(carType: carType, fuel: fuel, useHipass: true)
                }
                self.currentTrip = trip
                self.tripKeyActive = goalDest.key
                self.guidanceActive = true
                self.lastObservedNaviTripSignature = Self.tripSignature(goal: goalDest, vias: viaDests)
                ActiveRouteSafetyFilter.shared.setTripSessionKey(
                    self.announcementKey(for: goalDest, vias: viaDests))
                self.beginTripReplacement()
                guidance.start(with: trip, priority: .recommand, avoidOptions: 0)
                self.statusText = "카카오 경로 안내 중 · \(goalDest.name)"
                self.onLog?("진단: 내비 경로 재설정 완료 · \(reason) · \(goalDest.name)\(viaDests.isEmpty ? "" : " · 경유지 \(viaDests.count)곳")")
            }
        }
    }

    // MARK: 내비 모드(KNNaviView) 연동 (0.7.114)

    /// 내비 모드 화면(KNNaviView)을 델리게이트 콜백에 연결하고, 지금까지의 안내 상태를 한 번 밀어 넣는다.
    /// 내비 모드는 안내가 이미 시작된 뒤에 열리므로 시작·경로·위치·안전·C-ITS 정보를 바로 채워 준다.
    func attachNaviView(_ view: KNNaviView) {
        naviViewBox.view = view
        setNaviModeActive(true)
        guard isGuiding, let guidance = KNSDK.sharedInstance()?.sharedGuidance() else { return }
        view.guidanceGuideStarted(guidance)
        if let routes = guidance.routesOnGuide {
            view.guidance(guidance, didUpdate: routes, multiRouteInfo: guidance.multiRouteInfo)
        }
        if let location = guidance.locationGuide {
            view.guidance(guidance, didUpdate: location)
        }
        if let route = guidance.routeGuide {
            view.guidance(guidance, didUpdateRouteGuide: route)
        }
        if let safety = guidance.safetyGuide {
            view.guidance(guidance, didUpdateSafetyGuide: safety)
        }
        if let safeties = guidance.aroundSafeties {
            view.guidance(guidance, didUpdateAroundSafeties: safeties)
        }
        if let cits = guidance.citsGuide {
            view.guidance(guidance, didUpdateCitsGuide: cits)
        }
    }

    /// 내비 모드 화면이 닫히면 델리게이트 전달을 멈춘다.
    func detachNaviView(_ view: KNNaviView) {
        if naviViewBox.view === view {
            naviViewBox.view = nil
            setNaviModeActive(false)
        }
    }

    /// 내비 모드(KNNaviView) 연결 상태를 음성 필터와 맞춘다(0.7.120).
    private func setNaviModeActive(_ active: Bool) {
        guard isNaviModeActive != active else { return }
        isNaviModeActive = active
        ActiveRouteSafetyFilter.shared.setNaviModeActive(active)
        if active {
            if isGuiding { updateAlert(resync: .sdk) }
        } else if !isVehicleConnected {
            clearAlertForDisconnect()
        }
    }

    /// 델리게이트 콜백을 지금 떠 있는 KNNaviView에도 그대로 전달한다.
    /// KNSDK는 모든 콜백을 메인스레드로 보내므로 assumeIsolated로 메인 액터에 올라 호출하고,
    /// 혹시 다른 스레드에서 오면 메인 큐로 넘긴다.
    nonisolated private func forwardToNaviView(_ body: @MainActor @escaping (KNNaviView) -> Void) {
        guard let view = naviViewBox.view else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated { body(view) }
        } else {
            Task { @MainActor in body(view) }
        }
    }

    // MARK: KNGuidance_GuideStateDelegate

    nonisolated func guidanceGuideStarted(_ aGuidance: KNGuidance) {
        forwardToNaviView { $0.guidanceGuideStarted(aGuidance) }
        // 새 여정이 시작되면 앱 목적지와 다른지 보고, 내비 뷰 내부 변경이면 팝업을 띄운다(0.7.118).
        Task { @MainActor in
            self.resetEndGuideFallback()
            self.resetTollRoute()
            self.inspectNaviTripChange()
            self.publishSdkGuide()
        }
    }

    nonisolated func guidanceCheckingRouteChange(_ aGuidance: KNGuidance) {
        forwardToNaviView { $0.guidanceCheckingRouteChange(aGuidance) }
    }

    nonisolated func guidanceOut(ofRoute aGuidance: KNGuidance) {
        forwardToNaviView { $0.guidanceOut(ofRoute: aGuidance) }
        Task { @MainActor in
            guard aGuidance.trip === self.currentTrip else { return }
            self.resetTollRoute(suspended: true)
        }
    }

    nonisolated func guidanceRouteUnchanged(_ aGuidance: KNGuidance) {
        forwardToNaviView { $0.guidanceRouteUnchanged(aGuidance) }
        Task { @MainActor in
            guard aGuidance.trip === self.currentTrip else { return }
            if self.tollRouteSuspended { self.resetTollRoute() }
            self.publishSdkGuide()
        }
    }

    nonisolated func guidance(_ aGuidance: KNGuidance, routeUnchangedWithError aError: KNError) {
        forwardToNaviView { $0.guidance(aGuidance, routeUnchangedWithError: aError) }
    }

    nonisolated func guidanceRouteChanged(_ aGuidance: KNGuidance, from aFromRoute: KNRoute,
                                          from aFromLocation: KNLocation, to aToRoute: KNRoute,
                                          to aToLocation: KNLocation, reason aChangeReason: KNGuideRouteChangeReason) {
        // KNNaviView의 경로 변경 UI 갱신 핸들러는 guidance 하나만 받는다.
        forwardToNaviView { $0.guidanceRouteChanged(aGuidance) }
        // 재탐색·대안경로 선택 등으로 경로가 바뀌면 TBT·남은 거리·도착 시간도 새 경로로 다시 뽑는다(0.7.117).
        // 내비 뷰 내부 동작(충전기 버튼·경유지 추가 등)으로 목적지·경유지가 바뀌었는지도 본다(0.7.118).
        Task { @MainActor in
            // 동일 객체 내용 갱신도 경로 변경 콜백에서는 새 요금소로 다시 읽는다.
            self.resetTollRoute()
            self.inspectNaviTripChange()
            self.publishSdkGuide()
        }
    }

    nonisolated func guidanceGuideEnded(_ aGuidance: KNGuidance) {
        // 안내 종료 시 KNNaviView에는 주행 결과 창을 띄우게 한다(앱 안내 종료는 naviViewGuideEnded에서).
        forwardToNaviView { $0.guidanceGuideEnded(aGuidance, isShowDriveResultDialog: true) }
        let endedTrip = aGuidance.trip
        Task { @MainActor in self.handleGuidanceEnded(endedTrip: endedTrip) }
    }

    /// KNGuidance.guidanceGuideEnded 처리(0.7.123).
    /// 내비 모드(KNNaviView)에서 목적지 도착·안내 종료(X)로 SDK 경로 안내가 끝나면,
    /// 계기판이 REST 폴백으로 옛 목적지를 계속 띄우지 않도록 SDK 경로 안내 상태를 모두 비우고
    /// Dashboard에도 알려 계기판·잠금화면·PiP 안내를 함께 끝낸다.
    /// 단, 앱이 목적지를 갈아끼우는 중(tripMakingKey·isReplacingTrip)에 SDK가 보낸 종료 콜백은
    /// 외부 종료가 아니라 이전 안내 정리이므로 무시한다.
    private func handleGuidanceEnded(endedTrip: KNTrip?) {
        guard isGuiding, tripMakingKey == nil, !isReplacingTrip else { return }
        // 지금 앱이 안내 중인 여정이거나 SDK가 여정을 비운 종료만 외부 종료로 본다.
        // Never clear the new guide when a late callback belongs to a replaced journey.
        guard endedTrip == nil || endedTrip === currentTrip else { return }
        if sdkGuide != nil { sdkGuide = nil }
        // 0.8.7: 외부 종료면 1.5초 뒤 SDK 종료 멘트가 없었을 때 앱이 대신 "안내를 종료합니다"를 낸다.
        scheduleEndGuideFallback(endedAt: Date())
        tripGeneration += 1
        tripDestination = nil
        currentTrip = nil
        tripKeyActive = nil
        tripVias = []
        sdkGuide = nil
        clearRouteGuideDisplay()
        lastObservedNaviTripSignature = ""
        naviRoutePrompt = nil
        suppressedNaviTripSignature = ""
        onLog?("진단: 카카오내비 안내 종료 감지 · 안내 상태 정리")
        onSdkGuideEnded?()
    }

    /// 0.8.7: 카카오내비 안내가 외부 요인(도착·종료)으로 끝났을 때, 1.5초 안에 SDK가
    /// "안내를 종료합니다" 종료 멘트를 내지 않았으면 앱이 대신 1회 재생한다.
    /// 같은 종료 이벤트에서는 한 번만 예약하고, 그 사이 새 경로가 시작되면 재생하지 않는다.
    private func scheduleEndGuideFallback(endedAt: Date) {
        guard !endGuideFallbackHandled else { return }
        endGuideFallbackHandled = true
        endGuideFallbackToken += 1
        let token = endGuideFallbackToken
        // 종료 멘트 설정이 꺼져 있으면 fallback도 내지 않는다.
        guard DriveSettings.voiceStartEnd else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.endGuideFallbackDelayNanos)
            guard let self, self.endGuideFallbackToken == token else { return }
            // 그 사이 새 경로가 시작됐으면 이전 종료 멘트를 내지 않는다.
            guard self.tripDestination == nil, self.tripMakingKey == nil, !self.isReplacingTrip else { return }
            // 이 종료 무렵(3초 전부터) SDK가 종료 멘트를 이미 냈으면 앱이 겹쳐 내지 않는다.
            if ActiveRouteSafetyFilter.shared.hasRecentEndGuide(since: endedAt,
                                                               windowSeconds: Self.endGuideRecentWindowSeconds) {
                self.onLog?("진단: 안내 종료 멘트 생략(SDK 재생 확인)")
                return
            }
            // 대기하는 동안 설정을 꺼도 내지 않는다.
            guard DriveSettings.voiceStartEnd else { return }
            self.onLog?("진단: 안내 종료 멘트 재생(앱 fallback)")
            AlertSound.shared.speakOnce("안내를 종료합니다", volume: DriveSettings.voiceVolume)
        }
    }

    nonisolated func guidance(_ aGuidance: KNGuidance, didUpdate aRoutes: [KNRoute],
                              multiRouteInfo aMultiRouteInfo: KNMultiRouteInfo?) {
        forwardToNaviView {
            $0.guidance(aGuidance, didUpdate: aRoutes, multiRouteInfo: aMultiRouteInfo)
        }
        // 새 경로 수신(최초 경로·재탐색) 뒤 주요 회전 목록·거리를 다시 뽑는다(0.7.117).
        // 내비 뷰 내부 동작으로 목적지·경유지가 바뀌었는지도 본다(0.7.118).
        Task { @MainActor in
            // 대안경로 갱신만으로 지금 주경로의 통과 기록을 지우지 않는다.
            self.inspectNaviTripChange()
            self.publishSdkGuide()
        }
    }

    nonisolated func guidance(_ aGuidance: KNGuidance, didUpdateIndoorRoute aRoute: KNRoute?) {
        forwardToNaviView { $0.guidance(aGuidance, didUpdateIndoorRoute: aRoute) }
    }

    // MARK: KNGuidance_CitsGuideDelegate

    nonisolated func guidance(_ aGuidance: KNGuidance, didUpdateCitsGuide aCitsGuide: KNGuide_Cits) {
        forwardToNaviView { $0.guidance(aGuidance, didUpdateCitsGuide: aCitsGuide) }
    }

    // MARK: KNGuidance_LocationGuideDelegate

    nonisolated func guidance(_ aGuidance: KNGuidance, didUpdate aLocationGuide: KNGuide_Location) {
        // 내비 모드(KNNaviView)에도 위치 갱신을 그대로 전달한다.
        forwardToNaviView { $0.guidance(aGuidance, didUpdate: aLocationGuide) }
        let pos = aLocationGuide.gpsMatched.pos
        let roadType = aLocationGuide.location?.roadType
            ?? aLocationGuide.locationForPrimaryRoute?.roadType
        let confirmedRoadName = aLocationGuide.location?.roadName
        let roadName = confirmedRoadName ?? aLocationGuide.locationForPrimaryRoute?.roadName
        let receivedAt = Date()
        // 배경 스레드 음성 필터가 쓰는 현위치 KATEC 기준점을 받는 즉시 맞춘다.
        ActiveRouteSafetyFilter.shared.updateLastKatec(x: pos.x, y: pos.y)
        Task { @MainActor in
            let previous = self.lastKatec
            self.lastKatec = (pos.x, pos.y)
            self.lastLocationAt = Date()
            // 구간단속 중이면 이동 거리만큼 남은 거리를 바로 줄인다.
            if let previous {
                self.advanceSectionProgress(from: previous, to: (pos.x, pos.y))
            }
            if let roadType { self.currentRoadType = roadType }
            self.currentRoadName = roadName
            self.handoffRoadMatch = confirmedRoadName.map { (name: $0, x: Double(pos.x), y: Double(pos.y), receivedAt: receivedAt) }
            self.refreshRoadSnapshot()
            // 위치가 갱신될 때마다 단속 배지·남은 거리를 바로 다시 계산하고
            // 5Hz 보간 기준을 실제 위치 기준으로 다시 맞춘다.
            self.updateAlert(resync: .position)
            // 카카오내비 SDK 경로 안내 중이면 회전까지의 거리·남은 거리·도착 시간도 바로 갱신한다(0.7.117).
            self.publishSdkGuide()
        }
    }

    /// Require current map-matched road label and a match near the raw phone
    /// fix. Independent raw forward progress is checked by the route policy.
    func handoffRoadEvidence(_ name: String, lat: Double, lon: Double, gpsTimestamp: Date, now: Date)
        -> (matched: Bool, receiptOffset: Double?, receiptAge: Double?, distance: Double?) {
        guard isGuiding, currentTrip != nil, let match = handoffRoadMatch else {
            return (false, nil, nil, nil)
        }
        // This is receipt wall time, NOT SDK GPS acquisition time.
        let age = now.timeIntervalSince(match.receivedAt)
        let offset = match.receivedAt.timeIntervalSince(gpsTimestamp)
        guard !name.isEmpty, match.name == name, age >= 0, age <= 2.5,
              match.x.isFinite, match.y.isFinite,
              abs(match.x) < Double(Int32.max), abs(match.y) < Double(Int32.max),
              let sdk = KNSDK.sharedInstance() else { return (false, offset, age, nil) }
        let wgs = KNConvertKATECToWGS84(sdk, Int32(match.x.rounded()), Int32(match.y.rounded()))
        let dy = (Double(wgs.y) - lat) * 111_320
        let dx = (Double(wgs.x) - lon) * 111_320 * cos(lat * .pi / 180)
        let distance = hypot(dx, dy)
        return (distance.isFinite && distance <= 25, offset, age, distance.isFinite ? distance : nil)
    }

    // MARK: KNGuidance_RouteGuideDelegate

    /// KNTrip 경로 주행 모드에서 경로 안내 정보가 갱신될 때 호출된다.
    /// 경로 이탈 자동 재탐색(useAutoReroute 기본 켜짐)은 KNSDK가 내부적으로 처리한다.
    /// 화면 TBT·네비 모드는 기존 RouteGuideService가 맡고, 음성은 shouldPlayVoiceGuide 규칙을 따른다.
    /// 여기서는 정션뷰(교차로 확대 이미지)와 차선 안내(laneInfos)만 발행한다.
    nonisolated func guidance(_ aGuidance: KNGuidance, didUpdateRouteGuide aRouteGuide: KNGuide_Route) {
        // 내비 모드(KNNaviView)에도 경로 안내 갱신을 그대로 전달한다.
        forwardToNaviView { $0.guidance(aGuidance, didUpdateRouteGuide: aRouteGuide) }
        // aRouteGuide의 세부 항목 중 바뀐 것만 새 객체로 오고, 안 바뀐 항목은 이전과 같은 객체로 온다.
        let image = aRouteGuide.imgDirection?.directionImg
        let lanes: [RouteLaneInfo] = (aRouteGuide.lane?.laneInfos ?? []).map { info in
            RouteLaneInfo(turnType: Int(info.turnType),
                          highlightType: Int(info.highlightType),
                          suggest: Int(info.suggest),
                          pocketType: Int(info.pocketType),
                          busType: Int(info.busType),
                          facilityType: Int(info.facilityType),
                          colorType: Int(info.colorType))
        }
        Task { @MainActor in
            // UIImage는 내용 비교가 불가능해 참조 동일성으로만 중복 발행을 거른다.
            if self.junctionImage !== image { self.junctionImage = image }
            if self.laneInfos != lanes { self.laneInfos = lanes }
            // 현재·다음 회전(curDirection·nextDirection)이 바뀌면 TBT·경로 상세도 다시 뽑는다(0.7.117).
            self.publishSdkGuide()
        }
    }

    /// 정션뷰·차선 안내 표시를 비운다(안내 중지·안전운행 모드 복귀 시).
    private func clearRouteGuideDisplay() {
        handoffRoadMatch = nil
        if junctionImage != nil { junctionImage = nil }
        if !laneInfos.isEmpty { laneInfos = [] }
        resetTollRoute()
    }

    // MARK: 카카오내비 SDK 실시간 경로 안내 발행 (0.7.117)

    /// 새 여정/재탐색/이탈 때 이전 경로의 요금소를 즉시 지운다.
    private func resetTollRoute(suspended: Bool = false) {
        if let last = tollLastObservedAt { tollEarliestObservation = last }
        tollRoute = nil
        tollRouteTrip = nil
        tollRouteGeneration += 1
        tollGateCache = []
        tollCatalogueAvailable = false
        tollCatalogueAttemptAt = .distantPast
        tollCatalogueAttempts = 0
        tollTracker = LiveTollSupport()
        tollRouteSuspended = suspended
        tollLastObservedAt = nil
        tollExpiryTask?.cancel()
        tollExpiryTask = nil
        clearTollEstimate()
    }

    private func clearTollEstimate() {
        guard var current = sdkGuide,
              !current.tollGates.isEmpty || current.nextTollGate != nil || current.expectedTollWon != nil else { return }
        current.tollGates = []
        current.nextTollGate = nil
        current.expectedTollWon = nil
        sdkGuide = current
    }

    /// GPS가 끊겨 콜백 자체가 안 와도 옛 요금을 계속 보여 주지 않는다.
    /// 경로당 최대 하나의 가벼운 만료 작업만 쓰며 위치 조회는 하지 않는다.
    private func ensureTollExpiryTask() {
        guard tollExpiryTask == nil else { return }
        let generation = tollRouteGeneration
        tollExpiryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, self.tollRouteGeneration == generation else { return }
                guard let stamp = self.tollLastObservedAt,
                      LiveTollSupport.isFresh(stamp, now: Date()) else {
                    self.tollTracker.resetObservation()
                    self.clearTollEstimate()
                    self.tollExpiryTask = nil
                    return
                }
            }
        }
    }

    /// KNRoute.highwayRGList() → KNHighwayRG_TG.tollFare. KNSDK 1.12.22의
    /// 공식 헤더가 정의하는 현재 주경로의 위치와 통행료를 그대로 읽는다.
    private func liveTollEstimate(guidance: KNGuidance, trip: KNTrip,
                                  locationGuide: KNGuide_Location?, route: KNRoute?) -> (LiveTollSupport.Snapshot, Int?) {
        let empty = (LiveTollSupport.Snapshot(), Optional<Int>.none)
        guard !tollRouteSuspended, guidance.guideState.rawValue == 1,
              let route, let locationGuide, locationGuide.gpsOrigin.valid,
              !locationGuide.isSimulationJump else {
            tollTracker.resetObservation()
            return empty
        }
        // 서로 다른 KNRoute에서 만들어진 KNLocation끼리의 거리 연산은 부정확하다.
        // 명시적 주경로 위치가 있으면 그것만 사용하고, 경로가 하나일 때만 location을 쓴다.
        guard let here = locationGuide.locationForPrimaryRoute
                ?? ((guidance.routesOnGuide?.count == 1) ? locationGuide.location : nil) else {
            tollTracker.resetObservation()
            return empty
        }
        let now = Date()
        guard let observedAt = locationGuide.gpsOrigin.timestamp,
              LiveTollSupport.isFresh(observedAt, now: now) else {
            tollTracker.resetObservation()
            return empty
        }
        let rawPos = locationGuide.gpsOrigin.pos
        let dx = Double(rawPos.x) - Double(here.pos.x), dy = Double(rawPos.y) - Double(here.pos.y)
        // 요금소 거리 자체는 직선 거리가 아니다. 이 검사만 GPS가 SDK 주경로와
        // 너무 벌어진 때(이탈/잘못 매칭)를 숨기는 보조 가드로 사용한다.
        guard dx.isFinite, dy.isFinite, dx * dx + dy * dy <= 80 * 80 else {
            tollTracker.resetObservation()
            return empty
        }
        if tollRoute !== route || tollRouteTrip !== trip {
            // 기존 추적 위치를 새 경로에 재사용하지 않는다. 첫 관측이 과거 경로의
            // 마지막 GPS와 같으면 다음 신선한 위치 안내를 기다린다.
            if tollRoute != nil || tollRouteTrip != nil {
                resetTollRoute()
            }
            tollRoute = route
            tollRouteTrip = trip
        }
        if let boundary = tollEarliestObservation {
            guard observedAt > boundary else { return empty }
            tollEarliestObservation = nil
        }
        if !tollCatalogueAvailable, tollCatalogueAttempts < 3,
           now.timeIntervalSince(tollCatalogueAttemptAt) >= 10 {
            tollCatalogueAttemptAt = now
            tollCatalogueAttempts += 1
            if let groups = route.highwayRGList() {
                let total = Double(route.totalDist)
                var gates: [LiveTollSupport.Gate] = []
                var malformed = false
                for group in groups {
                    for element in group {
                        guard let gate = element as? KNHighwayRG_TG else { continue }
                        let remain = Double(route.remainDist(from: gate.location))
                        guard LiveTollSupport.validRemaining(remain, total: total) else {
                            malformed = true
                            continue
                        }
                        let label = (gate.nodeName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        gates.append(.init(id: "toll-\(tollRouteGeneration)-\(gates.count)",
                            name: label.isEmpty ? "요금소" : label, remainM: remain,
                            expectedWon: LiveTollSupport.expectedFare(Int(gate.tollFare))))
                    }
                }
                tollGateCache = LiveTollSupport.deduplicated(gates)
                tollCatalogueAvailable = !malformed
            }
        }
        guard tollCatalogueAvailable else {
            tollTracker.resetObservation()
            return empty
        }
        let total = Double(route.totalDist)
        let remain = Double(route.remainDist(from: here))
        guard LiveTollSupport.validRemaining(remain, total: total) else {
            tollTracker.resetObservation()
            return empty
        }
        let snapshot = tollTracker.update(gates: tollGateCache, hereRemainM: remain,
                                          totalM: total, observedAt: observedAt, now: now)
        tollLastObservedAt = observedAt
        // remainCost는 주경로의 남은 요금이다. 페리 요금이 섞일 수 있는 경로에서는
        // 이를 통행료로 표시하지 않는다. 0도 불확실한 경우 요금 없음으로 단정하지 않는다.
        let cost = Int(route.remainCost(from: here))
        let expected: Int? = route.containsFerryRoute ? nil : (
            cost > 0 ? cost : (cost == 0 && route.totalCost == 0 && tollGateCache.isEmpty ? 0 : nil))
        if snapshot.nearest != nil || !snapshot.upcoming.isEmpty || expected != nil {
            ensureTollExpiryTask()
        }
        return (snapshot, expected)
    }

    /// KNSDK 경로 주행(KNTrip) 안내 중일 때 TBT·남은 거리·도착 시간·주요 회전 목록을 뽑아 발행한다.
    /// 내비 모드(KNNaviView)가 그리는 값과 같은 `KNGuidance.routeGuide`·`locationGuide`·`trip`에서 읽어,
    /// 계기판 상단 TBT 배너·요약 바가 항상 내비 모드와 같은 경로를 보여 주게 한다.
    /// SDK 경로 준비 전(tripMakingKey != nil)이나 안전운행 모드(tripKeyActive == nil)에는
    /// 아무것도 발행하지 않고 nil을 유지해 REST 길찾기 안내가 폴백으로 쓰이게 한다.
    private func publishSdkGuide() {
        guard isGuiding, tripKeyActive != nil else {
            if tollRoute != nil || tollRouteSuspended || tollExpiryTask != nil { resetTollRoute() }
            if sdkGuide != nil { sdkGuide = nil }
            return
        }
        // 새 여정을 만드는 중이거나, SDK가 아직 새 여정의 경로 안내를 내놓기 전이면
        // 아직 아무것도 발행하지 않고 REST 안내를 폴백으로 둔다.
        guard tripMakingKey == nil,
              let guidance = KNSDK.sharedInstance()?.sharedGuidance(),
              let trip = guidance.trip, trip === currentTrip,
              let routeGuide = guidance.routeGuide else { tollTracker.resetObservation(); clearTollEstimate(); return }
        let locationGuide = guidance.locationGuide
        // 위치 안내가 아직 없으면(경로 준비 직전)은 REST 폴백을 그대로 둔다.
        guard let here = locationGuide?.location ?? locationGuide?.locationForPrimaryRoute else { tollTracker.resetObservation(); clearTollEstimate(); return }
        let route = guidance.routesOnGuide?.first
        let cur = routeGuide.curDirection
        let next = routeGuide.nextDirection

        // 경로상 거리(m). KNLocation.dist(to:)는 같은 경로 위 두 지점 사이의 경로 거리를 준다.
        func routeDistance(to direction: KNDirection?) -> Double? {
            guard let direction else { return nil }
            return Double(here.dist(to: direction.location))
        }

        // 남은 거리·남은 시간: KNTrip 확장(remainDist·remainTime)이 KNGuidance 연동 중 최신 값을 준다.
        var remainingM = Double(trip.remainDist())
        var remainingSec = Double(trip.remainTime())
        if remainingM <= 0, let route { remainingM = Double(route.remainDist(from: here)) }
        if remainingSec <= 0, let route { remainingSec = Double(route.remainTime(from: here)) }
        remainingM = max(0, remainingM)
        remainingSec = max(0, remainingSec)

        // 현재 회전 안내(curDirection). 없으면(직진 구간·목적지 부근) 직진으로 채운다.
        var curText = "목적지까지 직진"
        var curSymbol = "arrow.up"
        var curName = ""
        var curDistance = remainingM
        if let cur {
            let code = Int(cur.rgCode.rawValue)
            curText = RouteGuide.guidanceText(rgCode: code, nodeName: cur.nodeName,
                                              directionNames: cur.directionNames)
            curSymbol = RouteGuide.symbolName(rgCode: code)
            curName = Self.directionName(nodeName: cur.nodeName, directionNames: cur.directionNames)
            if let distance = routeDistance(to: cur) { curDistance = max(0, distance) }
        }

        // 다음 회전 안내(nextDirection). 현재 회전과 같은 지점이면 중복으로 붙이지 않는다.
        var secondText = ""
        var secondSymbol: String?
        var secondDistance = 0.0
        if let next, !Self.sameDirection(next, cur) {
            let code = Int(next.rgCode.rawValue)
            secondText = RouteGuide.guidanceText(rgCode: code, nodeName: next.nodeName,
                                                 directionNames: next.directionNames, includeName: false)
            secondSymbol = RouteGuide.symbolName(rgCode: code)
            // 두 번째 TBT 거리도 내비 모드(KNNaviView)처럼 '첫 번째 회전 지점 → 두 번째 회전 지점' 구간 거리로 표시한다(0.7.123).
            // 현재 회전 지점이 있으면 그 지점에서 다음 지점까지의 경로상 거리를 쓰고,
            // 경로상 거리가 유효하지 않으면 현위치 기준 누적 거리의 차이로 폴백한다.
            if let cur {
                let leg = Double(cur.location.dist(to: next.location))
                if leg >= 0 {
                    secondDistance = leg
                } else {
                    secondDistance = max(0, (routeDistance(to: next) ?? 0) - curDistance)
                }
            } else {
                secondDistance = max(0, routeDistance(to: next) ?? 0)
            }
        }

        // 경로 상세 목록: 지금 위치부터 최종 목적지까지 전체 여정의 주요 회전구간(0.8.11).
        // 경유지가 있으면 routesOnGuide에 구간별 KNRoute가 여러 개 들어 있으므로, 모든 구간의
        // mainDirectionList()를 순서대로 이어 붙여 최종 목적지까지 하나의 경로처럼 보여 준다.
        // 경유지 지점 자체는 따로 표시하지 않는다.
        var steps: [RouteStep] = []
        var index = 0
        // 같은 출발·도착을 가진 경로(같은 구간의 대안 경로, 또는 전체 여정의 대안 경로)는 건너뛴다.
        var legs: [(route: KNRoute, start: (x: Double, y: Double)?, end: (x: Double, y: Double)?)] = []
        for candidate in (guidance.routesOnGuide ?? []) {
            let start = Self.legEndpoint(of: candidate.mainDirectionList() ?? [], isEnd: false)
            let end = Self.legEndpoint(of: candidate.mainDirectionList() ?? [], isEnd: true)
            let duplicatesLeg = legs.contains { leg in
                Self.sameEndpoints(start, end, leg.start, leg.end)
            }
            let duplicatesTrip = legs.count > 1
                && Self.sameEndpoints(start, end, legs.first?.start, legs.last?.end)
            if duplicatesLeg || duplicatesTrip { continue }
            legs.append((candidate, start, end))
        }
        // 진단: 경유지가 있을 때 routesOnGuide가 어떤 구간으로 들어오는지 확인용(0.8.11).
        let legSignature = legs.map { "\($0.route.totalDist)" }.joined(separator: ",")
            + " / \(guidance.routesOnGuide?.count ?? 0)"
        if legSignature != lastRouteLegSignature {
            lastRouteLegSignature = legSignature
            let counts = legs.map { ($0.route.mainDirectionList() ?? []).count }
                .map { String($0) }.joined(separator: "+")
            onLog?("진단: 경로 상세 구간 \(legs.count)개 · SDK 경로 \(guidance.routesOnGuide?.count ?? 0)개 · 구간별 회전 \(counts)")
        }

        // 앞 구간까지의 누적 거리. 다음 구간 지점 거리 = 이 값 + 그 구간 시작부터의 거리.
        var baseDistance = 0.0
        // 직전 구간의 마지막 안내. 구간 경계에서 같은 지점이 겹쳐 두 번 나오지 않게 하는 데 쓴다.
        var previousLegLastStep: (name: String, guidance: String, symbol: String, distance: Double)?
        for (legIndex, leg) in legs.enumerated() {
            let legRoute = leg.route
            let directions = legRoute.mainDirectionList() ?? []
            // 이 구간 시작부터 회전 지점까지의 경로 거리.
            // 첫 구간은 이 경로의 남은 거리 차이(지금 위치 → 회전 지점)로 구하고, 그 값이
            // 유효하지 않으면 기존처럼 here.dist(to:)를 쓴다. 경유지가 있어도 같은 경로로
            // 이어지는 구간(경유지 표시 1000을 포함한 한 경로)에서도 거리가 맞는다.
            // 뒤 구간은 here와 다른 경로라 그 구간의 전체 거리에서 회전 지점부터 남은 거리를 뺀다.
            func distanceWithinLeg(_ direction: KNDirection) -> Double {
                let total = Double(legRoute.totalDist)
                let remain = Double(legRoute.remainDist(from: direction.location))
                if legIndex == 0 {
                    let remainHere = Double(legRoute.remainDist(from: here))
                    if remainHere > 0, remain >= 0, remain <= total + 50 {
                        return max(0, remainHere - remain)
                    }
                    return max(0, Double(here.dist(to: direction.location)))
                }
                if total > 0, remain >= 0, remain <= total + 50 {
                    return max(0, min(total, total - remain))
                }
                // 남은 거리를 못 구하면 이 구간 첫 지점에서의 거리로 대신한다.
                if let anchor = Self.legEndpoint(of: directions, isEnd: false) {
                    let pos = direction.location.pos
                    return max(0, (pos.x - anchor.x) * (pos.x - anchor.x)
                                 + (pos.y - anchor.y) * (pos.y - anchor.y)).squareRoot()
                }
                return 0
            }

            var legLastStep: (name: String, guidance: String, symbol: String, distance: Double)?
            var legHasKeptStep = false
            for direction in directions {
                index += 1
                let code = Int(direction.rgCode.rawValue)
                // 출발·도착(100·101)과 경유지 지점(1000 이상)은 목록에 남기지 않는다.
                if code == 100 || code == 101 || code >= 1000 { continue }
                let within = distanceWithinLeg(direction)
                let distance = legIndex == 0 ? within : baseDistance + within
                guard distance > 15 else { continue }
                let base = RouteGuide.guidanceText(rgCode: code, includeName: false)
                let name = Self.directionName(nodeName: direction.nodeName, directionNames: direction.directionNames)
                let displayName = name.isEmpty ? base : name
                let guidanceText = name.isEmpty ? "" : base
                let symbol = RouteGuide.symbolName(rgCode: code)
                // 구간 경계에서 바로 앞 구간의 마지막 안내와 같은 지점이면 한 번만 보여 준다.
                if !legHasKeptStep, let previous = previousLegLastStep,
                   previous.name == displayName, previous.guidance == guidanceText,
                   previous.symbol == symbol, abs(previous.distance - distance) <= 30 {
                    continue
                }
                steps.append(RouteStep(id: index,
                                       name: displayName,
                                       guidance: guidanceText,
                                       guideType: nil,
                                       distanceM: distance,
                                       latitude: 0, longitude: 0,
                                       symbol: symbol))
                legLastStep = (displayName, guidanceText, symbol, distance)
                legHasKeptStep = true
                if steps.count >= 40 { break }
            }
            if let legLastStep { previousLegLastStep = legLastStep }
            if steps.count >= 40 { break }
            // 다음 구간의 거리 기준: 첫 구간은 지금 위치에서 이 구간 끝까지 남은 거리,
            // 뒤 구간은 그 구간의 전체 길이. 둘 다 직전 안내 지점보다 뒤에 있게 맞춘다.
            let legRemaining: Double
            if legIndex == 0 {
                let remain = Double(legRoute.remainDist(from: here))
                legRemaining = remain > 0 ? remain : (steps.map(\.distanceM).max() ?? 0)
            } else {
                legRemaining = max(0, Double(legRoute.totalDist))
            }
            baseDistance = max(baseDistance + legRemaining, steps.last?.distanceM ?? 0)
        }

        let (toll, expectedToll) = liveTollEstimate(guidance: guidance, trip: trip, locationGuide: locationGuide, route: route)
        let draft = SdkRouteGuide(
            destinationName: tripDestination?.name ?? trip.goal.name,
            nextGuidance: curText,
            nextSymbol: curSymbol,
            nextDistanceM: curDistance,
            nextName: curName,
            secondGuidance: secondText,
            secondSymbol: secondSymbol,
            secondDistanceM: secondDistance,
            remainingM: remainingM,
            remainingSec: remainingSec,
            upcomingSteps: steps,
            tollGates: toll.upcoming, nextTollGate: toll.nearest, expectedTollWon: expectedToll)
        if sdkGuide != draft { sdkGuide = draft }
    }

    /// 회전 지점 이름(노드명 우선, 없으면 표지판 방면명).
    private static func directionName(nodeName: String?, directionNames: [String]?) -> String {
        let node = (nodeName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !node.isEmpty { return node }
        if let first = directionNames?.first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return first.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    /// 같은 회전 지점인지(회전코드와 경로상 좌표가 모두 같으면 같은 지점).
    private static func sameDirection(_ a: KNDirection, _ b: KNDirection?) -> Bool {
        guard let b else { return false }
        return a.rgCode.rawValue == b.rgCode.rawValue
            && abs(a.location.pos.x - b.location.pos.x) < 1.0
            && abs(a.location.pos.y - b.location.pos.y) < 1.0
    }

    /// 구간(KNRoute)의 출발·도착 지점. 출발(100)·도착(101)·경유지(1000 이상) 표시를 먼저 찾고,
    /// 없으면 목록의 첫·마지막 회전 지점을 쓴다.
    private static func legEndpoint(of directions: [KNDirection], isEnd: Bool) -> (x: Double, y: Double)? {
        let ordered = isEnd ? Array(directions.reversed()) : directions
        if let marker = ordered.first(where: {
            let code = Int($0.rgCode.rawValue)
            return code == 100 || code == 101 || code >= 1000
        }) {
            return (marker.location.pos.x, marker.location.pos.y)
        }
        guard let edge = ordered.first else { return nil }
        return (edge.location.pos.x, edge.location.pos.y)
    }

    /// 두 경로의 출발·도착 지점이 같은지(KATEC 약 50m 이내).
    private static func sameEndpoints(_ aStart: (x: Double, y: Double)?,
                                      _ aEnd: (x: Double, y: Double)?,
                                      _ bStart: (x: Double, y: Double)?,
                                      _ bEnd: (x: Double, y: Double)?) -> Bool {
        guard let aStart, let aEnd, let bStart, let bEnd else { return false }
        return abs(aStart.x - bStart.x) <= 50 && abs(aStart.y - bStart.y) <= 50
            && abs(aEnd.x - bEnd.x) <= 50 && abs(aEnd.y - bEnd.y) <= 50
    }

    // MARK: KNGuidance_SafetyGuideDelegate

    nonisolated func guidance(_ aGuidance: KNGuidance, didUpdateSafetyGuide aSafetyGuide: KNGuide_Safety) {
        // 내비 모드(KNNaviView)에도 안전운행 갱신을 그대로 전달한다.
        forwardToNaviView { $0.guidance(aGuidance, didUpdateSafetyGuide: aSafetyGuide) }
        let safeties = aSafetyGuide.safetiesOnGuide
        // 배경 스레드 음성 필터가 같은 목록을 보도록 즉시 스냅샷 키를 맞춘다.
        let keys = Set(safeties.map { Self.safetyKey($0) })
        ActiveRouteSafetyFilter.shared.updateGuideSafetyKeys(keys)
        Task { @MainActor in
            self.guideSafeties = safeties
            // SDK 값이 새로 들어오면 5Hz 보간 기준을 다시 맞춘다.
            self.updateAlert(resync: .sdk)
        }
    }

    nonisolated func guidance(_ aGuidance: KNGuidance, didUpdateAroundSafeties aSafeties: [KNSafety]?) {
        // 내비 모드(KNNaviView)에도 주변 안전운행 정보를 그대로 전달한다.
        forwardToNaviView { $0.guidance(aGuidance, didUpdateAroundSafeties: aSafeties) }
        let safeties = aSafeties ?? []
        Task { @MainActor in
            self.aroundSafeties = safeties
            // 주변 목록 갱신은 지금 보간 중인 거리를 되돌리지 않는다.
            self.updateAlert(resync: .none)
        }
    }

    // MARK: KNGuidance_VoiceGuideDelegate
    // 음성 안내는 카카오내비 설정처럼 항목별로 켜고 끈다(설정 탭 > 네비 · 단속 안내).
    // shouldPlayVoiceGuide에서 true를 반환하면 SDK가 기본 음성을 재생한다.
    // 과속 경고음(.alert)만은 SDK 기준이라 차단하고 앱 비프(설정 퍼센트 판정)로 낸다(0.7.135).
    //
    // 마스터: 음성 안내 멘트(voiceGuide)
    // 항목:  단속 카메라(voiceCamera) · 과속 경고(voiceOverSpeed) · 어린이보호구역(voiceSchoolZone)
    //        버스전용차로(voiceBusLane) · 방향 안내(voiceTurn) · 경로 안내(voiceRoute)
    //        기타 주의/시설 안내(voiceFacility — 높이제한·중량제한·터널·휴게소 등, 기본 꺼짐)
    //        안내 시작·종료 멘트(voiceStartEnd — 기본 켜짐, 마스터와 별개로 동작)
    // 끔:   상세 차선, 다중 경로, 하이패스, 직진, 교통 확인, 경로 유지,
    //       GPS 연결, 링크 음성 등 나머지 경로 멘트
    // 방향 안내 빈도 자체도 directionFreqModeNormalWay=.rare로 줄여 두었다.
    // 안전운행 빈도는 .often으로 줄이고(원거리 반복 멘트 제거), safety·alram 계열은
    // 속도단속·구간단속 코드만 재생한다(사고다발·과속방지턱 등 주의 지점 멘트는 끈다).

    nonisolated func guidance(_ aGuidance: KNGuidance, shouldPlayVoiceGuide aVoiceGuide: KNGuide_Voice,
                              replaceSndData aNewData: AutoreleasingUnsafeMutablePointer<NSData?>?) -> Bool {
        // 통화 중에는 내비 음성 안내를 내지 않는다(통화가 끝나면 바로 다시 들린다).
        guard !CallState.isOnCall else { return false }
        // 재생 여부를 먼저 판단한다(단속 스위치 통합·항목별 설정 규칙 그대로).
        // 배경 스레드에서 불리므로 NSLock 스냅샷(경로선·도로 종별·표시 중 단속)을 읽는다.
        let roadSnapshot = ActiveRouteSafetyFilter.shared.snapshot()
        // BLE 미연결('연결 대기 중')에는 걸어 다니는 폰 GPS로 단속·내비 음성이 나오지 않게 쉰다(0.7.120).
        // 단, 사용자가 직접 연 내비 모드(KNNaviView)는 카카오내비 음성 안내를 그대로 유지한다.
        guard roadSnapshot.vehicleConnected || roadSnapshot.naviModeActive else { return false }
        // 과속 경고음(.alert)은 SDK 기준(설정 퍼센트 미적용)이라 차단한다(0.7.135).
        // 과속 소리는 설정 퍼센트 단일 판정(OverSpeedWarning)이 켜지는 순간
        // 앱 비프로 내므로, 깜빡임과 첫 소리가 같은 조건·같은 순간이 된다.
        // 카메라 접근 멘트(.safety·.alram)는 아래 규칙대로 그대로 유지한다.
        if aVoiceGuide.voiceCode == .alert { return false }
        let allowed: Bool
        if aVoiceGuide.voiceCode == .safety || aVoiceGuide.voiceCode == .alram {
            if let safety = aVoiceGuide.guideObj as? KNSafety {
                // 화면 단속 배지에서도 뺀 카메라(끼어들기·진로변경 구간단속 등)는 멘트도 내지 않는다.
                guard Self.isDrivingCameraCode(safety.code) else { return false }
                // safety·alram 계열은 속도단속·구간단속만 안내한다.
                // 사고다발·과속방지턱·졸음쉼터 등 주의 지점과 버스전용차로·갓길·지정차로·안전벨트·
                // 단순 신호위반·어린이보호구역 코드는 조용히 넘긴다(속도단속 외 멘트 최소화).
                guard Self.isSpeedEnforcementCode(safety.code) else { return false }
                // 실제 주행 경로선에서 75m 넘게 벗어난 카메라(진출 램프·옆길)는 멘트를 내지 않는다.
                if Self.isOffRouteSafety(safety) { return false }
                // 아래 기준은 화면 단속 배지(updateAlert)의 makeCandidate와 1:1로 맞춘다.
                let roadIsHighway = roadSnapshot.roadIsHighway
                let mainRoad = roadIsHighway
                let inGuide = roadSnapshot.guideSafetyKeys.contains(Self.safetyKey(safety))
                let camera = safety as? KNSafety_Camera
                let rawLimit = Int(camera?.speedLimit ?? 0)
                let cameraLimit = rawLimit > 0 ? rawLimit : nil
                // 옆 도로 저속 카메라 멘트 차단:
                // 고속도로·자동차전용도로 본선 주행 중
                // 경로상 목록에 없는 주변 카메라(!inGuide)이거나 고속도로 주행일 때
                // 60km/h 이하·어린이보호구역 카메라는 본선 카메라가 아니라고 보고 멘트를 내지 않는다.
                if camera != nil, mainRoad {
                    let slowSide = (cameraLimit.map { $0 <= 60 } ?? false)
                        || safety.code == .childrenProtectionZone
                    if slowSide && (!inGuide || roadIsHighway) { return false }
                }
                // 화면 배지와 같은 최대 표시 거리: 일반 단속 카메라는 현위치에서 직선거리가
                // CameraAlertDistance.maxDistance를 넘으면 아직 배지가 안 뜬 상태라 멘트를 내지 않는다.
                let isSection = Self.isSectionCode(safety.code) || safety is KNSafety_Section
                if !isSection, let lastKatec = roadSnapshot.lastKatec {
                    let isHighway = CameraAlertDistance.isHighway(limitKmh: cameraLimit,
                                                                   roadIsHighway: roadIsHighway)
                    let dx = safety.location.pos.x - lastKatec.x
                    let dy = safety.location.pos.y - lastKatec.y
                    let toCamera = (dx * dx + dy * dy).squareRoot()
                    if toCamera > CameraAlertDistance.maxDistance(isHighway: isHighway) { return false }
                }
                if safety is KNSafety_Camera || safety is KNSafety_Section {
                    allowed = DriveSettings.cameraAlerts
                } else {
                    allowed = false
                }
            } else {
                // 지점 정보(guideObj)가 없는 알람(단속 지점 통과음 등)은 화면 단속 배지가 떠 있을 때만 허용한다.
                // 화면에 단속 배지가 없는 상태에서 멘트만 나오는 것을 막는 안전장치.
                // 다만 지점을 막 지나칠 때는 SDK가 통과음(.alram)을 내는 순간 화면 배지가 먼저 꺼져
                // hasActiveAlert가 false가 되므로, 최근 10초 이내에 활성 단속 배지가 있었던 경우도 허용한다(0.7.119).
                let recentActiveAlert = roadSnapshot.lastActiveAlertAt.map {
                    Date().timeIntervalSince($0) <= Self.alertSoundGraceSeconds
                } ?? false
                allowed = DriveSettings.cameraAlerts
                    && (roadSnapshot.hasActiveAlert
                        || (aVoiceGuide.voiceCode == .alram && recentActiveAlert))
            }
        } else if aVoiceGuide.voiceCode == .startGuide {
            // 0.7.147: "안내를 시작합니다" 시작 멘트는 같은 안내 세션에 대해
            // 한 번만 재생한다. 앱이 백그라운드에서 종료됐다가 복귀해 저장 경로를 복원하고
            // SDK 경로 주행 모드를 다시 시작할 때 중복으로 나오지 않게 막는다.
            // 새 목적지를 새로 보내거나(자동 전환이 꺼진 경우) 경유지가 다음 단계로 넘어갈 때는
            // 키가 달라져 다시 나온다. 자동 전환으로 다음 목적지에 넘어갈 때는 같은 키라 생략한다(0.7.155).
            // 0.8.4: 자동 전환으로 다음 정차지(stopIndex > 0)에 넘어간 여정이면 시작 멘트를 무조건 생략하고,
            // 재생·생략 결정마다 키 값을 진단 로그로 남긴다.
            if DriveSettings.voiceStartEnd {
                let decision = ActiveRouteSafetyFilter.shared.consumeStartGuideAnnouncement()
                let keyText: (String) -> String = { $0.isEmpty ? "(비어있음)" : $0 }
                let message: String
                switch decision {
                case .play(let key, let prev):
                    message = "진단: 안내 시작 멘트 재생 · key=\(keyText(key)) · prev=\(prev.isEmpty ? "(없음)" : prev)"
                case .skipDuplicate(let key):
                    message = "진단: 안내 시작 멘트 생략 · 이미 시작 멘트를 낸 같은 여정 · key=\(keyText(key))"
                case .skipAutoSwitchNextStop(let key):
                    message = "진단: 안내 시작 멘트 생략 · 자동 전환 다음 정차지 · key=\(keyText(key))"
                case .skipNoSessionKey:
                    message = "진단: 안내 시작 멘트 생략 · 세션 키 없음(안전운행 첫 시작 아님)"
                }
                Task { @MainActor [weak self] in
                    self?.onLog?(message)
                }
                allowed = decision.isAllowed
            } else {
                allowed = false
            }
        } else if aVoiceGuide.voiceCode == .endGuide {
            // 안내 종료 멘트("안내를 종료합니다")는 기본으로 항상 내보낸다(0.7.116).
            // 음성 안내 멘트 마스터(voiceGuide)와 무관하게 이 항목 설정(voiceStartEnd, 기본 true)만 따른다.
            allowed = DriveSettings.voiceStartEnd
            // 0.8.7: SDK 종료 멘트를 재생할 때는 시각을 기록해 guidanceGuideEnded의 1.5초 앱 fallback TTS가
            // 같은 종료 멘트를 겹쳐 내지 않게 하고, 재생·생략 여부를 진단 로그로 남긴다.
            let message: String
            if allowed {
                ActiveRouteSafetyFilter.shared.noteEndGuidePlayed()
                message = "진단: 안내 종료 멘트 재생(SDK)"
            } else {
                message = "진단: 안내 종료 멘트 생략(설정 꺼짐)"
            }
            Task { @MainActor [weak self] in
                self?.onLog?(message)
            }
        } else {
            allowed = Self.detailedVoiceAllowed(aVoiceGuide)
        }
        guard allowed else { return false }
        // KNNaviView에도 재생 여부를 그대로 전달한다(내비 화면의 음성 안내 표시 갱신).
        // aNewData 포인터는 이 호출 동안만 유효하므로 메인스레드에서 바로 전달한다.
        if Thread.isMainThread, let naviView = naviViewBox.view {
            MainActor.assumeIsolated {
                _ = naviView.guidance(aGuidance, shouldPlayVoiceGuide: aVoiceGuide, replaceSndData: aNewData)
            }
        }
        // 빈도를 .often으로 줄여도 남는 원거리(.far, 약 1.1km) 안전운행 멘트는 한 번 더 거른다.
        if aVoiceGuide.voiceCode == .safety && aVoiceGuide.voiceDist == .far { return false }
        // 재생을 허용하기 전에 볼륨을 적용한다. 경고(.alert)는 경고음 볼륨,
        // 그 밖의 안내 멘트(.safety·.alram·.turn·.route 등)는 안내 멘트 볼륨이다.
        let volume = aVoiceGuide.voiceCode == .alert ? DriveSettings.alertVolume : DriveSettings.voiceVolume
        aVoiceGuide.setVolume(Float(volume))
        return true
    }

    /// 음성 안내 멘트 마스터(voiceGuide)와 항목별 스위치에 따른 재생 여부.
    /// 예전에 델리게이트 안에 있던 판단을 그대로 옮긴 것이다.
    nonisolated private static func detailedVoiceAllowed(_ aVoiceGuide: KNGuide_Voice) -> Bool {
        // 그 밖의 안내는 설정에서 음성 안내 멘트를 끄면 재생하지 않는다.
        guard DriveSettings.voiceGuide else { return false }
        switch aVoiceGuide.voiceCode {
        case .safety, .alram:
            // 안전운행 안내는 어떤 지점인지(guideObj)에 따라 항목이 갈린다.
            guard let safety = aVoiceGuide.guideObj as? KNSafety else {
                // 알람(통과 안내)처럼 지점 정보가 없으면 단속 안내로 본다.
                return DriveSettings.voiceCamera
            }
            // 높이제한·중량제한·과적 같은 시설/화물 제한 안내는 기타 주의 항목(기본 꺼짐).
            if Self.isFacilityCode(safety.code) { return DriveSettings.voiceFacility }
            if safety.code == .childrenProtectionZone { return DriveSettings.voiceSchoolZone }
            if safety is KNSafety_Camera { return DriveSettings.voiceCamera }
            // 그 밖의 주의 지점(사고다발·안개·과속방지턱·졸음쉼터 등)은 시설/주의 항목을 따른다.
            return DriveSettings.voiceFacility
        case .alert:
            return DriveSettings.voiceOverSpeed
        case .schoolZone:
            return DriveSettings.voiceSchoolZone
        case .busLaneGuide:
            return DriveSettings.voiceBusLane
        case .turn:
            // 방향 안내는 가장 가까운 지점에서만(빈도는 위에서 .rare로 줄여 두었다).
            return DriveSettings.voiceTurn && aVoiceGuide.voiceDist == .atPos
        case .outOfRoute, .routeChanged:
            return DriveSettings.voiceRoute
        default:
            return false
        }
    }

    nonisolated func guidance(_ aGuidance: KNGuidance, willPlayVoiceGuide aVoiceGuide: KNGuide_Voice) {
        if aVoiceGuide.voiceCode == .safety || aVoiceGuide.voiceCode == .alram {
            Task { @MainActor [weak self] in
                self?.onLog?("진단: 단속 음성 재생 시작 · 카카오 SDK")
                // 0.8.58: SDK 단속 음성 재생 중에는 앱 과속 음성(MP3)을 즉시 재생하지 않고 보류한다.
                AlertSound.shared.kakaoSafetyVoiceStarted()
            }
        }
        forwardToNaviView { $0.guidance(aGuidance, willPlayVoiceGuide: aVoiceGuide) }
    }

    nonisolated func guidance(_ aGuidance: KNGuidance, didFinishPlayVoiceGuide aVoiceGuide: KNGuide_Voice) {
        if aVoiceGuide.voiceCode == .safety || aVoiceGuide.voiceCode == .alram {
            Task { @MainActor [weak self] in
                self?.onLog?("진단: 단속 음성 재생 종료 · 카카오 SDK")
                // 0.8.58: 종료 시 최신 과속 상태를 재확인해 대기 음성을 재생하거나 폐기한다.
                AlertSound.shared.kakaoSafetyVoiceFinished()
            }
        }
        forwardToNaviView { $0.guidance(aGuidance, didFinishPlayVoiceGuide: aVoiceGuide) }
    }

    // MARK: 변환

    private func updateAlert(resync: AlertResync = .none) {
        // BLE 미연결('연결 대기 중')에는 걸어 다니는 폰 GPS로 단속 배지를 띄우지 않는다(0.7.120).
        // 사용자가 직접 연 내비 모드(KNNaviView)는 SDK 화면·음성이 이 목록을 쓰므로 계속 계산한다.
        guard isVehicleConnected || isNaviModeActive else {
            clearAlertForDisconnect()
            return
        }
        struct SafetyEntry {
            let safety: KNSafety
            var inGuide: Bool
            var inAround: Bool
        }
        struct Candidate {
            let safety: KNSafety
            let distance: Double
            let sectionAvg: Int?
            /// 0.8.52: 표시 평균이 SDK 값이 아니라 자체(실제 진입 확인+연속 기록) 계산인지.
            let sectionAvgOwn: Bool
            let sectionRemain: Int?
            let isSection: Bool
            /// 실제 구간 진행 객체(KNSafety_Section)로 확인된 진행 중인지(0.7.130, 0.8.52).
            /// 시작·종점 카메라 코드만으로는 참이 되지 않는다.
            let isSectionInProgress: Bool
            let limitKmh: Int?
            let cameraLimitKmh: Int?
            let onViolation: Bool
        }
        let now = Date()
        // 두 목록을 합치고 같은 카메라(코드+좌표)는 한 번만 센다. 경로상 목록에 있으면 그쪽 표시를 남긴다.
        var byKey: [String: SafetyEntry] = [:]
        var keyOrder: [String] = []
        for safety in guideSafeties {
            let k = Self.safetyKey(safety)
            if var entry = byKey[k] {
                entry.inGuide = true
                byKey[k] = entry
            } else {
                keyOrder.append(k)
                byKey[k] = SafetyEntry(safety: safety, inGuide: true, inAround: false)
            }
        }
        for safety in aroundSafeties {
            let k = Self.safetyKey(safety)
            if var entry = byKey[k] {
                entry.inAround = true
                byKey[k] = entry
            } else {
                keyOrder.append(k)
                byKey[k] = SafetyEntry(safety: safety, inGuide: false, inAround: true)
            }
        }
        let entries = keyOrder.compactMap { byKey[$0] }

        // 0.8.52: 목록에서 사라진 시작·종점 카메라의 최소 거리 추적값은 버린다.
        sectionCameraBestDistance = sectionCameraBestDistance.filter { byKey[$0.key] != nil }
        // KNSafety_Section이 목록에서 사라졌다면 구간 보간 캐시도 버린다.
        if !entries.contains(where: { $0.safety is KNSafety_Section }) {
            sectionProgress = nil
        }

        // 현재 도로가 고속도로·자동차전용도로인지. 경로상 도로 종별(KNRoadType_Highway == 0,
        // 도시고속도로 포함) 또는 도로명에 "고속" 포함이면 고속도로로 본다.
        let roadIsHighway = currentRoadIsHighway()
        if isOnHighway != roadIsHighway { isOnHighway = roadIsHighway }
        // 배경 스레드의 음성 필터가 같은 도로 종별을 보도록 스냅샷에 남긴다.
        ActiveRouteSafetyFilter.shared.updateRoad(isHighway: roadIsHighway)
        let roadSignature = RearCameraHoldPolicy.roadSignature(name: currentRoadName,
            roadType: currentRoadType.map { Int($0.rawValue) })
        let freshLocation = now.timeIntervalSince(lastLocationAt) <= RearCameraHoldPolicy.freshLocationSeconds

        // 0.8.52: 구간단속 진행 상태는 실제 진행 객체(KNSafety_Section)가 있을 때만 켠다.
        // 시작·종점 카메라 코드(isSectionCode)만으로는 sectionActive를 켜지 않는다.
        let hasSectionProgress = entries.contains { $0.safety is KNSafety_Section }
        if hasSectionProgress { sectionActive = true }
        // 실제 진입 확인용: 통과되지 않은 구간 시작 카메라를 목록에서 보았다면 최근 관측 시각을 둔다.
        if entries.contains(where: {
            !($0.safety is KNSafety_Section) && !$0.safety.passed && Self.isSectionStartCode($0.safety.code)
        }) {
            lastSectionStartSeenAt = now
        }
        // 0.8.52: 자체 평균 기록은 실제 진행 객체가 있을 때만 이어 간다(위치 갱신 샘플만 누적).
        var sectionOwnAverage: Int?
        if let sectionSafety = entries.first(where: { $0.safety is KNSafety_Section })?.safety {
            let key = Self.safetyKey(sectionSafety)
            if sectionAverageTracker.key != key {
                let entryConfirmed = now.timeIntervalSince(lastSectionStartSeenAt) <= 45
                sectionAverageTracker.begin(key: key, now: now.timeIntervalSinceReferenceDate,
                                            entryConfirmed: entryConfirmed, position: lastKatec)
            } else {
                switch resync {
                case .position:
                    sectionAverageTracker.record(position: lastKatec,
                                                 now: now.timeIntervalSinceReferenceDate)
                case .sdk, .none:
                    break
                }
            }
            sectionOwnAverage = sectionAverageTracker.ownAverage(now: now.timeIntervalSinceReferenceDate)
        } else if !sectionAverageTracker.key.isEmpty {
            sectionAverageTracker.reset()
        }

        func makeCandidate(_ entry: SafetyEntry) -> Candidate? {
            let safety = entry.safety
            let isSectionInstance = safety is KNSafety_Section
            let isSectionCode = Self.isSectionCode(safety.code)
            let isSection = isSectionInstance || isSectionCode
            // 승용차 단속 카메라·구간단속만 화면에 띄운다. 높이제한·주정차·정보수집·끼어들기 단속은 뺀다.
            // (KNSafety_Section은 KNSafety_Camera가 아닌 빌드가 있어 KNSafety_Section도 직접 후보에 넣는다)
            guard (safety is KNSafety_Camera) || isSectionInstance,
                  Self.isDrivingCameraCode(safety.code) else { return nil }
            // 실제 주행 경로선에서 75m 넘게 벗어난 카메라(진출 램프·옆길)는 뺀다.
            // 구간단속(시점·종점·구간)은 대표 좌표가 달라 isOffRouteSafety가 제외한다.
            if Self.isOffRouteSafety(safety) { return nil }
            let camera = safety as? KNSafety_Camera
            let rawLimit = Int(camera?.speedLimit ?? 0)
            let cameraLimit = rawLimit > 0 ? rawLimit : nil
            // KNSafety_Section에 제한속도가 없을 수 있어 직전 구간 시점 카메라 제한속도를 쓴다.
            let limit = cameraLimit ?? (isSection ? lastSectionLimitKmh : nil)

            // 지나간 카메라는 띄우지 않는다. 다만 구간 진행 객체(KNSafety_Section)는 초입 카메라를 지난 뒤
            // 들어오는 안내라 passed 여부와 상관없이 통과시킨다.
            // 0.8.52: 후면 단속 카메라에 한해, SDK가 같은 후면 카메라 안내 상태(통과 여부 포함)를
            // 계속 제공하면 그 상태를 우선 추종한다. 같은 도로·신선한 위치 증거가 있을 때만 유지한다.
            var rearPassedHold = false
            if !isSectionInstance && safety.passed {
                guard !isSectionCode, Self.isBackwardCode(safety.code),
                      let roadSignature, freshLocation else { return nil }
                let key = Self.safetyKey(safety)
                if var hold = rearCameraHold, hold.key == key {
                    guard hold.roadSignature == roadSignature else {
                        rearCameraHold = nil
                        return nil
                    }
                    if let cameraLimit { hold.limitKmh = cameraLimit }
                    rearCameraHold = hold
                } else {
                    let anchor: (x: Double, y: Double) = lastKatec ?? (0, 0)
                    rearCameraHold = RearCameraHold(key: key, roadSignature: roadSignature,
                        name: Self.name(for: safety.code, isSection: false),
                        limitKmh: cameraLimit ?? lastSectionLimitKmh,
                        anchorX: anchor.x, anchorY: anchor.y, anchorAt: now)
                }
                rearPassedHold = true
            }

            var sectionAvg: Int?
            var sectionAvgOwn = false
            var sectionRemain: Int?
            if let section = safety as? KNSafety_Section {
                let sdkAvg = section.sectionAvrSpeed > 0 ? Int(section.sectionAvrSpeed) : nil
                // 0.8.52: SDK 평균 우선. SDK 평균이 없고 실제 진입·연속 기록이 확인된 경우에만
                // 자체 평균을 같은 구간의 누적 평균으로 표시한다(중간 진입은 미확인).
                sectionAvg = SectionCameraGuidePolicy.displayedAverage(sdkAvgKmh: sdkAvg,
                                                                       ownAvgKmh: sectionOwnAverage)
                sectionAvgOwn = sdkAvg == nil && sectionAvg != nil
                let rawRemain = Double(section.remainDist)
                if rawRemain > 0 {
                    // 원본 remainDist에 지금 위치 기준점을 잡고, 위치 갱신으로 보간한 값을 쓴다.
                    let remain = syncSectionProgress(key: Self.safetyKey(safety), rawRemainM: rawRemain)
                    sectionRemain = max(0, Int(remain.rounded()))
                }
            }
            let isHighway = CameraAlertDistance.isHighway(limitKmh: limit, roadIsHighway: roadIsHighway)

            // 옆 도로 저속 이면도로 카메라 오인식 방지:
            // 고속도로·자동차전용도로인데 주변 목록에만 있고
            // 제한속도가 60km/h 이하(진출 램프 포함, 어린이보호구역 코드 포함)면 본선 카메라가 아니라고 보고 뺀다.
            // 제한속도를 모르는(0/nil) 카메라는 거르지 않는다(nil을 0으로 치환하면 <=60에 걸려 버린다).
            if entry.inAround && !entry.inGuide {
                let mainRoad = roadIsHighway
                let slowSide = (limit.map { $0 <= 60 } ?? false)
                    || safety.code == .childrenProtectionZone
                if mainRoad && slowSide { return nil }
            }

            // KATEC 좌표는 미터 단위라 직선거리로 카메라까지 남은 거리를 근사한다.
            var toCamera = 0.0
            if let lastKatec {
                let dx = safety.location.pos.x - lastKatec.x
                let dy = safety.location.pos.y - lastKatec.y
                toCamera = (dx * dx + dy * dy).squareRoot()
            }
            // 0.8.52: 구간 시작·종점 카메라는 실제 진행 객체가 아니라 점 카메라다.
            // 지나갔거나 가장 가까웠던 거리보다 계속 멀어지는 후보는 억제한다.
            if isSectionCode && !isSectionInstance {
                let key = Self.safetyKey(safety)
                let best = sectionCameraBestDistance[key]
                if SectionCameraGuidePolicy.suppressesPointSectionCamera(passed: safety.passed,
                        straightDistanceM: toCamera, bestDistanceM: best) { return nil }
                sectionCameraBestDistance[key] = SectionCameraGuidePolicy.updatedBestDistance(
                    previous: best, distanceM: toCamera)
            }
            // 0.8.52: 구간 진행 중에는 실제 진행 객체(KNSafety_Section)만 해당한다.
            // 시작·종점 카메라는 일반 점 카메라처럼 안내 거리 컷을 적용받는다.
            // passed 상태로 SDK가 유지 중인 후면 카메라는 거리 컷을 적용하지 않는다.
            let sectionInProgress = isSectionInstance
            if !sectionInProgress && !rearPassedHold {
                guard toCamera <= CameraAlertDistance.maxDistance(isHighway: isHighway) else { return nil }
            }
            // 실제 진행 객체가 준 remainDist가 있으면 구간 잔여거리, 없으면 미확인(nil 표시)이다.
            // 시작·종점 카메라의 직선거리는 일반 접근 거리로만 쓴다.
            let distance: Double
            if rearPassedHold {
                distance = 0
            } else if let sectionRemain {
                distance = Double(sectionRemain)
            } else {
                distance = toCamera
            }
            return Candidate(safety: safety, distance: distance, sectionAvg: sectionAvg,
                             sectionAvgOwn: sectionAvgOwn, sectionRemain: sectionRemain,
                             isSection: isSection, isSectionInProgress: sectionInProgress,
                             limitKmh: limit, cameraLimitKmh: cameraLimit,
                             onViolation: camera?.onViolation ?? false)
        }

        let guideCandidates = entries.filter { $0.inGuide }.compactMap(makeCandidate)
        let aroundCandidates = entries.filter { !$0.inGuide }.compactMap(makeCandidate)
        // 경로상 목록에 유효한 단속 후보가 있으면 그것을 우선한다.
        // 주변 목록(aroundSafeties)이 본선 안내를 덮어쓰지 않게 한다.
        let candidates = guideCandidates.isEmpty ? aroundCandidates : guideCandidates
        // 목록 순서가 거리순이라는 보장이 없어 가장 가까운 카메라를 고른다.
        // 다만 구간단속 진행 객체(KNSafety_Section)가 있으면 구간 안의 다른 카메라보다 그 후보의
        // 남은 거리를 우선 유지해, 짧은 거리의 카메라 쪽으로 배지가 튀지 않게 한다.
        let sectionCandidates = candidates.filter { $0.safety is KNSafety_Section }
        let picked = sectionCandidates.min { $0.distance < $1.distance }
            ?? candidates.min { $0.distance < $1.distance }

        guard let picked else {
            // 0.8.52: SDK 목록에서 같은 후면 카메라가 사라졌을 때만 앱 자체 보수적 안전 여유를 적용한다.
            // SDK가 보내는 동안은 위에서 그 상태를 따르고, 여기서는 같은 도로·신선한 위치에서
            // 마지막 확인 뒤 200m/15초 안일 때만 표시를 유지한다(단속 범위·법적 기준 아님, 표시 전용).
            if let hold = rearCameraHold {
                if let pos = lastKatec {
                    let decision = RearCameraHoldPolicy.evaluate(
                        anchorX: hold.anchorX, anchorY: hold.anchorY,
                        anchorAt: hold.anchorAt.timeIntervalSinceReferenceDate,
                        currentX: pos.x, currentY: pos.y,
                        now: now.timeIntervalSinceReferenceDate,
                        anchorRoad: hold.roadSignature, currentRoad: roadSignature,
                        locationFresh: freshLocation,
                        locationAge: now.timeIntervalSince(lastLocationAt))
                    if case .hold = decision {
                        sectionActive = false
                        lastSectionLimitKmh = nil
                        sectionProgress = nil
                        alertCandidateKey = "\(hold.key)|rearHold"
                        alertDecrementM = 0
                        alertBaseDistanceM = 0
                        alertBaseSectionRemainM = nil
                        alert = CameraAlert(
                            distanceM: 0,
                            limitKmh: hold.limitKmh,
                            name: hold.name,
                            isOverSpeed: false,
                            isSection: false,
                            sectionAvgSpeedKmh: nil,
                            sectionRemainM: nil,
                            isBackward: true)
                        startAlertTickerIfNeeded()
                        ActiveRouteSafetyFilter.shared.setHasActiveAlert(true)
                        logDiag("카카오 단속 선택: \(hold.name) 0m, 후면 단속 보조 유지(SDK 목록 종료 뒤 같은 도로·신선한 위치)")
                        return
                    }
                    if case .end(let reason) = decision {
                        logDiag("후면 단속 카메라 보조 유지 종료: \(reason)")
                    }
                }
                rearCameraHold = nil
            }
            // 구간 진행 중이었다면 구간이 끝난 것이므로 제한속도 캐시를 비운다.
            // 초입 카메라를 막 지나 구간 객체가 아직 오기 전의 짧은 공백에서는 캐시를 유지한다.
            if sectionActive {
                sectionActive = false
                lastSectionLimitKmh = nil
                sectionProgress = nil
            }
            alert = nil
            alertCandidateKey = ""
            alertDecrementM = 0
            alertBaseSectionRemainM = nil
            stopAlertTicker()
            ActiveRouteSafetyFilter.shared.setHasActiveAlert(false)
            logDiag("카카오 단속 없음: 경로상 \(guideSafeties.count)개·주변 \(aroundSafeties.count)개, 후보 경로 \(guideCandidates.count)·주변 \(aroundCandidates.count)개, 현위치 \(lastKatec == nil ? "없음" : "있음")")
            return
        }
        // 0.8.52: 후면 카메라 기준점(위치·도로·시각)을 기록한다. 다른 카메라나 실제 구간 진행
        // 안내가 잡히면 후면 보조 유지를 비워 다른 경고를 가리지 않게 한다.
        let isRearCamera = !picked.isSection && Self.isBackwardCode(picked.safety.code)
        if isRearCamera {
            if let roadSignature {
                let key = Self.safetyKey(picked.safety)
                if var hold = rearCameraHold, hold.key == key {
                    if !picked.safety.passed {
                        hold.anchorX = lastKatec?.x ?? hold.anchorX
                        hold.anchorY = lastKatec?.y ?? hold.anchorY
                        hold.anchorAt = now
                    }
                    hold.roadSignature = roadSignature
                    if let limit = picked.limitKmh { hold.limitKmh = limit }
                    rearCameraHold = hold
                } else if !picked.safety.passed {
                    let anchor: (x: Double, y: Double) = lastKatec ?? (0, 0)
                    rearCameraHold = RearCameraHold(key: key, roadSignature: roadSignature,
                        name: Self.name(for: picked.safety.code, isSection: false),
                        limitKmh: picked.limitKmh,
                        anchorX: anchor.x, anchorY: anchor.y, anchorAt: now)
                }
            } else {
                rearCameraHold = nil
            }
        } else {
            rearCameraHold = nil
        }
        if picked.safety is KNSafety_Section {
            if let limit = picked.cameraLimitKmh { lastSectionLimitKmh = limit }
        } else if picked.isSection {
            // 0.8.52: 구간 시작·종점 카메라는 진행 객체가 아니므로 구간 진행 상태를 켜지 않는다.
            if let limit = picked.cameraLimitKmh { lastSectionLimitKmh = limit }
            sectionActive = false
            sectionProgress = nil
        } else {
            sectionActive = false
            lastSectionLimitKmh = nil
            sectionProgress = nil
        }
        var sectionDetail = ""
        if picked.isSectionInProgress {
            let avgText = picked.sectionAvg.map { String($0) } ?? "미확인"
            let avgSource = picked.sectionAvg == nil ? "미확인" : (picked.sectionAvgOwn ? "자체계산" : "SDK")
            let remainText = picked.sectionRemain.map { "\($0)m" } ?? "미확인"
            let ownText = sectionOwnAverage.map { " · 자체평균 \($0)km/h" } ?? ""
            sectionDetail = " · 잔여 \(remainText) · 평균 \(avgText)(\(avgSource))\(ownText)"
        }
        logDiag("카카오 단속 선택: \(Self.name(for: picked.safety.code, isSection: picked.isSection)) \(Int(picked.distance))m, 후보 경로 \(guideCandidates.count)·주변 \(aroundCandidates.count)개\(sectionDetail)")
        // 후면 단속: 뒤에서 찍는 카메라. 구간 단속으로 인식된 카메라(isSection)는
        // 구간 아이콘이 우선이라 후면 표시를 켜지 않는다.
        let isBackward = !picked.isSection && Self.isBackwardCode(picked.safety.code)
        // 5Hz 속도 기반 보간 기준 맞춤(0.7.109).
        let pickedKey = "\(Self.safetyKey(picked.safety))|\(picked.isSection ? "section" : "camera")"
        if pickedKey != alertCandidateKey {
            // 다른 카메라·구간으로 바뀌면 차감을 새로 시작한다.
            alertCandidateKey = pickedKey
            alertDecrementM = 0
        } else {
            switch resync {
            case .position:
                alertDecrementM = 0
            case .sdk:
                // 구간단속은 SDK가 새 remainDist를 줘서 기준 거리가 실제로 바뀐 경우에만 다시 잡는다.
                if picked.safety is KNSafety_Section, picked.distance != alertBaseDistanceM {
                    alertDecrementM = 0
                }
            case .none:
                break
            }
        }
        alertBaseDistanceM = picked.distance
        alertBaseSectionRemainM = picked.sectionRemain
        let displayDistance = max(0, picked.distance - alertDecrementM)
        let displaySectionRemain = picked.sectionRemain.map {
            max(0, Int((Double($0) - alertDecrementM).rounded()))
        }
        alert = CameraAlert(
            distanceM: displayDistance,
            limitKmh: picked.limitKmh,
            name: Self.name(for: picked.safety.code, isSection: picked.isSection),
            isOverSpeed: picked.onViolation,
            // 0.7.130: 초입 진입 전에는 일반 단속 이미지, 구간에 진입해 진행 중일 때만 구간단속 이미지.
            // 0.8.52: 실제 진행 객체(KNSafety_Section)가 있을 때만 구간 진행으로 표시한다.
            isSection: picked.isSectionInProgress,
            sectionAvgSpeedKmh: picked.sectionAvg,
            sectionRemainM: displaySectionRemain,
            isBackward: isBackward
        )
        startAlertTickerIfNeeded()
        ActiveRouteSafetyFilter.shared.setHasActiveAlert(true)
        // 카메라 접근 멘트는 카카오 SDK 음성 안내가 담당한다.
        // 과속 경고음은 SDK(.alert)를 차단하고 설정 퍼센트 단일 판정
        // (OverSpeedWarning)의 앱 비프로 낸다(0.7.135).
    }

    /// 구간단속 원본 남은 거리(didUpdateSafetyGuide)를 보간 상태와 맞춘다.
    /// - 새 구간(키 변경)이면 현재 위치를 기준점으로 남은 거리를 새로 잡는다.
    /// - 같은 구간이면 원본이 크게 바뀐 경우에만 기준점을 다시 잡고,
    ///   그 밖에는 남은 거리가 늘어나지(역주행) 않도록 내려가는 쪽만 반영한다.
    private func syncSectionProgress(key: String, rawRemainM: Double) -> Double {
        if var progress = sectionProgress, progress.key == key {
            if abs(rawRemainM - progress.rawRemainM) >= Self.sectionProgressRebaseM {
                progress.rawRemainM = rawRemainM
                progress.anchorRemainM = rawRemainM
                progress.anchorKatec = lastKatec
                progress.traveledM = 0
            } else {
                progress.rawRemainM = rawRemainM
                if progress.anchorKatec == nil { progress.anchorKatec = lastKatec }
                // 지금 표시값(anchorRemainM - traveledM)이 새 원본보다 커지지 않게만 맞춘다.
                progress.anchorRemainM = min(progress.anchorRemainM, rawRemainM + progress.traveledM)
            }
            sectionProgress = progress
            return progress.remainM
        }
        sectionProgress = SectionProgress(key: key, rawRemainM: rawRemainM,
                                          anchorRemainM: rawRemainM,
                                          anchorKatec: lastKatec, traveledM: 0)
        return rawRemainM
    }

    /// 위치 안내(didUpdate aLocationGuide)가 올 때마다 이동 거리를 구간단속 남은 거리에서 차감한다.
    private func advanceSectionProgress(from previous: (x: Double, y: Double),
                                        to current: (x: Double, y: Double)) {
        guard var progress = sectionProgress else { return }
        let moved = hypot(current.x - previous.x, current.y - previous.y)
        guard moved > 0 else { return }
        progress.traveledM = min(progress.anchorRemainM, progress.traveledM + moved)
        sectionProgress = progress
    }

    // MARK: 단속 거리 0.2초(5Hz) 표시 보간

    /// alert가 떠 있는 동안 0.2초마다 표시 거리를 줄이는 타이머를 시작한다.
    /// 0.7.144: 매 틱 새 Task를 만들지 않고 메인 런루프에서 MainActor 작업을 바로 호출한다.
    private func startAlertTickerIfNeeded() {
        guard alertTicker == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.tickAlertDisplay() }
            } else {
                Task { @MainActor in self?.tickAlertDisplay() }
            }
        }
        // 허용 오차를 줘서 시스템이 웨이크업을 합칠 수 있게 한다(차감량은 실제 경과 시간으로 누적).
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        alertTicker = timer
        alertTickAt = Date()
    }

    private func stopAlertTicker() {
        alertTicker?.invalidate()
        alertTicker = nil
        alertDecrementM = 0
    }

    /// 최신 속도(테슬라 BLE 연결 시 차량 실시간 속도 우선, 미연결 시 폰 GPS 속도)로
    /// 0.2초 동안 이동한 거리만큼 화면 표시용 단속 거리·구간단속 남은 거리를 줄인다.
    /// 1km/h 이하 정차 중에는 줄이지 않는다.
    private func tickAlertDisplay() {
        let now = Date()
        let dt = min(max(now.timeIntervalSince(alertTickAt), 0), 0.5)
        alertTickAt = now
        guard var next = alert else {
            stopAlertTicker()
            return
        }
        let speed = DriveLiveState.shared.interpolationSpeedKmh ?? 0
        guard speed > 1 else { return }
        let delta = dt * speed / 3.6
        guard delta > 0 else { return }
        alertDecrementM += delta
        next.distanceM = max(0, alertBaseDistanceM - alertDecrementM)
        if let baseRemain = alertBaseSectionRemainM {
            next.sectionRemainM = max(0, Int((Double(baseRemain) - alertDecrementM).rounded()))
        }
        // 표시 거리(미터·구간 남은 거리)가 그대로면 다시 대입하지 않는다(0.7.164).
        // 차감량은 alertDecrementM에 누적되므로 다음 틱에 잃지 않는다.
        if let current = alert,
           Int(current.distanceM.rounded()) == Int(next.distanceM.rounded()),
           current.sectionRemainM == next.sectionRemainM {
            return
        }
        alert = next
    }

    /// 지금 도로가 고속도로(또는 자동차전용도로·도시고속도로)인지(0.7.130).
    /// 경로상 도로 종별(KNRoadType_Highway == 0) 또는 도로명에 "고속" 포함이면 고속도로로 본다.
    private func currentRoadIsHighway() -> Bool {
        if (currentRoadType?.rawValue ?? -1) == 0 { return true }
        if let name = currentRoadName, name.contains("고속") { return true }
        return false
    }

    /// 현재 도로 종별을 단속 필터 스냅샷에 반영한다.
    private func refreshRoadSnapshot() {
        let roadIsHighway = currentRoadIsHighway()
        if isOnHighway != roadIsHighway { isOnHighway = roadIsHighway }
        ActiveRouteSafetyFilter.shared.updateRoad(isHighway: roadIsHighway)
    }

    /// 화면 단속 목록과 음성 필터가 같은 카메라를 같은 키로 맞추기 위한 키(코드+좌표).
    nonisolated static func safetyKey(_ safety: KNSafety) -> String {
        "\(safety.code)|\(Int(safety.location.pos.x))|\(Int(safety.location.pos.y))"
    }

    /// 실제 주행 경로선(routePoints)에서 75m 넘게 벗어난 단속 카메라인지.
    /// 목적지 없는 안전운행 모드가 진출 램프·옆길 카메라를 본선 단속으로 안내하지 않게 한다.
    /// 구간단속(시점·종점·구간 객체)은 진행 중 대표 좌표가 실제 위치와 달라 제외한다.
    nonisolated static func isOffRouteSafety(_ safety: KNSafety) -> Bool {
        if safety is KNSafety_Section { return false }
        if isSectionCode(safety.code) { return false }
        let pos = safety.location.pos
        return ActiveRouteSafetyFilter.shared.isOffRoute(katecX: pos.x, katecY: pos.y)
    }

    /// 같은 진단이 반복되면 30초에 한 번만 남긴다.
    private func logDiag(_ text: String) {
        let now = Date()
        guard text != lastDiagText || now.timeIntervalSince(lastDiagAt) > 30 else { return }
        lastDiagText = text
        lastDiagAt = now
        onLog?("진단: \(text)")
    }

    // MARK: 코드 구분

    /// 시설·화물 제한 안내 코드(높이제한·중량제한·과적·적재불량·노후경유차 운행제한).
    /// 승용차 주행과 상관없는 안내라 `voiceFacility`(기본 꺼짐) 항목으로 따로 분리한다.
    nonisolated static func isFacilityCode(_ code: KNSafetyCode) -> Bool {
        switch code {
        case .heightLimitPos,
             .weightLimitPos,
             .overloadViolationCamera,
             .cargoViolationCamera,
             .oldDieselCamera:
            return true
        default:
            return false
        }
    }

    /// 주행 중 화면 단속 배지로 띄울 카메라인지.
    /// 과속·신호·구간·후면·버스전용차로 같은 승용차 단속만 남긴다.
    /// 끼어들기 단속(.cutInViolationCamera)과 진로변경 구간단속(landChange…)은 띄우지 않는다.
    nonisolated static func isDrivingCameraCode(_ code: KNSafetyCode) -> Bool {
        switch code {
        case .heightLimitPos,
             .weightLimitPos,
             .overloadViolationCamera,
             .cargoViolationCamera,
             .oldDieselCamera,
             .parkingViolationCamera,
             .trafficColectionCamera,
             .cutInViolationCamera,
             .landChangeViolationSectionInCamera,
             .landChangeViolationSectionOutCamera:
            return false
        default:
            return true
        }
    }

    /// 구간단속 관련 코드(시점·종점·구간 전체).
    nonisolated static func isSectionCode(_ code: KNSafetyCode) -> Bool {
        switch code {
        case .speedViolationSectionInCamera,
             .speedViolationSectionOutCamera,
             .speedViolationSection,
             .speedViolationSectionInBackwardCamera,
             .speedViolationSectionOutBackwardCamera,
             .speedViolationSectionInOnlyCamera,
             .speedViolationSectionOutOnlyCamera,
             .speedViolationSectionHalf,
             .speedViolationSectionInOnlyBackwardCamera,
             .speedViolationSectionOutOnlyBackwardCamera:
            return true
        default:
            return false
        }
    }

    /// 구간단속 시작(시점) 카메라 코드인지(0.8.52). 실제 진입 확인과 점 카메라 구분에 쓴다.
    nonisolated static func isSectionStartCode(_ code: KNSafetyCode) -> Bool {
        switch code {
        case .speedViolationSectionInCamera,
             .speedViolationSectionInBackwardCamera,
             .speedViolationSectionInOnlyCamera,
             .speedViolationSectionInOnlyBackwardCamera:
            return true
        default:
            return false
        }
    }

    /// 속도단속·구간단속 코드인지. safety·alram 음성 안내를 속도단속만 남기는 데 쓴다.
    /// 고정/이동식/박스형/후면/신호+과속/차로+과속/버스전용차로+과속과 구간단속 전체가 해당한다.
    nonisolated static func isSpeedEnforcementCode(_ code: KNSafetyCode) -> Bool {
        switch code {
        case .speedViolationCamera,
             .movableSpeedViolationCamera,
             .boxedSpeedViolationCamera,
             .speedViolationBackwardCamera,
             .signalAndSpeedViolationCamera,
             .signalAndSpeedViolationBackwardCamera,
             .laneAndSpeedViolationCamera,
             .buslaneAndSpeedViolationCamera,
             .violationCamera:
            return true
        default:
            return isSectionCode(code)
        }
    }

    /// 뒤에서 찍는(후면) 단속 카메라 코드.
    private static func isBackwardCode(_ code: KNSafetyCode) -> Bool {
        switch code {
        case .speedViolationBackwardCamera,
             .signalAndSpeedViolationBackwardCamera,
             .speedViolationSectionInBackwardCamera,
             .speedViolationSectionInOnlyBackwardCamera,
             .speedViolationSectionOutBackwardCamera,
             .speedViolationSectionOutOnlyBackwardCamera:
            return true
        default:
            return false
        }
    }

    /// 안내 이름. 구간 단속으로 인식된 카메라(isSection)는 구간 이름을 우선한다.
    private static func name(for code: KNSafetyCode, isSection: Bool) -> String {
        if isSection {
            switch code {
            case .speedViolationSectionOutCamera, .speedViolationSectionOutBackwardCamera,
                 .speedViolationSectionOutOnlyCamera, .speedViolationSectionOutOnlyBackwardCamera,
                 .landChangeViolationSectionOutCamera:
                return "구간단속 종료"
            case .speedViolationSection, .speedViolationSectionHalf:
                return "구간단속 구간"
            default:
                return "구간단속 시작"
            }
        }
        let backward = isBackwardCode(code)
        switch code {
        case .movableSpeedViolationCamera:
            return "이동식 과속단속 카메라"
        case .signalAndSpeedViolationCamera, .laneAndSpeedViolationCamera,
             .signalAndSpeedViolationBackwardCamera:
            return backward ? "후면 신호·과속단속 카메라" : "신호·과속단속 카메라"
        case .speedViolationCamera, .boxedSpeedViolationCamera,
             .speedViolationBackwardCamera,
             .speedViolationSectionInCamera, .speedViolationSectionInBackwardCamera,
             .speedViolationSectionInOnlyCamera, .speedViolationSectionInOnlyBackwardCamera,
             .speedViolationSectionOutCamera, .speedViolationSectionOutBackwardCamera,
             .speedViolationSectionOutOnlyCamera, .speedViolationSectionOutOnlyBackwardCamera,
             .landChangeViolationSectionInCamera, .landChangeViolationSectionOutCamera,
             .speedViolationSection, .speedViolationSectionHalf:
            return backward ? "후면 과속단속 카메라" : "과속단속 카메라"
        default:
            return backward ? "후면 단속 카메라" : "단속 카메라"
        }
    }
}
#else
/// KNSDK를 못 불러온 빌드용 스텁.
@MainActor
final class KakaoSafetyService: ObservableObject {
    static let shared = KakaoSafetyService()
    @Published var alert: CameraAlert?
    @Published var statusText = ""
    @Published var isGuiding = false
    var isNaviModeActive = false
    @Published var junctionImage: UIImage?
    @Published var laneInfos: [RouteLaneInfo] = []
    /// KNSDK를 못 불러온 빌드에서는 SDK 경로 안내가 없으므로 항상 nil(REST 안내로 폴백).
    @Published private(set) var sdkGuide: SdkRouteGuide?
    @Published var naviRoutePrompt: NaviPlacePrompt?
    var onLog: ((String) -> Void)?
    var onSdkGuideEnded: (() -> Void)?
    func startIfNeeded(nativeKey: String) {}
    func noteInitializedExternally(key: String) {}
    func stop() {}
    func setVehicleConnected(_ connected: Bool) {}
    func handoffRoadEvidence(_ name: String, lat: Double, lon: Double, gpsTimestamp: Date, now: Date)
        -> (matched: Bool, receiptOffset: Double?, receiptAge: Double?, distance: Double?) { (false, nil, nil, nil) }
    var hasActiveTripDestination: Bool { false }
    func setTripDestination(name: String, latitude: Double, longitude: Double,
                            sessionKey: String? = nil, suppressStartGuide: Bool = false) {}
    func clearTripDestination() {}
    func presentNaviPlacePrompt(place: DestinationPlace, suggestedRole: NaviPlaceRole,
                                kind: StopKind = .place) {}
    func finishNaviPrompt() {}
    func cancelNaviRouteChange() {}
    func syncNaviTrip(goal: DestinationPlace, vias: [DestinationPlace], reason: String,
                      sessionKey: String? = nil) {}
}
#endif
