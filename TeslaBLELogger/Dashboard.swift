import SwiftUI
import UIKit
import CoreLocation
#if canImport(ActivityKit)
import ActivityKit
#endif

#if canImport(ActivityKit)
/// 다른 앱 위 표시(Live Activity) 관리자.
/// 예전에는 DashboardView 구조체 안에 있어서 화면이 다시 그려질 때마다
/// activity 참조가 끊길 수 있었고, P에서는 시작 자체를 안 했으며,
/// 시작 실패를 try?로 조용히 버려서 이유를 알 수 없었다.
/// 이제 싱글턴으로 두고 목적지 전송 성공/주행 시작 양쪽에서 시작을 시도하며,
/// 실패 이유는 로그와 설정 화면 상태에 남긴다.
@MainActor
final class LiveActivityManager: ObservableObject {
    static let shared = LiveActivityManager()
    @Published private(set) var statusText = "아직 시작 안 함"
    var onLog: ((String) -> Void)?
    /// 도착 예정 시각 표시 형식. 0.7.139: 매 갱신마다 새로 만들지 않고 한 번만 만든다.
    private static let arrivalFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private var activity: Activity<DriveLogActivityAttributes>?
    private var lastUpdate: Date = .distantPast
    private var lastAlertKey = ""
    private var lastState: DriveLogActivityAttributes.ContentState?
    private var destinationName = ""
    private var parkedSince: Date?
    /// 차가 마지막으로 목적지를 들고 있던 시각. 차에서 목적지가 사라졌는지(도착·안내 종료)를
    /// 판단해 잠금화면 목적지를 지우는 데 쓴다. 앱 화면이 다른 탭·백그라운드에 있어도
    /// AppModel이 매 샘플마다 update를 불러 주므로 여기서 스스로 맞춘다.
    private var carDestinationSeenAt: Date?
    /// 차 목적지가 비어 보이기 시작한 시각(한두 샘플만 비는 경우를 넘기려고).
    private var carDestinationMissingSince: Date?
    /// 목적지를 보낸 시각. 보낸 직후에는 차가 아직 이전 목적지를 들고 있을 수 있어,
    /// 잠금화면 목적지 이름을 차 값으로 바로 덮어쓰지 않는다.
    private var sentAt: Date?
    private var lastLoggedBlock = ""

    /// 잠금화면에 목적지(또는 안내 문구)가 떠 있는지. 불필요한 갱신·정리를 건너뛰는 데 쓴다.
    var hasDestination: Bool {
        !destinationName.isEmpty
            || !(lastState?.destination ?? "").isEmpty
            || !(lastState?.nextGuidance ?? "").isEmpty
    }

    private func log(_ message: String) { onLog?(message) }
    private func logBlockOnce(_ key: String, _ message: String) {
        if statusText != message { statusText = message }
        guard lastLoggedBlock != key else { return }
        lastLoggedBlock = key
        log("라이브 액티비티: \(message)")
    }

    /// 목적지 전송 성공·설정 테스트처럼 앱이 앞에 있을 때 시작한다.
    /// Live Activity는 백그라운드에서 새로 시작할 수 없어서 이 시점이 중요하다.
    func start(destination: String, sample: VehicleSample?, reason: String) {
        if !destination.isEmpty { destinationName = destination }
        parkedSince = nil
        // 새 목적지를 보냈으니 차 목적지 관측도 새로 시작한다.
        carDestinationSeenAt = nil
        carDestinationMissingSince = nil
        sentAt = Date()
        var state = lastState ?? DriveLogActivityAttributes.ContentState(
            speedKmh: 0, gear: "-", batteryPercent: 0, rangeKm: 0,
            destination: destinationName, minutesToArrival: 0, kmToArrival: 0,
            speedLimitKmh: 0)
        if let sample { state = merged(state: state, sample: sample) }
        if !destinationName.isEmpty { state.destination = destinationName }
        ensure(state: state, reason: reason, force: true)
    }

    func update(sample: VehicleSample, guide: RouteGuide?, camera: CameraAlert?) {
        // 차가 목적지를 들고 있으면 잠금화면 목적지는 차 기준으로 맞춘다.
        // (앱이 보낸 이름과 달라도, 지금 실제로 안내 중인 목적지가 맞다)
        if let guide, !guide.destinationName.isEmpty {
            destinationName = guide.destinationName
        } else if let route = sample.routeDestination,
                  !route.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  sentAt.map({ Date().timeIntervalSince($0) >= Self.destinationAdoptGrace }) ?? true {
            destinationName = route
        }
        // 차가 목적지를 들고 있다가(한 번이라도 확인) 유예 뒤에 사라졌으면(도착·안내 종료)
        // 잠금화면에 남은 목적지·안내 문구도 바로 지운다. 앱 화면이 떠 있지 않아도
        // 여기서 매 샘플 확인하므로, 예전 목적지가 잠금화면에 남지 않는다.
        if updateCarDestinationObservation(sample: sample) {
            clearDestination(reason: "차 목적지 사라짐")
            return
        }
        var state = merged(state: lastState, sample: sample)
        // 제한속도 표시는 단속 카메라의 제한속도만 쓴다(카메라가 없으면 비운다).
        state.speedLimitKmh = camera?.limitKmh ?? 0
        if let guide {
            state.destination = guide.destinationName
            state.minutesToArrival = Int(guide.durationSec / 60)
            state.kmToArrival = guide.remainingM / 1000
            state.nextGuidance = guide.nextGuidance
            state.nextDistanceM = Int(guide.nextDistanceM)
            state.arrivalTimeText = Self.arrivalFormatter.string(from: Date().addingTimeInterval(guide.durationSec))
        }
        if let camera {
            state.cameraName = camera.name
            // 0.8.52: 구간단속은 실제 진행 객체의 잔여거리만 싣는다. 미확인이면 0(위젯에서 거리 배지 숨김).
            state.cameraDistanceM = camera.isSection ? (camera.sectionRemainM ?? 0) : Int(camera.distanceM)
            state.cameraLimitKmh = camera.limitKmh ?? 0
            state.cameraOverSpeed = camera.isOverSpeed
            state.cameraIsSection = camera.isSection
            state.cameraIsBackward = camera.isBackward
            state.cameraSectionAvgKmh = camera.sectionAvgSpeedKmh ?? 0
            state.cameraSectionRemainM = camera.sectionRemainM ?? 0
        } else {
            // 단속 배지가 꺼졌으면 목적지 유무(guide)와 관계없이 잠금화면의 단속 표시도 비운다(0.7.119).
            // 전에는 guide != nil일 때만 지워서, 목적지 없이 달리다 카메라가 지나간 뒤
            // 잠금화면에 마지막 단속 카메라(30 · 360m · 과속단속 카메라)가 계속 남았다.
            state.cameraName = ""; state.cameraDistanceM = 0
            state.cameraLimitKmh = 0; state.cameraOverSpeed = false
            state.cameraIsSection = false; state.cameraIsBackward = false
            state.cameraSectionAvgKmh = 0
            state.cameraSectionRemainM = 0
        }
        if !destinationName.isEmpty, state.destination.isEmpty {
            state.destination = destinationName
        }
        // 방어: 앱 쪽 안내가 끝났거나(만료·안내 종료) 목적지가 없는데 예전 안내 문구·
        // 도착 시각·남은 거리가 lastState에 남아 잠금화면에 계속 보이는 일을 막는다.
        // 차가 알려 주는 목적지(routeDestination)가 있으면 destinationName이 채워지므로
        // 여기서는 지우지 않는다.
        if guide == nil, destinationName.isEmpty {
            state.nextGuidance = ""
            state.nextDistanceM = 0
            state.arrivalTimeText = ""
            state.minutesToArrival = 0
            state.kmToArrival = 0
        }

        if sample.gear == .park {
            // 목적지가 있으면 P에서도 바로 지우지 않는다. 전송 직후 홈으로 나가도
            // 떠 있어야 하고, 5분 이상 주차하면 그때 종료한다.
            if destinationName.isEmpty {
                end(reason: "P·목적지 없음")
            } else {
                if parkedSince == nil { parkedSince = Date() }
                if let parkedSince, Date().timeIntervalSince(parkedSince) >= 300 {
                    destinationName = ""
                    end(reason: "P 5분 경과")
                    return
                }
                ensure(state: state, reason: "목적지 유지 중", force: false)
            }
            return
        }
        if sample.gear.isDriving { parkedSince = nil }
        // Live Activity 갱신 예산 보호: 평소 4초 간격, 단속 경고 변화는 즉시.
        let alertKey = "\(state.cameraName)|\(state.cameraOverSpeed)|\(state.cameraIsSection)|\(state.cameraIsBackward)|\(state.cameraSectionAvgKmh)|\(state.nextGuidance)"
        let urgent = alertKey != lastAlertKey
        guard activity == nil || urgent || Date().timeIntervalSince(lastUpdate) >= 4 else { return }
        lastAlertKey = alertKey
        ensure(state: state, reason: sample.gear.isDriving ? "주행 중" : "차량 데이터", force: activity == nil)
    }

    private func merged(state: DriveLogActivityAttributes.ContentState?,
                        sample: VehicleSample) -> DriveLogActivityAttributes.ContentState {
        var state = state ?? DriveLogActivityAttributes.ContentState(
            speedKmh: 0, gear: "-", batteryPercent: 0, rangeKm: 0,
            destination: "", minutesToArrival: 0, kmToArrival: 0, speedLimitKmh: 0)
        state.speedKmh = Int(DriveLiveState.shared.displaySpeedKmh ?? sample.speedKmh
                             ?? Double(state.speedKmh))
        if sample.gear != .unknown { state.gear = sample.gear.label }
        if let battery = sample.batteryPercent { state.batteryPercent = battery }
        if let range = sample.rangeKm { state.rangeKm = Int(range) }
        if state.destination.isEmpty, let route = sample.routeDestination {
            state.destination = route
        }
        if let minutes = sample.routeMinutesToArrival { state.minutesToArrival = Int(minutes) }
        if let km = sample.routeKmToArrival { state.kmToArrival = km }
        return state
    }

    /// 차 목적지 관측을 갱신하고, 차에서 목적지가 사라져 잠금화면 목적지를 지워야 하면 true.
    /// 차가 activeRouteDestination을 아예 주지 않는 경우(한 번도 확인 못 함)와
    /// 주행 데이터를 못 받은 샘플(기어 unknown)로는 끄지 않는다.
    private func updateCarDestinationObservation(sample: VehicleSample) -> Bool {
        let now = Date()
        if let route = sample.routeDestination,
           !route.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            carDestinationSeenAt = now
            carDestinationMissingSince = nil
            return false
        }
        guard sample.driveStateFresh, sample.gear != .unknown, let seenAt = carDestinationSeenAt, hasDestination else {
            return false
        }
        if carDestinationMissingSince == nil { carDestinationMissingSince = now }
        guard now.timeIntervalSince(seenAt) >= Self.carDestinationGrace,
              let missingSince = carDestinationMissingSince,
              now.timeIntervalSince(missingSince) >= Self.carDestinationMissingGrace else {
            return false
        }
        carDestinationSeenAt = nil
        carDestinationMissingSince = nil
        return true
    }

    /// 차 목적지가 사라졌다고 보기까지 기다리는 시간(목적지를 보낸 직후 반영 지연 고려).
    private static let carDestinationGrace: TimeInterval = 30
    /// 목적지를 보낸 직후 이 시간 동안은 잠금화면 목적지 이름을 앱이 보낸 이름으로 둔다
    /// (차가 아직 이전 목적지를 들고 있어도 방금 보낸 목적지가 보이게).
    private static let destinationAdoptGrace: TimeInterval = 30
    /// 차 목적지가 비어 보여도 이 시간까지는 기다린다(한두 샘플 공백으로 끄지 않기).
    private static let carDestinationMissingGrace: TimeInterval = 10

    private func ensure(state: DriveLogActivityAttributes.ContentState, reason: String, force: Bool) {
        guard #available(iOS 16.1, *) else {
            logBlockOnce("ios", "iOS 16.1 이상에서만 표시돼요")
            return
        }
        // 앱 재실행·화면 재생성 뒤에도 이미 떠 있는 활동을 이어받는다.
        if activity == nil {
            activity = Activity<DriveLogActivityAttributes>.activities.first {
                $0.activityState == .active || $0.activityState == .stale
            }
            if activity != nil { log("라이브 액티비티: 기존 표시 이어받음") }
        }
        lastState = state
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(15 * 60))
        if let activity {
            lastUpdate = Date()
            Task { await activity.update(content) }
            let text = "표시 중 (\(reason))"
            if statusText != text { statusText = text }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            logBlockOnce("disabled", "실시간 현황이 꺼져 있어요. 설정 > 드라이브로그 > 실시간 현황을 허용해 주세요")
            return
        }
        guard UIApplication.shared.applicationState == .active else {
            logBlockOnce("background", "백그라운드에서는 새로 시작할 수 없어요. 앱을 연 상태에서 목적지를 보내면 시작돼요")
            return
        }
        do {
            activity = try Activity.request(
                attributes: DriveLogActivityAttributes(title: "드라이브로그"),
                content: content)
            lastUpdate = Date()
            lastLoggedBlock = ""
            statusText = "표시 중 (\(reason))"
            log("라이브 액티비티: 시작 성공 (\(reason))")
        } catch {
            logBlockOnce("request-\(error.localizedDescription)",
                         "시작 실패: \(error.localizedDescription)")
        }
    }

    /// 앱 화면에서 목적지 안내를 접거나 끝냈을 때 잠금화면 표시에 남은 목적지 흔적을
    /// 함께 지운다. 화면은 안내를 지웠는데 라이브 액티비티에만 예전 목적지·안내 문구가
    /// 남아 엇갈리던 문제를 막는다.
    /// 주차(P) 중이거나 목적지 없이 유지할 필요가 없으면 활동 자체를 바로 종료한다.
    /// 이미 지워진 상태로 다시 불러도(매 샘플 정리) 같은 갱신을 되풀이하지 않는다.
    func clearDestination(reason: String = "목적지 안내 종료") {
        let wasParked = lastState?.gear == "P" || parkedSince != nil
        let hadDestination = hasDestination
        destinationName = ""
        parkedSince = nil
        lastAlertKey = ""
        guard var state = lastState else {
            // 표시 중인데 기억한 상태가 없으면 어중간하게 두지 않고 종료한다.
            if activity != nil { end(reason: reason) }
            return
        }
        // 지울 목적지가 없고 활동도 이미 없으면 아무 일도 하지 않는다.
        guard hadDestination || activity != nil else { return }
        state.destination = ""
        state.nextGuidance = ""
        state.nextDistanceM = 0
        state.arrivalTimeText = ""
        state.minutesToArrival = 0
        state.kmToArrival = 0
        lastState = state
        guard activity != nil else { return }
        if wasParked {
            end(reason: reason)
        } else {
            // 주행 중이면 속도·배터리는 계속 보여 주되 목적지 안내만 비운다.
            ensure(state: state, reason: reason, force: true)
        }
    }

    /// 잠금화면 Live Activity를 OS에 남아 있는 것까지 전부 즉시 종료한다(0.7.122).
    /// 메모리의 self.activity만 종료하면 앱 재시작·BLE 단절·기록 중지 뒤 OS에 남은
    /// 활동(옛 목적지·주행 카드)이 잠금화면에 계속 남으므로, 남아 있는 활성/stale 활동을
    /// 모두 end(.immediate)하고 목적지·단속 관련 기억 상태도 초기화한다.
    func end(reason: String) {
        let targets = Activity<DriveLogActivityAttributes>.activities
        let remembered = activity != nil || !targets.isEmpty
        for act in targets {
            Task { await act.end(nil, dismissalPolicy: .immediate) }
        }
        if let activity, !targets.contains(where: { $0.id == activity.id }) {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        self.activity = nil
        lastState = nil
        destinationName = ""
        parkedSince = nil
        carDestinationSeenAt = nil
        carDestinationMissingSince = nil
        sentAt = nil
        lastAlertKey = ""
        if remembered {
            statusText = "종료됨 (\(reason))"
            log("라이브 액티비티: 종료 (\(reason))")
        }
    }
}
#endif

// MARK: - 주행 탭 (시안 3: 속도 게이지 · 목적지 안내 · 배터리)

/// 주행 화면을 보는 동안 아이폰 자동 잠금으로 화면이 어두워지지 않게 한다.
/// 0.7.40까지는 isIdleTimerDisabled를 두는 곳이 없어, 아이폰 자동 잠금 시간이
/// 지나면 주행 중에 화면이 꺼졌다. 대시보드가 화면에 떠 있고 앱이 포그라운드일
/// 때만 켜고, 다른 탭·화면으로 옮겨 가거나 백그라운드로 내려가면 바로 되돌린다.
@MainActor
final class ScreenAwakeController {
    static let shared = ScreenAwakeController()

    private var dashboardVisible = false
    /// 내비 탭(NaviTabView)이 화면에 떠 있는지(0.7.144). 주행·내비 어느 쪽이 보여도 화면이 꺼지지 않게 한다.
    private var naviVisible = false
    private var foreground = true

    func setDashboardVisible(_ visible: Bool) {
        dashboardVisible = visible
        apply()
    }

    func setNaviVisible(_ visible: Bool) {
        naviVisible = visible
        apply()
    }

    func setForeground(_ isForeground: Bool) {
        foreground = isForeground
        apply()
    }

    private func apply() {
        #if canImport(UIKit)
        let disable = (dashboardVisible || naviVisible) && foreground
        guard UIApplication.shared.isIdleTimerDisabled != disable else { return }
        UIApplication.shared.isIdleTimerDisabled = disable
        #endif
    }
}

/// 경로 상세 필터 결과(선택된 항목 id 순서) 캐시 상자(0.7.185).
/// 뷰 본문 계산 중 값을 바꿔도 화면 갱신을 일으키지 않게 참조 타입으로 둔다.
private final class DetailTimelineCache {
    var key = ""
    var ids: [String] = []
}

/// 차에서 직접 지정한 목적지(차 목적지 문자열)를 자동으로 받아 안내하기 위한 상태(0.8.9).
/// 참조 타입이라 샘플마다 갱신해도 화면 갱신을 일으키지 않는다.
private final class CarDestinationAdoptState {
    /// 다른 목적지로 보이는 차 목적지 문자열과 처음 본 시각(반영 지연·일시 값 거르기).
    var pendingRaw = ""
    var pendingKey = ""
    var pendingSince: Date?
    /// 마지막으로 자동 수신을 시도한 문자열과 시각.
    var lastAttemptKey = ""
    var lastAttemptAt: Date?
    /// 검색 결과가 없거나 모호했던 문자열과 시각. 같은 이름은 이 간격 동안 다시 시도하지 않는다.
    var failedKey = ""
    var failedAt: Date?
    /// 지금 카카오 검색 중인 문자열(중복 요청 방지).
    var resolvingKey = ""
    /// 같은 로그를 매 샘플 되풀이하지 않게 마지막 문구와 시각을 기억한다.
    var lastLogKey = ""
    var lastLogAt: Date?
    /// 차 목적지 문자열이 이만큼 유지돼야 차에서 지정한 새 목적지로 본다(이전 값 잔상 방지).
    static let settleSeconds: TimeInterval = 1.5
    /// 검색 결과가 없거나 모호했던 이름의 재시도 금지 간격(초).
    static let failureCooldown: TimeInterval = 10 * 60
}

/// 과속 경고 붉은 면광(0.8.9, 시안 1).
/// 목적지 바 아래부터 배터리 행 위까지 좌우 화면 끝까지 닿는 구역에, 테두리 없이 사방이 부드럽게
/// 번지는 붉은 면광을 깐다. 가운데까지 은은하게 퍼지되 속도 숫자·기어·단속 표지판의 가독성을
/// 해치지 않도록 뒤쪽 레이어에 깔고, 번쩍임은 바깥쪽 opacity 펄스로 조절한다.
private struct OverSpeedGlowBackdrop: View {
    var body: some View {
        Rectangle()
            .fill(
                RadialGradient(
                    gradient: Gradient(stops: [
                        .init(color: DriveTheme.red.opacity(0.46), location: 0.0),
                        .init(color: DriveTheme.red.opacity(0.56), location: 0.55),
                        .init(color: DriveTheme.red.opacity(0.72), location: 1.0),
                    ]),
                    center: .center,
                    startRadius: 16,
                    endRadius: 300
                )
            )
            .mask(
                // 사방 가장자리를 부드럽게 거두는 페더 마스크(둥근 사각을 블러).
                // 좌우는 화면 끝까지 이어지고, 위아래는 이웃(목적지 바·배터리 행) 앞에서 사그라든다.
                RoundedRectangle(cornerRadius: 40, style: .continuous)
                    .fill(Color.white)
                    .padding(.horizontal, -4)
                    .padding(.vertical, 12)
                    .blur(radius: 20)
            )
            .clipped()
            .allowsHitTesting(false)
    }
}

struct DashboardView: View {
    @EnvironmentObject var model: AppModel
    /// 앱이 앞에 있는 동안만 자동 잠금을 막기 위해 본다.
    @Environment(\.scenePhase) private var scenePhase
    // 단속 안내는 AppModel이 샘플마다 구동하는 카카오 안전운행 공유 인스턴스를 본다.
    // (백그라운드 PiP 갱신이 대시보드 뷰에 의존하지 않게 하기 위함)
    @ObservedObject private var kakaoSafety = KakaoSafetyService.shared
    /// 과속 깜빡임은 경고음과 같은 단일 판정(설정 퍼센트)을 본다(0.7.135).
    @ObservedObject private var overSpeedWarning = OverSpeedWarning.shared
    /// 속도계도 PiP와 같은 공유 상태(GPS 우선 속도)를 본다.
    @ObservedObject private var liveState = DriveLiveState.shared
    /// PiP도 같은 경로 안내를 읽어야 해서 공유 인스턴스를 본다(Guidance.swift).
    @ObservedObject private var routeGuide = RouteGuideService.shared
    // 자동 전환 중 경로 상세만 독립적인 최종 목적지 경로를 사용한다.
    @ObservedObject private var finalDetailGuide = RouteGuideService.finalDetail
    /// 0.7.139: 생성 비용이 큰 포매터를 갱신마다 새로 만들지 않고 한 번만 만들어 쓴다.
    private static let odometerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 0
        formatter.locale = Locale(identifier: "ko_KR")
        return formatter
    }()
    private static let arrivalTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    #if canImport(ActivityKit)
    private let liveActivity = LiveActivityManager.shared
    #endif
    @AppStorage(DriveSettingsKey.cameraAlerts) private var cameraAlerts = true
    @AppStorage(DriveSettingsKey.overSpeedPercent) private var overSpeedPercent = 10
    @AppStorage(DriveSettingsKey.dataGoKrKey) private var dataGoKrKey = ""
    @AppStorage(DriveSettingsKey.exDataKey) private var exDataKey = ""
    /// 단속 아이콘 지름은 `CameraIconStyle`의 확정값을 그대로 쓴다(일반 94.2 / 구간 94.0 — 2026-12-17 확정).
    ///
    /// 파란 안내 박스를 펼쳐 경로상 분기점·휴게소 목록을 보는 중인지.
    @State private var routePanelExpanded = false
    /// 경로 상세 목록은 안내 지점 구성이 바뀔 때만 다시 거르고, 평소 렌더에서는
    /// 캐시된 선택 id에 최신 거리·충전기 정보만 입혀 쓴다(0.7.185).
    @State private var detailTimelineCache = DetailTimelineCache()
    /// 경로 상세에서 언제든 휴게소·졸음쉼터만 표시한다.
    @State private var restOnlyFilter = false
    @State private var restInsertionError = false
    @State private var restInsertionErrorText = ""
    /// 단속 경고 깜빡임의 켜짐/꺼짐 토글(애니메이션 반복용).
    @State private var cameraPulseOn = false
    /// 계기판 배터리 칸의 표시 상태(0 현재 · 1 도착 예상 + 가로 게이지).
    /// 탭할 때마다 0 ↔ 1을 오가고(0.7.153 — 도착 예상 단독 화면 제거), 목적지에 도착 예상 잔량이
    /// 생기면 자동으로 1(가로 게이지)로 보여 준다.
    @State private var batteryDisplayMode = DashboardBatteryDisplayMode.current.rawValue
    /// 직전에 배터리 줄에 보이던 도착 예상 잔량(%). nil → 값으로 바뀐 순간에만 자동 전환하려고 둔다.
    @State private var lastVisibleArrivalPercent: Int?
    /// 도착 예상 배터리 순환 표시 위치(0.7.157). -1(기본)은 가장 마지막 정차지인 '최종 목적지'를
    /// 가리킨다. 배터리 칸을 탭하면 최종 목적지 → 현재 → 경유지 1 → 경유지 2 → 최종 목적지 순서로
    /// 돈다. 0 이상이면 남은 정차지 배열 안 위치다.
    @State private var batteryStopOffset = -1
    /// 펼친 경로 상세 패널의 목록 영역 최대 높이. 화면 높이의 절반으로 잡아
    /// 하단 탭바 위까지 들어오게 하고, 넘치는 항목은 패널 안에서 스크롤한다.
    /// (펼쳐도 아래 속도계·배터리·하단 카드는 제자리에 있고 그 위를 덮는다)
    private func routeDetailListHeight(_ containerHeight: CGFloat) -> CGFloat {
        min(max(containerHeight * 0.50, 220), 420)
    }
    /// P로 바꾼 시각. 5분이 지나면 경로 안내 표시를 접는다
    /// (앱 재실행 뒤에도 이어지게 저장).
    @AppStorage("guidanceParkedAt") private var guidanceParkedAt = 0.0
    /// 안내 표시를 접어 둔 전송 그룹. 2026-12-18 확정 규칙을 담는다.
    /// - 차에 같은 목적지가 살아 있는 채로 다시 달리면 '이어서 안내할까요?' 팝업 없이
    ///   묻지 않고 바로 이어서 안내한다.
    /// - 차에서 목적지가 사라졌으면(도착·안내 종료) 앱 안내도 끝난 상태로 두고 되살리지 않는다.
    /// 0.7.54까지 쓰던 `guidanceExpiredGroupId`·`guidanceResumeDismissedGroupId`와
    /// '이어서 안내할까요?' 팝업을 이 값 하나로 대신한다.
    @AppStorage("guidanceHeldGroupId") private var guidanceHeldGroupId = ""
    /// 차가 이 그룹의 목적지를 실제로 들고 있는 것을 한 번이라도 확인한 그룹.
    /// 차가 activeRouteDestination을 아예 주지 않는 경우까지 '목적지 소실'로 오판해
    /// 앱 안내를 끄지 않도록, 확인된 그룹에만 소실 규칙을 적용한다.
    @AppStorage("guidanceCarConfirmedGroupId") private var guidanceCarConfirmedGroupId = ""
    /// 이번 앱 실행 중 차 목적지가 앱 안내 목적지와 일치하는 것을 실제로 확인한 전송 그룹(0.7.127).
    /// `@AppStorage guidanceCarConfirmedGroupId`는 지난 실행 값이 그대로 남을 수 있어,
    /// 이번 실행에서 차 목적지를 한 번 확인하기 전까지는 지난 실행 기록의 안내 복구를 막는
    /// 판단에 쓰지 않고 이 메모리 집합만 인정한다. 한 번 확인한 뒤부터는 주행 요청 일시 실패
    /// (`driveStateFresh == false`) 샘플에서 안내가 끊기지 않게 보호한다.
    @State private var sessionCarConfirmedGroupIds: Set<UUID> = []
    /// 차에서 직접 지정한 목적지 자동 수신 상태(0.8.9). 디바운스·실패 쿨다운·검색 중 표시를 담는다.
    @State private var carAdoptState = CarDestinationAdoptState()
    /// 차 목적지가 비어 보이기 시작한 시각. 한두 샘플만 비어 오는 경우에
    /// 바로 안내를 끄지 않으려고 잠깐 센다.
    @State private var carDestinationMissingSince: Date?
    /// 차 내비가 목적지까지 남은 거리를 마지막으로 알려 준 값(km)과 그 전송 그룹(0.7.124).
    /// 거리·저속으로 미리 도착 처리하지 않고, 차가 목적지를 비웠을 때 '0km 도착 후 비웠는지'만
    /// 가려 도착 래치와 단순 소실(안내 종료)을 구분하는 데 쓴다.
    @State private var lastCarRouteKmToArrival: Double?
    @State private var lastCarRouteKmGroupId = ""
    /// 안내를 마지막으로 갱신한 시각과 그 전송 그룹. 앱이 꺼진 사이에도
    /// 오래된 안내인지 판단하려고 저장한다.
    @AppStorage("guidanceUpdatedAt") private var guidanceUpdatedAt = 0.0
    @AppStorage("guidanceGroupId") private var guidanceGroupId = ""
    /// 사용자가 '안내 종료'를 눌러 끝낸 전송 그룹. 차에 같은 목적지가 살아 있어도
    /// 새 목적지를 보낼 때까지 다시 이어서 안내하지 않는다.
    @AppStorage("guidanceEndedGroupId") private var guidanceEndedGroupId = ""
    /// 도착이 확정된 전송 그룹. 주차로 접힌 안내와 달리, 같은 그룹은 다시 달려도
    /// 되살리지 않는다. 차가 옛 목적지(경유지 등)를 번갈아 실어 와도 도착 상태가 유지된다.
    @AppStorage("guidanceArrivedGroupId") private var guidanceArrivedGroupId = ""
    var body: some View {
        ZStack {
            DriveTheme.background.ignoresSafeArea()
            // FSD 인게이지 시 배경 초록 톤(0.8.28): 정적 그라데이션만, 애니메이션 없음.
            if model.isAssistedDriving {
                LinearGradient(colors: [DriveTheme.green.opacity(0.16),
                                        DriveTheme.green.opacity(0.05),
                                        Color.clear],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            dashboardContent
        }
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            // 주행 화면을 보는 동안에는 자동 잠금으로 화면이 어두워지지 않게 한다.
            ScreenAwakeController.shared.setForeground(scenePhase == .active)
            ScreenAwakeController.shared.setDashboardVisible(true)
            // 내비 모드(KNNaviView)에서 SDK 경로 안내가 끝나면 계기판·잠금화면·PiP에도 알린다(0.7.123).
            kakaoSafety.onSdkGuideEnded = { self.sdkGuideEndedExternally() }
            // 앱을 새로 켰을 때 밤사이 남은 안내부터 정리한다. 차량 연결을
            // 기다리지 않으므로 어제 목적지가 상단에 다시 뜨지 않는다.
            // BLE 미연결이면 마지막 샘플의 기어는 믿을 수 없으므로 nil로 넘긴다(0.7.124).
            // 이 정리는 아래 폰 GPS onChange보다 먼저 동기로 끝나, 5분 넘은 옛 전송은
            // guidanceHeldGroupId가 설정되어 폰 GPS 콜백에서 guidedDestination이 nil을 돌려준다.
            expireStaleGuidanceIfNeeded(now: Date(),
                                        gear: model.isBLESampleFresh ? model.lastSample?.gear : nil)
            refreshFinalRouteDetail()
            // 0.7.153: 앱을 켠 순간 이미 목적지(도착 예상 잔량)가 있으면 가로 게이지 상태로 시작한다.
            let arrival = visibleArrivalBatteryPercent
            lastVisibleArrivalPercent = arrival
            if arrival != nil {
                batteryDisplayMode = DashboardBatteryDisplayMode.arrivalWithGauge.rawValue
                batteryStopOffset = -1
            }
        }
        .alert("휴게소 경유지 추가", isPresented: $restInsertionError) {
            Button("확인", role: .cancel) { }
        } message: { Text(restInsertionErrorText) }
        .onDisappear {
            // 다른 탭·화면으로 옮겨 가면 배터리를 아끼도록 바로 되돌린다.
            ScreenAwakeController.shared.setDashboardVisible(false)
            finalDetailGuide.setDetailVisible(false, apiKey: model.kakaoKey,
                dataGoKrKey: dataGoKrKey, exDataKey: exDataKey)
        }
        .onChange(of: scenePhase) { phase in
            // 백그라운드로 내려가면 끄고, 다시 앞으로 나오면 다시 켠다.
            ScreenAwakeController.shared.setForeground(phase == .active)
            // 백그라운드에서 시간이 지난 안내도 복귀 시점 기준으로 정리한다(0.7.126).
            if phase == .active {
                expireStaleGuidanceIfNeeded(now: Date(),
                                            gear: model.isBLESampleFresh ? model.lastSample?.gear : nil)
                refreshFinalRouteDetail()
            } else {
                finalDetailGuide.setDetailVisible(false, apiKey: model.kakaoKey,
                    dataGoKrKey: dataGoKrKey, exDataKey: exDataKey)
            }
        }
        .onChange(of: routePanelExpanded) { _ in
            refreshFinalRouteDetail()
        }
        .onChange(of: model.routeQueueVisible) { visible in
            // A suspended stored queue must not leave its old shared guide or
            // expanded overlay painted above an idle dashboard.
            if !visible, latestDestination().map({ model.isRouteQueueRecordSuppressed(groupID: $0.groupId) })
                ?? (model.hasRouteStops && !model.routeQueueVisible) {
                routePanelExpanded = false
                if routeGuide.guide != nil { routeGuide.clear() }
            }
        }
        .onChange(of: model.autoSwitchDetailPlan) { _ in
            // 자동 전환하면 남은 경유지로 즉시 다시 조회한다. 예전 경로는 표시하지 않는다.
            detailTimelineCache.key = ""
            refreshFinalRouteDetail()
        }
        .onChange(of: routeGuide.guide == nil) { isNil in
            // 정차지 전환 순간 실제 안내(현재 경유지)가 잠시 비어도 전체 상세는 유지한다.
            if isNil && model.autoSwitchDetailPlan == nil && finalAutoSwitchDetailName == nil {
                routePanelExpanded = false
            }
        }
        .onChange(of: visibleArrivalBatteryPercent) { value in
            // 0.7.153: 목적지 도착 예상 잔량(nil → 값)이 새로 생기면 자동으로 가로 게이지 상태를
            // 보여 준다. 값이 그대로 있는 동안에는 사용자가 탭해 고른 상태를 유지하고,
            // 사라지거나(목적지 없음·대기 중) 하차하면(hasVehicleInfoVisible == false) 현재로 돌아간다.
            if value == nil {
                batteryDisplayMode = DashboardBatteryDisplayMode.current.rawValue
                batteryStopOffset = -1
            } else if lastVisibleArrivalPercent == nil {
                // 도착 예상 값이 처음 생기면 기본 표시인 '최종 목적지'부터 보여 준다.
                batteryDisplayMode = DashboardBatteryDisplayMode.arrivalWithGauge.rawValue
                batteryStopOffset = -1
            }
            lastVisibleArrivalPercent = value
        }
        .onChange(of: model.arrivalBatteryRouteKey) { _ in
            // 경로가 바뀌거나 정차지 수가 바뀌면(자동 전환 포함) 도착 예상 표시를 기본인
            // '최종 목적지'로 되돌린다.
            batteryStopOffset = -1
            if visibleArrivalBatteryPercent != nil {
                batteryDisplayMode = DashboardBatteryDisplayMode.arrivalWithGauge.rawValue
            }
        }
        .onChange(of: model.hasVehicleInfoVisible) { visible in
            // 0.7.148: 대기 중으로 바뀌면 배터리 표시 상태를 기본(현재)으로 돌린다.
            // 0.7.149: 배터리 줄 표시 기준을 hasVehicleInfoVisible로 옮겼다.
            if !visible {
                batteryDisplayMode = DashboardBatteryDisplayMode.current.rawValue
                batteryStopOffset = -1
                lastVisibleArrivalPercent = nil
            }
        }
        .onChange(of: model.lastPhoneLocation?.timestamp) { _ in
            // BLE 샘플이 멈춰도 폰 GPS로 경로안내가 계속 전진하게 한다.
            // 목적지 판정(차 목적지 대조·접힘)은 마지막 샘플 기준 그대로 쓴다.
            guard let location = model.lastPhoneLocation,
                  location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100 else { return }
            if let destination = guidedDestination(sample: model.lastSample),
               guidanceHeldGroupId != destination.groupId.uuidString {
                routeGuide.update(lat: location.coordinate.latitude,
                                  lon: location.coordinate.longitude,
                                  destinationName: destination.placeName,
                                  destLat: destination.latitude, destLon: destination.longitude,
                                  apiKey: model.kakaoKey, dataGoKrKey: dataGoKrKey, exDataKey: exDataKey,
                                  course: location.course,
                                  sessionKey: Self.guidanceSessionKey(destination),
                                  suppressStartGuide: Self.suppressesStartGuide(destination))
                guidanceGroupId = destination.groupId.uuidString
                guidanceUpdatedAt = location.timestamp.timeIntervalSince1970
            } else if routeGuide.guide != nil, kakaoSafety.naviRoutePrompt == nil {
                // 앱 재실행 직후처럼 차량 연결 전에는 지난 실행의 옛 목적지 안내가
                // 폰 GPS만으로 살아나지 않게 이미 남아 있는 안내도 정리한다(0.7.126).
                routeGuide.clear()
            }
        }
        .onChange(of: model.lastSample?.date) { _ in
            guard let sample = model.lastSample else { return }
            updateGuidanceExpiry(sample: sample)
            // Full detail is updated by AppModel's 1s active-journey ticker,
            // not by every BLE sample / GPS event.
            if let lat = sample.latitude, let lon = sample.longitude {
                // 카카오 단속 안내는 AppModel.onSample이 구동한다.
                // 차가 다른 목적지를 들고 있으면 guidedDestination이 nil을 돌려준다(정리).
                // 접어 둔 그룹은 updateGuidanceExpiry가 차 목적지 생존을 확인해 풀어 준 뒤에만
                // 다시 안내한다(팝업 없이 이어서).
                if let destination = guidedDestination(sample: sample),
                   guidanceHeldGroupId != destination.groupId.uuidString {
                    routeGuide.update(lat: lat, lon: lon, destinationName: destination.placeName,
                                      destLat: destination.latitude, destLon: destination.longitude,
                                      apiKey: model.kakaoKey, dataGoKrKey: dataGoKrKey, exDataKey: exDataKey,
                                      course: recentPhoneCourse,
                                      sessionKey: Self.guidanceSessionKey(destination),
                                      suppressStartGuide: Self.suppressesStartGuide(destination))
                    guidanceGroupId = destination.groupId.uuidString
                    guidanceUpdatedAt = sample.date.timeIntervalSince1970
                } else if routeGuide.guide != nil, kakaoSafety.naviRoutePrompt == nil,
                          sample.driveStateFresh {
                    // 내비 모드 경로 변경 팝업이 열려 있는 동안에는 예전 목적지 기준으로 안내를 지우지 않는다(0.7.118).
                    // 주행 데이터가 일시 실패한 샘플로는 지우지 않는다(0.7.119).
                    routeGuide.clear()
                }
            }
            #if canImport(ActivityKit)
            liveActivity.update(sample: sample,
                                guide: routeGuide.guide,
                                camera: activeCamera)
            #endif
        }
    }

    // MARK: 내비 경로 안내 종료

    /// 최근(10초 이내) 폰 GPS의 진행 방향(유효할 때만). BLE 샘플 기반 경로 갱신에서도
    /// 카카오 길찾기 origin angle에 쓸 주행 방향으로 넘긴다(0.7.111).
    private var recentPhoneCourse: Double? {
        guard let location = model.lastPhoneLocation,
              Date().timeIntervalSince(location.timestamp) < 10,
              location.course >= 0 else { return nil }
        return location.course
    }

    /// 내비 모드(KNNaviView)에서 SDK 경로 안내가 끝났을 때(0.7.123).
    /// 사용자가 내비 모드 화면에 남아 있을 수 있으므로 화면 전환은 하지 않고,
    /// 계기판·잠금화면·PiP의 목적지 안내만 같은 방식으로 끝낸다.
    private func sdkGuideEndedExternally() {
        // A standalone Kakao routing-pin trip may end although Tesla/our
        // selected multi-stop trip has not. Keep pending stops for manual
        // handoff; explicit user cancellation keeps its own path.
        if model.holdAutomaticPinForManual(reason: "카카오 경유지 안내 종료") { return }
        finishGuidance(reason: "내비 안내 종료")
    }

    /// 앱 경로 안내와 잠금화면 안내를 함께 끝내고, 차에 같은 목적지가 살아 있어도
    /// 새 목적지를 보낼 때까지 다시 이어서 안내하지 않는다.
    private func finishGuidance(reason: String) {
        // 안내를 끝냈으면 저장된 경유 경로도 지워 재실행 때 되살아나지 않게 한다.
        model.clearPersistedRouteState(reason: reason)
        if let destination = latestDestination() {
            guidanceEndedGroupId = destination.groupId.uuidString
            holdGuidance(destination, reason: reason)
        } else {
            if routeGuide.guide != nil { routeGuide.clear() }
            #if canImport(ActivityKit)
            liveActivity.clearDestination(reason: reason)
            #endif
        }
    }

    /// 계기판 화면(2026-12-17 시안 그대로).
    /// 안내 글자를 키운 만큼 상하 여백과 속도계 원을 살짝 줄여, 하단
    /// [이번 구간·주행 시간·누적거리] 카드와 탭바까지 스크롤 없이 한 화면에 들어오게 한다.
    /// 0.7.141: 바깥 ScrollView를 없앴다. 주행 화면을 살짝 스치거나 끌기만 해도 계기판
    /// 내용 전체(상태 줄·목적지 카드·속도계·배터리·하단 카드)가 위아래로 밀려,
    /// 화면에 고정된 차선 안내·정션뷰 오버레이와 겹치고 차선이 P R N D를 덮었다.
    /// 이제 편집기 배경과 같은 고정 배치다(경로 상세 패널 안의 목록 스크롤은 그대로).
    private var dashboardContent: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                VStack(spacing: DashboardMetrics.sectionSpacing) {
                    // 0.8.25: 맨 윗줄 상태줄(`● 연결됨 · 기록 중 · 카카오 단속 안내 중`)과
                    // 오른쪽 [■ 기록 중지] 버튼을 없애고, TBT 카드(+까만 상세 바)를
                    // 다이나믹 아일랜드 바로 아래(topPadding 4pt)로 올렸다.
                    // 상단 단속 카메라 배너는 없앴다. 카메라 안내는 속도계 오른쪽 아래
                    // 제한속도 표지판 밑의 거리 배지로만 보여 준다.
                    destinationCard
                        .frame(height: DashboardMetrics.destinationSlotHeight, alignment: .top)
                    // Keep the short no-destination/loading card at the top of the
                    // same slot, without moving the gauge or any driving overlay.
                    // 없앤 상태줄 높이(24pt)만큼을 카드 아래에 그대로 비워 둔다(0.8.25).
                    // 간격 10 + 자리 24 + 간격 10 = 예전 10 + 상태줄 24 + 10 이라
                    // 속도계·배터리·구간 카드·차선/단속/Assisted Driving 배지의 화면 Y는 예전 그대로다.
                    liveTollGateStrip
                    // 경로 상세는 아래 [속도계·배터리·하단 카드]를 밀어내지 않고
                    // 그 위로 겹쳐 펼친다. 아래 UI는 제자리에 고정된다.
                    ZStack(alignment: .top) {
                        VStack(spacing: DashboardMetrics.sectionSpacing) {
                            gauge(sample: model.displaySample)
                            if let sample = model.displaySample {
                                batteryRow(sample)
                                tripSummaryCard(sample)
                            } else {
                                emptyCard
                            }
                            footer
                        }
                        if routePanelExpanded,
                           latestDestination().map({ !model.isRouteQueueRecordSuppressed(groupID: $0.groupId) })
                                ?? !(model.hasRouteStops && !model.routeQueueVisible) {
                            if let plan = model.autoSwitchDetailPlan {
                                // 현재 경유지 안내를 최종 경로 상세의 대체 값으로 쓰지 않는다.
                                let guide = finalDetailGuide.detailPlanID == plan.id ? finalDetailGuide.guide : nil
                                routeDetailPanel(guide, listMaxHeight: routeDetailListHeight(geo.size.height),
                                                 finalName: plan.destination.name)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                    .zIndex(20)
                            } else if let guide = routeGuide.guide,
                                      latestDestination().map({ guideMatchesLatest(guide, $0) }) ?? true {
                                routeDetailPanel(sdkAppliedGuide(guide), listMaxHeight: routeDetailListHeight(geo.size.height),
                                                 finalName: finalAutoSwitchDetailName)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                    .zIndex(20)
                            } else if let finalName = finalAutoSwitchDetailName {
                                // 최종 정차지의 새 경로를 받는 중에도 패널을 닫거나 이전 경유지를 표시하지 않는다.
                                routeDetailPanel(nil, listMaxHeight: routeDetailListHeight(geo.size.height),
                                                 finalName: finalName)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                    .zIndex(20)
                            }
                        }
                    }
                    // 경로 상세 패널이 destinationCard(기본 zIndex 0)보다 항상 위에 오게 한다(0.7.130).
                    .zIndex(10)
                }
                .padding(.horizontal, DashboardMetrics.horizontalPadding)
                .padding(.top, DashboardMetrics.topPadding)
                .padding(.bottom, DashboardMetrics.bottomPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // 정션뷰·차선 안내 오버레이(0.7.112): 설정한 위치·크기대로 계기판 위에 띄운다.
                // 경로 상세를 펼치면(0.7.130) 상세 패널이 가장 위로 오도록 오버레이를 숨긴다.
                if !routePanelExpanded && !model.activeAutoRoutingPin {
                    RouteGuideOverlayLayer(junctionImage: kakaoSafety.junctionImage,
                                           laneInfos: kakaoSafety.laneInfos,
                                           containerSize: geo.size)
                }
            }
        }
    }

    /// Passive tollgate hint in the existing 24pt space; does not shift the
    /// speedometer, cover driving controls, or imply actual Hi-pass payment.
    @ViewBuilder
    private var liveTollGateStrip: some View {
        if let gate = kakaoSafety.sdkGuide?.nextTollGate,
           (!model.hasRouteStops || model.routeQueueVisible),
           (model.isDrivingContinuity || model.lastSample.map { model.isBLESampleFresh && $0.gear.isDriving } == true),
           (gate.isJustPassed || gate.distanceM <= 1_000) {
            HStack(spacing: 6) {
                Image(systemName: "creditcard")
                    .foregroundStyle(DriveTheme.orange)
                Text(gate.name.isEmpty ? "요금소" : gate.name)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(gate.isJustPassed ? "통과" : distanceText(max(0, gate.distanceM)))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 4)
                Text(gate.expectedWon.map { "SDK \($0.formatted(.number.locale(Locale(identifier: "ko_KR"))))원(요율 미확인)" } ?? "예상 요금 미확인")
                    .foregroundStyle(DriveTheme.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DriveTheme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: DashboardMetrics.statusLineHeight)
            .frame(maxWidth: .infinity)
            .background(DriveTheme.cardRaised)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
        } else {
            DashboardStatusLineSpacer()
        }
    }

    // MARK: 상단 상태

    // 0.8.25: 맨 윗줄 상태줄과 기록 시작/중지 버튼은 화면에서 없앴다(기록 시작/중지는
    // 내비 화면 상단 상태바와 설정의 상태 영역에서 그대로 할 수 있다).

    // MARK: 목적지 / 경로 안내 카드

    @ViewBuilder
    private var destinationCard: some View {
        let latest = latestDestination()
        let suppressedQueue = latest.map { model.isRouteQueueRecordSuppressed(groupID: $0.groupId) }
            ?? (model.hasRouteStops && !model.routeQueueVisible)
        let heldOrEnded = latest.map {
            let group = $0.groupId.uuidString
            return guidanceArrivedGroupId == group || guidanceHeldGroupId == group || guidanceEndedGroupId == group
        } ?? false
        // Never resurrect the same old queue from a reconnect snapshot or
        // bypass the hold/arrival latch via the saved plan fallback.
        if heldOrEnded {
            if let plan = model.activeRoutePlanSummary {
                // A newly requested queue can be live even before its first
                // send record replaces an old group's latch. The model gates it
                // against the queue's own group (held/arrived queues return nil).
                activeRoutePlanCard(plan)
            } else {
                emptyDestinationCard
            }
        } else if !suppressedQueue, model.activeAutoRoutingPin,
                  let plan = model.autoSwitchDetailPlan {
            if let selected = finalDetailGuide.selectedDrivingGuide(plan: plan, location: model.lastPhoneLocation) {
                guideDestinationCard(selected, selectedFullRoute: true)
            } else if let summary = model.activeRoutePlanSummary {
                activeRoutePlanCard(summary)
            } else {
                emptyDestinationCard
            }
        } else if !suppressedQueue, let guide = routeGuide.guide,
                  latest.map({ guideMatchesLatest(guide, $0) }) ?? true {
            guideDestinationCard(sdkAppliedGuide(guide))
        } else if let sample = model.lastSample,
                  (model.isBLESampleFresh && sample.driveStateFresh) ||
                    (!suppressedQueue && model.isDrivingContinuity && (model.routeQueueVisible || sample.gear.isDriving)),
                  let destination = sample.routeDestination,
                  !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !suppressedQueue, let latest,
               !destinationMatches(car: destination, record: latest) {
                routeDestinationCard(latest.placeName, sample: sample)
            } else {
                // A fresh vehicle target may be unrelated to the old queue.
                // Display what Tesla actually reports rather than its stale saved route.
                routeDestinationCard(destination, sample: sample)
            }
        } else if let plan = model.activeRoutePlanSummary {
            activeRoutePlanCard(plan)
        } else {
            emptyDestinationCard
        }
    }

    /// Active queue placeholder while live guidance is being prepared. An
    /// inactive persisted queue remains accessible in the destination tab only.
    private func activeRoutePlanCard(_ plan: AppModel.ActiveRoutePlanSummary) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.18))
                Image(systemName: "location.north.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Color.white)
            }
            .frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.activeAutoHandoffWarning ?? plan.currentName)
                    .font(.system(size: model.activeAutoHandoffWarning == nil ? 24 : 19, weight: .heavy))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 10) {
                    if plan.waypointNumber < plan.waypointTotal {
                        Text("경유지 \(plan.waypointNumber)/\(plan.waypointTotal)")
                    }
                    Text("최종 목적지 \(plan.finalName)")
                        .lineLimit(1)
                    Text(AutoRouteStatusText.label(handoffWarning: model.activeAutoHandoffWarning,
                                                   activeAutoRoutingPin: model.activeAutoRoutingPin,
                                                   autoSwitch: plan.autoSwitch))
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DriveTheme.blue)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            guard plan.autoSwitch else { return }
            withAnimation(.easeInOut(duration: 0.28)) { routePanelExpanded.toggle() }
        }
    }

    /// 상단 TBT 카드·경로 상세에 뿌릴 안내(0.7.117).
    /// 카카오내비 SDK 경로 안내 중이면(KNNaviView와 같은 경로) 현재·다음 회전·거리·
    /// 남은 거리·도착 예정 시각·주요 회전 목록을 SDK 값으로 덮어쓴다.
    /// SDK 경로 준비 직전이나 여정 생성 실패(안전운행 모드)일 때만 REST 안내를 그대로 쓴다.
    private func sdkAppliedGuide(_ guide: RouteGuide) -> RouteGuide {
        guard let sdk = kakaoSafety.sdkGuide else { return guide }
        return guide.applying(sdk: sdk)
    }

    private func guideDestinationCard(_ guide: RouteGuide, selectedFullRoute: Bool = false) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.28)) {
                routePanelExpanded.toggle()
            }
            if routePanelExpanded && model.autoSwitchDetailPlan == nil {
                routeGuide.refreshRestStatus(dataGoKrKey: dataGoKrKey)
            }
        } label: {
            // 0.7.141: 편집기 배경과 같은 공용 카드를 쓴다(파란 영역 150pt·하단 바 46pt 고정).
            // 0.8.5: 경유지 자동 전환 중에는 왼쪽에 최종 목적지 이름+단계 배지(`· 2/3`)를,
            // 오른쪽에는 `16:33 · 15.1km` 압축 표시를 보여 주고 `상세` 문구는 뺀다(높이는 그대로).
            let barInfo = model.activeRouteBarInfo
            let warning = selectedFullRoute ? model.activeAutoHandoffWarning : nil
            DashboardDestinationCardView(
                nextSymbol: warning != nil ? "exclamationmark.triangle.fill" : (guide.nextSymbol
                    ?? RouteGuide.symbolName(type: guide.nextGuideType, guidance: guide.nextGuidance)),
                nextDistanceText: warning != nil ? "수동" : distanceText(guide.nextDistanceM),
                nextGuidance: warning ?? guide.nextGuidance,
                secondSymbol: warning != nil || guide.secondGuidance.isEmpty
                    ? nil
                    : (guide.secondSymbol
                        ?? RouteGuide.symbolName(type: guide.secondGuideType, guidance: guide.secondGuidance)),
                secondDistanceText: distanceText(guide.secondDistanceM),
                secondGuidance: warning != nil ? "" : guide.secondGuidance,
                destinationName: barInfo?.finalName ?? guide.destinationName,
                detailLabel: barInfo == nil ? (routePanelExpanded ? "접기" : "상세") : "",
                // 남은 거리·도착 예정 시각(0.7.117): SDK 경로 안내 중이면 KNTrip의
                // remainDist·remainTime에서 계산한 값이라 내비 모드(KNNaviView)와 같다.
                // 0.7.182: 경유지 자동 전환 중에는 최종 목적지 기준으로 바꿔 보여 준다.
                summaryText: destinationSummaryText(guide, selectedFullRoute: selectedFullRoute),
                expanded: routePanelExpanded,
                stepBadge: barInfo.map { "\($0.step)/\($0.total)" },
                compactSummary: barInfo != nil)
        }
        .buttonStyle(.plain)
    }

    /// 상단 목적지 카드 하단 도착 정보(도착 시각 · 남은 거리).
    /// 경유지 자동 전환 중에는 최종 목적지까지 남은 예상 시각·거리를 보여 주고(0.7.182),
    /// 0.8.5: `16:33 · 15.1km`처럼 `최종`·`도착` 중복 문구를 빼고 17pt로 압축한다(바 높이는 그대로).
    /// 자동 전환이 아니면 지금 안내 중인 정차지(경유지별) 기준을 그대로 보여 준다.
    private func destinationSummaryText(_ guide: RouteGuide, selectedFullRoute: Bool = false) -> String {
        // A full-route amount must not be treated as the current leg and have
        // the remaining legs added a second time.
        if let final = model.autoSwitchFinalRemaining(guideDurationSec: selectedFullRoute ? .nan : guide.durationSec,
                                                      guideRemainingM: selectedFullRoute ? .nan : guide.remainingM) {
            let prefix = final.source == .estimate ? "약 " : ""
            let suffix = final.source == .estimate ? "" : " · \(final.source.label)"
            return "\(prefix)\(arrivalText(final.seconds / 60)) · \(String(format: "%.1fkm", final.meters / 1000))\(suffix)"
        }
        return "\(arrivalText(guide.durationSec / 60)) 도착 · \(String(format: "%.1f km", guide.remainingM / 1000))"
    }

    private var finalAutoSwitchDetailName: String? {
        guard let destination = latestDestination() else { return nil }
        let groupID = destination.groupId.uuidString
        let held = guidanceHeldGroupId == groupID || guidanceArrivedGroupId == groupID
            || guidanceEndedGroupId == groupID
        return RouteDetailSupport.keepsFinalPanel(autoSwitch: destination.autoSwitch,
            stopIndex: destination.stopIndex, stopCount: destination.stopCount, held: held)
            ? destination.placeName : nil
    }

    // Opening/closing is only a presentation hint; the active journey owns the
    // shared in-memory detail and ETA. Reopening never clears the cached route.
    private func refreshFinalRouteDetail() {
        let visible = routePanelExpanded && scenePhase == .active && model.autoSwitchDetailPlan != nil
        finalDetailGuide.setDetailVisible(visible, apiKey: model.kakaoKey,
            dataGoKrKey: dataGoKrKey, exDataKey: exDataKey)
        if scenePhase == .active { model.refreshFinalDestinationETAIfNeeded() }
    }

    // MARK: 경로 상세 (분기 지점 · 휴게소 · 충전기)
    /// 현재 휴게소만 필터 적용 여부.
    private var restOnlyActive: Bool { restOnlyFilter }

    /// 이 휴게소 카드가 충전기 정보(브랜드 줄·자리표시 타일·상태 문구)를 그리는지.
    /// 졸음쉼터는 충전기가 매칭된 경우에만 충전기 정보를 보여 주고, 아니면 이름·거리·부제만 보여 준다(0.7.130).
    private func restAreaShowsChargers(_ area: RouteRestArea) -> Bool {
        let chargers = area.chargers
        if chargers.hasAnyConnector || !chargers.brands.isEmpty { return true }
        return !area.isSleepRestArea
    }

    /// 휴게소 안내는 그대로 두고, 그 외에는 실제로 방향 선택이 필요한
    /// 분기 지점만 남겨 목록이 너무 길어지지 않게 한다.
    /// 같은 지점의 중복 안내는 첫 항목만 보여 준다.
    private func detailTimelineItems(_ guide: RouteGuide) -> [RouteTimelineItem] {
        // 안내 지점·휴게소 구성이 같으면 필터·분기 단어 검사를 다시 돌리지 않는다(0.7.185).
        // 거리·충전기 정보는 매번 최신 guide 값으로 다시 입히므로 표시가 낡지 않는다.
        let cacheKey = (restOnlyActive ? "rest|" : "all|")
            + guide.upcomingSteps.map { "\($0.id):\($0.name):\($0.guidance)" }.joined(separator: ",")
            + "|" + guide.restAreas.map { "\($0.id):\($0.name)" }.joined(separator: ",")
        if detailTimelineCache.key == cacheKey {
            return cachedDetailItems(guide, ids: detailTimelineCache.ids)
        }
        let timeline = guide.timeline
        let result: [RouteTimelineItem]
        // 고속도로에서 '휴게소만'을 켜면 분기점을 모두 빼고 휴게소·졸음쉼터만 거리순으로 보여 준다(0.7.130).
        if restOnlyActive {
            result = timeline
                .filter { $0.kind == .restArea }
                .sorted { $0.distanceM < $1.distanceM }
            detailTimelineCache.key = cacheKey
            detailTimelineCache.ids = result.map(\.id)
            return result
        }
        // 도심 안내 문구(옆길·방면·지하차도 등)도 방향 선택 지점이라 함께 남긴다.
        // 이 목록이 좁으면 안내 중인데도 경로 상세가 통째로 비어 버린다.
        let branchWords = ["분기", "JC", "IC", "나들목", "갈림", "진출", "출구",
                           "교차로", "삼거리", "사거리", "오거리",
                           "좌회전", "우회전", "유턴", "로터리",
                           "방면", "방향", "옆길", "지하차도", "고가", "터널",
                           "다리", "합류", "진입", "램프", "고속도로", "국도"]
        var seen: [(title: String, distanceM: Double)] = []
        func isNearDuplicate(_ item: RouteTimelineItem) -> Bool {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            // 같은 이름이라도 멀리 떨어진 지점은 별개 분기점이라 지우지 않는다.
            if seen.contains(where: { $0.title == title && abs($0.distanceM - item.distanceM) < 150 }) {
                return true
            }
            seen.append((title, item.distanceM))
            return false
        }
        let filtered = timeline.filter { item in
            let text = item.title + " " + item.subtitle
            // 휴게소는 충전기 정보까지 기존 표시 그대로 유지한다.
            if item.kind != .restArea {
                guard item.kind == .junction else { return false }
                guard branchWords.contains(where: { text.contains($0) }) else { return false }
            }
            return !isNearDuplicate(item)
        }
        // 안내 중인데 분기점 단어로 걸러져 목록이 비면, 다음 안내 지점들을
        // 그대로 보여 준다. 경로 상세가 빈 채로 뜨는 일이 없어야 한다.
        if !filtered.contains(where: { $0.kind == .junction }),
           !guide.upcomingSteps.isEmpty {
            seen = filtered.map { ($0.title.trimmingCharacters(in: .whitespacesAndNewlines), $0.distanceM) }
            let fallback = timeline
                .filter { $0.kind == .junction && !isNearDuplicate($0) }
                .prefix(8)
            result = (filtered + fallback).sorted { $0.distanceM < $1.distanceM }
        } else {
            result = filtered
        }
        detailTimelineCache.key = cacheKey
        detailTimelineCache.ids = result.map(\.id)
        return result
    }

    /// 캐시된 선택 id 순서대로, 최신 guide의 거리·충전기 정보를 입혀 목록을 만든다(0.7.185).
    private func cachedDetailItems(_ guide: RouteGuide, ids: [String]) -> [RouteTimelineItem] {
        var byId: [String: RouteTimelineItem] = [:]
        for step in guide.upcomingSteps {
            let guidance = step.guidance.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = step.name.trimmingCharacters(in: .whitespacesAndNewlines)
            byId["step-\(step.id)"] = RouteTimelineItem(
                id: "step-\(step.id)", kind: .junction,
                title: name.isEmpty ? guidance : name,
                subtitle: name.isEmpty ? "" : guidance,
                distanceM: step.distanceM, restArea: nil,
                guideType: step.guideType, symbol: step.symbol)
        }
        for area in guide.restAreas {
            byId["rest-\(area.id)"] = RouteTimelineItem(
                id: "rest-\(area.id)", kind: .restArea,
                title: area.name, subtitle: area.subtitle,
                distanceM: area.distanceM, restArea: area)
        }
        return ids.compactMap { byId[$0] }.sorted { $0.distanceM < $1.distanceM }
    }

    /// 경로 상세 목록의 휴게소 카드에 충전기(NACS·DC콤보) 아이콘이나 기수 타일이
    /// 하나라도 그려지는지. 휴게소가 없거나 충전기 표시가 하나도 없으면
    /// 하단 범례(NACS · DC콤보 · 사용가능/전체)를 숨긴다.
    /// 매칭된 충전기가 없는 졸음쉼터는 자리표시 타일을 그리지 않으므로 범례에도 넣지 않는다(0.7.130).
    private func showsRestChargerLegend(_ items: [RouteTimelineItem]) -> Bool {
        items.contains { item in
            guard item.kind == .restArea,
                  let area = item.restArea,
                  restAreaShowsChargers(area) else { return false }
            let chargers = area.chargers
            if !chargers.brands.isEmpty { return true }
            return chargers.dataAvailable && chargers.hasAnyConnector
        }
    }

    /// 경로 상세가 비었을 때의 안내 문구(0.7.130: '휴게소만' 필터 문구 추가).
    private func detailEmptyMessage(_ guide: RouteGuide) -> String {
        if guide.restInfoNote.contains("찾는 중") &&
            (restOnlyActive || guide.upcomingSteps.isEmpty) {
            return "휴게소 정보를 조회 중이에요"
        }
        if restOnlyActive {
            if guide.restInfoNote.contains("없어요") { return "정방향으로 확인된 남은 휴게소와 졸음쉼터가 없어요" }
            return guide.restInfoNote.isEmpty ? "휴게소 정보를 조회 중이에요" : "휴게소 정보를 확인하지 못했어요"
        }
        return guide.upcomingSteps.isEmpty && guide.restAreas.isEmpty
            ? "남은 분기점과 휴게소가 없어요"
            : "경로를 받아오면 분기점과 휴게소가 여기에 보여요"
    }

    /// 경로 상세 헤더의 '휴게소만' 토글 칩.
    private var restOnlyFilterChip: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { restOnlyFilter.toggle() }
        } label: {
            Text("휴게소만")
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(restOnlyFilter ? Color.white : DriveTheme.textSecondary)
                .padding(.horizontal, 11)
                .frame(minHeight: 32)
                .background(restOnlyFilter ? DriveTheme.green : DriveTheme.card)
                .clipShape(Capsule())
                .overlay(
                    Capsule().stroke(restOnlyFilter ? DriveTheme.green : Color.white.opacity(0.18),
                                     lineWidth: 1)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("휴게소만 보기")
    }

    private func routeDetailPanel(_ guide: RouteGuide?, listMaxHeight: CGFloat,
                                  finalName: String? = nil) -> some View {
        let items = guide.map { detailTimelineItems($0) } ?? []
        let showChargerLegend = showsRestChargerLegend(items)
        let legDistances = RouteDetailSupport.timelineLegDistances(items.map(\.distanceM))
        return VStack(alignment: .leading, spacing: 0) {
            // 헤더의 제목·접기를 누르면 바로 접힌다(상단 목적지 카드의 '접기'와 같은 동작).
            // 고속도로 진입 전에도 휴게소만 필터를 사용할 수 있다.
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { routePanelExpanded = false }
                } label: {
                    Text("경로 상세")
                        .font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                restOnlyFilterChip
                Spacer(minLength: 8)
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { routePanelExpanded = false }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 12, weight: .bold))
                        Text("접기")
                            .font(.system(size: 14, weight: .bold))
                    }
                    .foregroundStyle(DriveTheme.textSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)
            Group {
                if let plan = model.autoSwitchDetailPlan,
                   finalDetailGuide.detailPlanID == plan.id,
                   guide != nil, !finalDetailGuide.detailState.isEmpty {
                    Text(finalDetailGuide.detailState)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DriveTheme.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else if let note = guide?.restInfoNote, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DriveTheme.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)

            if let finalName {
                Text("최종 목적지 · \(finalName)")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(DriveTheme.textPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }

            // 0.8.5: 자동 전환 중에는 하단 바에 최종 목적지가 보이므로, 펼친 패널 맨 위에
            // 지금 향하는 정차지 이름(예: `추천경로 경유지 2 · 노들로`)을 한 줄로 보여 준다.
            if let barInfo = model.activeRouteBarInfo {
                let currentLine = barInfo.currentRoad.isEmpty
                    ? barInfo.currentName
                    : "\(barInfo.currentName) · \(barInfo.currentRoad)"
                HStack(spacing: 6) {
                    Image(systemName: "location.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DriveTheme.blue)
                    Text(currentLine)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }

            if items.isEmpty {
                Text(guide.map { detailEmptyMessage($0) }
                    ?? (model.autoSwitchDetailPlan.map { finalDetailGuide.detailPlanID == $0.id } == true
                        && !finalDetailGuide.detailState.isEmpty ? finalDetailGuide.detailState
                        : "최종 목적지까지 경로 조회 중…"))
                    .font(.system(size: 17))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
            } else {
                Text("구간 거리 · 첫 지점은 현재 위치부터")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DriveTheme.textTertiary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
                // 패널 안에서만 스크롤한다. 펼쳐진 패널은 아래 속도계·하단 카드를 밀어내지 않고
                // 그 위를 덮으므로, 바깥 화면은 제자리에 그대로 있다.
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 10) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            routeTimelineCard(item, legDistanceM: legDistances[index])
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
                    .padding(.bottom, 10)
                }
                // 최대 높이 제한 안에서 내용이 넘치면 패널 안에서 스크롤된다.
                // 바깥 ScrollView는 패널이 펼쳐진 동안 비활성화(.scrollDisabled)된다.
                .frame(maxHeight: listMaxHeight)
                .clipped()
            }

            if showChargerLegend {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) {
                        HStack(spacing: 6) {
                            RestChargerIconView(icon: .nacs, size: 30)
                            Text("NACS")
                        }
                        HStack(spacing: 6) {
                            RestChargerIconView(icon: .dcCombo, size: 30)
                            Text("DC콤보")
                        }
                        Text("사용가능/전체")
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 15, weight: .semibold))
                    if exDataKey.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("설정에서 한국도로공사 키를 넣으면 방면이 확인된 휴게소만 나와요")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    if dataGoKrKey.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text("설정에서 공공데이터포털 키를 넣으면 휴게소별 실시간 충전 기수가 나와요")
                            .font(.system(size: 13, weight: .semibold))
                    }
                }
                .foregroundStyle(DriveTheme.textTertiary)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 14)
            } else if !items.isEmpty {
                // 범례를 숨긴 패널도 목록 카드가 카드 하단에 붙지 않게 여백만 둔다.
                Color.clear.frame(height: 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 불투명 다크 카드 + 은은한 테두리·그림자로 아래 속도계 글자와 겹쳐도 잘 읽히게 한다.
        .background(DriveTheme.cardRaised)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.13), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.65), radius: 20, x: 0, y: 12)
    }

    /// 경로 상세에서 휴게소 아이콘·이름을 눌렀을 때, 내비 모드에서 장소를 고를 때와
    /// 같은 팝업(NaviPlacePromptOverlay)을 띄운다(0.7.132).
    /// 기본 선택은 '경유지로 추가'이고, 지금 최종 목적지가 있으면 그대로 두고 앞에 끼운다.
    /// 확정하면 앱 내비 목적지·경유지·주행기록과 내비 경로(KNTrip)에 업무용/개인용까지 포함해 반영한다.
    private func presentRestAreaWaypointPrompt(_ restArea: RouteRestArea) {
        guard restArea.hasVerifiedEntry else {
            restInsertionErrorText = "이 휴게소는 실제 진입 위치가 확인되지 않았어요. 목적지 검색에서 정확한 장소를 확인해 주세요."
            restInsertionError = true
            return
        }
        let place = DestinationPlace(name: restArea.name, roadAddress: "", lotAddress: "",
                                     latitude: restArea.latitude, longitude: restArea.longitude)
        if let plan = model.autoSwitchDetailPlan {
            guard let insertion = finalDetailGuide.restInsertionIndex(restArea, plan: plan),
                  let prompt = model.activeRestStopPrompt(place: place, facilityID: restArea.id,
                        planID: plan.id, remainingInsertionIndex: insertion) else {
                restInsertionErrorText = "현재 경로 또는 휴게소 진입 위치를 확인할 수 없어요. 경로를 갱신한 후 안전하게 정차한 상태에서 다시 시도해 주세요."
                restInsertionError = true
                return
            }
            kakaoSafety.naviRoutePrompt = prompt
            return
        }
        // Already-sent vehicle batch is not a mutable local queue.
        if model.activeRouteIsBatch {
            restInsertionErrorText = "일괄 전송한 차량 경로는 여기서 변경하지 않아요. 정차 후 목적지 화면에서 경유지를 수정해 주세요."
            restInsertionError = true
            return
        }
        kakaoSafety.naviRoutePrompt = NaviPlacePrompt(
            place: place, suggestedRole: .waypoint,
            currentGoal: latestDestination()?.place, kind: .place,
            source: .manualSearch, tripSignature: nil)
    }

    /// 경로 상세 카드 상단 [아이콘 + 이름 + 거리]. 휴게소는 오른쪽 끝에 + 표시를 둬
    /// 눌러서 경유지로 추가할 수 있음을 알린다(0.7.132).
    private func routeTimelineHeader(_ item: RouteTimelineItem, isRestArea: Bool, legDistanceM: Double?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if isRestArea {
                RestChargerIconView(icon: .restArea, size: 52)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                    TurnIcon(symbol: item.symbol
                                ?? RouteGuide.symbolName(type: item.guideType, guidance: item.subtitle.isEmpty ? item.title : item.subtitle),
                             size: 26, weight: .bold)
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                .frame(width: 54, height: 54)
            }

            Text(item.title)
                .font(.system(size: 23, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(isRestArea ? 3 : 2)
                .minimumScaleFactor(0.8)
                .layoutPriority(1)

            Spacer(minLength: 6)

            Text(legDistanceM.map { distanceText($0) } ?? "—")
                .font(.system(size: 22, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)

            if isRestArea {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(DriveTheme.green)
            }
        }
        .contentShape(Rectangle())
    }

    /// A 카드형: 휴게소·분기점마다 큰 카드. 이름은 휴게소와 분기점 모두 같은 크기로 크게.
    /// 휴게소 카드는 상단 [휴게소 아이콘 + 이름 + 거리] 아래 구분선을 두고,
    /// 그 밑에 운영사(브랜드)별로 한 줄씩 [브랜드명] + [NACS 타일][DC콤보 타일]을 놓는다.
    private func routeTimelineCard(_ item: RouteTimelineItem, legDistanceM: Double?) -> some View {
        let isRestArea = item.kind == .restArea
        let restArea = item.restArea
        return VStack(alignment: .leading, spacing: 0) {
            // 휴게소 카드의 아이콘·이름·거리를 누르면 내비 모드에서 장소를 고를 때와
            // 같은 경유지 추가 팝업(경유지/새 목적지 · 업무용/개인용)이 뜬다(0.7.132).
            if let restArea {
                Button {
                    presentRestAreaWaypointPrompt(restArea)
                } label: {
                    routeTimelineHeader(item, isRestArea: true, legDistanceM: legDistanceM)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(restArea.name) 경유지로 추가")
                .accessibilityHint("경유지 여부와 업무용 토글을 고르는 팝업이 열립니다")
            } else {
                routeTimelineHeader(item, isRestArea: false, legDistanceM: legDistanceM)
            }

            if isRestArea {
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(2)
                        .padding(.top, 6)
                }
                if let restArea, restAreaShowsChargers(restArea) {
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 1)
                        .padding(.top, 10)
                    restChargerBrandRows(restArea.chargers)
                        .padding(.top, 8)
                    let note = restArea.chargers.statusNote
                    if !note.isEmpty {
                        Text(note)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DriveTheme.textTertiary)
                            .padding(.top, 6)
                    }
                }
            } else if !item.subtitle.isEmpty {
                HStack(spacing: 8) {
                    Text(item.subtitle)
                        .font(.system(size: 17))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                }
                .padding(.top, 6)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(isRestArea ? 0.06 : 0.035))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isRestArea ? DriveTheme.green.opacity(0.35) : DriveTheme.stroke,
                        lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
    }

    /// 휴게소 카드의 브랜드별 줄. 브랜드마다 NACS → DC콤보 순서 고정.
    /// 브랜드 정보가 없으면 기존처럼 안내 문구나 자리표시 타일을 보여 준다.
    @ViewBuilder
    private func restChargerBrandRows(_ chargers: RestAreaChargers) -> some View {
        if chargers.brands.isEmpty {
            HStack(spacing: 8) {
                if chargers.dataAvailable {
                    if chargers.hasAnyConnector {
                        if let nacs = chargers.nacs {
                            chargerTile(icon: .nacs, label: "NACS", count: nacs)
                        }
                        if let combo = chargers.combo {
                            chargerTile(icon: .dcCombo, label: "DC콤보", count: combo)
                        }
                    } else {
                        Text("NACS·DC콤보 없음")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DriveTheme.textTertiary)
                    }
                } else {
                    Text("충전기 정보 미확인")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DriveTheme.textTertiary)
                }
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(chargers.brands) { group in
                    HStack(spacing: 8) {
                        Text(group.brand)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 8)
                        if let nacs = group.nacs {
                            chargerTile(icon: .nacs, label: "NACS", count: nacs)
                        }
                        if let combo = group.combo {
                            chargerTile(icon: .dcCombo, label: "DC콤보", count: combo)
                        }
                    }
                }
            }
        }
    }

    /// 운영사 한 곳이 가진 NACS·DC콤보 타일 (아이콘 + 사용가능/전체).
    /// 가용 대수 색상: 없음·전체 불명 빨강, 1대만 남았거나 사용가능 비율 30% 이하 주황, 그 외 초록.
    private func chargerTile(icon: RestChargerIcon, label: String, count: ChargerCount?,
                             placeholder: Bool = false) -> some View {
        let available = count?.available
        let countColor: Color = {
            guard let available else {
                return placeholder ? DriveTheme.textTertiary : DriveTheme.textSecondary
            }
            let total = count?.total ?? 0
            if available <= 0 || total <= 0 { return DriveTheme.red }
            if available == 1 || Double(available) / Double(total) <= 0.30 { return DriveTheme.orange }
            return DriveTheme.green
        }()
        let tint: Color = {
            switch icon {
            case .nacs: return DriveTheme.red
            case .dcCombo: return DriveTheme.blue
            case .restArea: return DriveTheme.green
            }
        }()
        return HStack(spacing: 6) {
            RestChargerIconView(icon: icon, size: 38)
            Text(count?.text ?? "?")
                .font(.system(size: 17, weight: .heavy))
                .foregroundStyle(countColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.leading, 5)
        .padding(.trailing, 12)
        .frame(height: 44)
        .background(tint.opacity(placeholder ? 0.07 : 0.16))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(tint.opacity(placeholder ? 0.22 : 0.55), lineWidth: 0.9)
        )
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .opacity(placeholder ? 0.8 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(count?.text ?? "확인 전")")
    }

    private func routeDestinationCard(_ destination: String, sample: VehicleSample) -> some View {
        // 경유지 자동 전환 중에는 최종 목적지 기준 남은 거리·도착 시각으로 보여 준다(0.7.182).
        let finalRemaining = model.autoSwitchFinalRemaining(guideDurationSec: (sample.routeMinutesToArrival ?? .nan) * 60,
                                                            guideRemainingM: (sample.routeKmToArrival ?? .nan) * 1000)
        let approx = finalRemaining?.source == .estimate ? "약 " : ""
        return HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.18))
                Image(systemName: "location.north.fill")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Color.white)
            }
            .frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text(destination)
                    .font(.system(size: 24, weight: .heavy))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 10) {
                    if let km = finalRemaining.map({ $0.meters / 1000 }) ?? sample.routeKmToArrival {
                        Text(approx + String(format: "%.1f km 남음", km))
                    }
                    if let minutes = finalRemaining.map({ $0.seconds / 60 }) ?? sample.routeMinutesToArrival {
                        Text("\(approx)\(arrivalText(minutes)) 도착")
                    }
                    if let source = finalRemaining?.source, source != .estimate {
                        Text(source.label)
                    }
                    // 0.7.147: 파란 목적지 카드에는 도착 배터리를 표시하지 않는다.
                    // 도착 예상 잔량은 계기판 배터리 칸을 탭해 1·2안으로 볼 수 있다.
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DriveTheme.blue)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            guard model.autoSwitchDetailPlan != nil else { return }
            withAnimation(.easeInOut(duration: 0.28)) { routePanelExpanded.toggle() }
        }
    }

    private var emptyDestinationCard: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(DriveTheme.cardRaised)
                Image(systemName: "location.north.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
            .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text("목적지 없음")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Text("목적지 탭에서 보내면 안내가 여기에 떠요")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: 속도 표시 — 기어·속도·단속 아이콘
    //
    // 0.7.130: 계기판 원형 게이지(회색 트랙·눈금·가속/회생 호)를 걷어 냈다.
    // 기어(P R N D)·큰 속도·km/h만 남기고, 프레임 크기는 그대로 유지해
    // 단속 아이콘·차선 안내의 저장된 위치가 그대로 맞도록 둔다.

    /// 빨간 번쩍임 조건: 단속구간 안에서 현재 속도가 설정 퍼센테이지
    /// 이상일 때만 번쩍인다. 카메라가 잡혔다는 이유만으로는 번쩍이지
    /// 않는다(0km/h에서도 빨개지던 약한 번쩍임 제거, 0.7.77).
    private var cameraWarningActive: Bool {
        // 판정은 AppModel이 설정 퍼센트 하나로 계산해 OverSpeedWarning에 넣는다.
        // 여기서 따로 계산하면 경고음과 타이밍이 다시 어긋난다(0.7.135).
        overSpeedWarning.isActive
    }

    /// 표시할 속도. PiP와 같은 GPS 우선 기준(폰 GPS가 없거나 10초 지났을 때만 차량 BLE).
    /// BLE 미연결('연결 대기 중')에는 걸음 속도를 차량 속도로 채우지 않는다(0.7.120).
    /// 주행 중 일시 공백(0.7.125)에는 isDrivingContinuity로 폰 GPS 속도를 계속 보여 준다.
    /// 0.7.182: 앱 재시작 직후·다른 앱 다녀온 뒤 BLE 재연결 중에는 폰 GPS가 자동차 속도면 그 값을,
    /// 아니면 마지막 정상 속도를 바로 보여 줘 속도계가 비지 않게 한다. BLE 샘플이 오면 즉시 전환된다.
    private func displayedSpeed(_ sample: VehicleSample?) -> Double {
        if model.isDrivingContinuity {
            return liveState.displaySpeedKmh ?? sample?.speedKmh ?? 0
        }
        if let phoneSpeed = model.recentPhoneDrivingSpeedKmh { return phoneSpeed }
        if model.isShowingStaleDisplay { return model.displaySample?.speedKmh ?? 0 }
        return 0
    }

    /// BLE 샘플이 살아 있지 않아도 표시할 속도가 있는지(폰 GPS 또는 마지막 정상 속도).
    private var hasFallbackSpeed: Bool {
        if model.isDrivingContinuity { return true }
        if model.recentPhoneDrivingSpeedKmh != nil { return true }
        return model.isShowingStaleDisplay && model.displaySample?.speedKmh != nil
    }

    /// 단속 아이콘 종류(구간 > 후면 > 일반 순, 아이콘 표시 우선순위와 같다).
    private func cameraAlertKind(_ camera: CameraAlert) -> CameraAlertKind {
        if camera.isSection { return .section }
        if camera.isBackward { return .backward }
        return .general
    }

    /// 단속 아이콘 배치(0.7.128): 종류별로 저장된 크기(%)·좌우/상하 오프셋(pt)을 읽는다.
    private func cameraPlacement(_ camera: CameraAlert) -> CameraAlertPlacement {
        DriveSettings.cameraPlacement(cameraAlertKind(camera))
    }

    private func gauge(sample: VehicleSample?) -> some View {
        // 주행 연속(0.7.125)이면 공백 중에도 속도·기어·과속 표시를 유지한다.
        let connected = model.isDrivingContinuity
        let showsSpeed = hasFallbackSpeed
        let speed = displayedSpeed(sample)
        let over = connected && (sample.map(isOverLimit) ?? false)
        return ZStack {
            // 원형 트랙을 걷어 낸 뒤에도 예전과 같은 정사각 프레임을 지키는 투명 바탕.
            // 단속 아이콘(우하단 기준)·차선 안내의 저장된 위치가 그대로 맞도록 한다.
            Color.clear
                .allowsHitTesting(false)
            // 설정 퍼센테이지 이상 속도에서만 속도계 영역을 빨갛게 번쩍인다(0.7.130: 원형 게이지 제거).
            // 0.8.9: 딱 떨어지는 둥근 사각 테두리 박스를 없애고, 목적지 바 아래부터 배터리 행 위까지
            // 좌우 화면 끝까지 닿는 사각 구역에 테두리 없이 사방이 부드럽게 번지는 붉은 면광을 깐다(시안 1).
            // 면광은 속도 숫자·기어·차선·단속 표지판 뒤 레이어에 둔다.
            if cameraWarningActive {
                OverSpeedGlowBackdrop()
                    .padding(.horizontal, -(38 + DashboardMetrics.horizontalPadding))
                    .opacity(cameraPulseOn ? 1 : 0.18)
                    .animation(.easeInOut(duration: 0.55)
                        .repeatForever(autoreverses: true), value: cameraPulseOn)
                    .onAppear { cameraPulseOn = true }
                    .onDisappear { cameraPulseOn = false }
                    .allowsHitTesting(false)
            }
            // 0.7.141: 편집기 배경과 같은 공용 속도 블록(기어·속도·km/h)을 쓴다.
            DashboardSpeedCluster(highlightedGear: gearLabel(sample),
                                  speedText: showsSpeed ? "\(Int(speed))" : "-",
                                  speedColor: over ? DriveTheme.red : Color.white,
                                  assistedDriving: model.isAssistedDriving,
                                  assistedDrivingLastActive: model.fsdPresentation.showsLastActiveBadge)
            // Keep the editable badge position; a historical/updating badge is gray.
            // Only a fresh positive observation can show the green active badge.
            if let badge = model.fsdPresentation.badge {
                AssistedDrivingBadgeOverlay(state: badge)
            }
            // 단속 카메라가 잡혀 있으면 카메라 제한속도 표지판과 남은 거리 배지를
            // 우측 하단에 띄운다. 카메라가 없으면 표지판을 비운다.
            if let camera = activeCamera {
                Group {
                    if camera.isSection {
                        // 0.7.130: 구간단속은 평균속도 상자와 구간 표지판(+남은 거리)을
                        // 각각 독립된 위치·크기로 그린다(표지판이 상자 위에 겹쳐 보이게 순서 유지).
                        let avgPlacement = DriveSettings.cameraPlacement(.sectionAvg)
                        CameraSectionAvgBox(
                            avgSpeedKmh: camera.sectionAvgSpeedKmh,
                            diameter: CameraAlertKind.sectionAvg.baseDiameter
                                * CGFloat(avgPlacement.scale) / 100)
                            .padding(.trailing, 4)
                            .padding(.bottom, 18)
                            .offset(x: CGFloat(avgPlacement.dx), y: CGFloat(avgPlacement.dy))
                        let placement = DriveSettings.cameraPlacement(.section)
                        CameraAlertIcon(
                            limitKmh: camera.limitKmh,
                            // 0.8.52: 실제 진행 객체의 remainDist가 없으면 미확인(거리 배지 없음).
                            distanceM: camera.sectionRemainM.map { Double($0) },
                            isSection: true,
                            isBackward: false,
                            diameter: CameraAlertKind.section.baseDiameter
                                * CGFloat(placement.scale) / 100,
                            showsSectionHeader: false)
                            .padding(.trailing, 4)
                            .padding(.bottom, 18)
                            .offset(x: CGFloat(placement.dx), y: CGFloat(placement.dy))
                    } else {
                        // 단속 중: 종류별 확정 아이콘(일반/후면 + 남은 거리 배지).
                        // 위쪽 단속 카드는 두지 않고 속도 게이지 오른쪽 아래에만 표시한다.
                        // 0.7.128: 크기·위치는 종류별 설정 값을 따른다.
                        let kind = cameraAlertKind(camera)
                        let placement = cameraPlacement(camera)
                        CameraAlertIcon(
                            limitKmh: camera.limitKmh,
                            distanceM: camera.distanceM,
                            isSection: false,
                            isBackward: camera.isBackward,
                            sectionAvgSpeedKmh: nil,
                            diameter: kind.baseDiameter * CGFloat(placement.scale) / 100)
                            .padding(.trailing, 5)
                            .padding(.bottom, 18)
                            .offset(x: CGFloat(placement.dx), y: CGFloat(placement.dy))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        // 테두리 원이 없어져도 프레임(정사각) 크기는 그대로 둬서 단속 아이콘·차선 안내의
        // 저장된 위치와 간격이 그대로 유지되게 한다.
        .padding(.horizontal, 38)
    }

    // MARK: 배터리 · 주행가능

    private func batteryRow(_ sample: VehicleSample) -> some View {
        // 0.7.141: 편집기 배경과 같은 공용 배터리 줄을 쓴다.
        // 0.7.148: 대기 중에는 배터리·주행가능·도착 예상을 모두 비워 '-'로 표시한다.
        // 0.7.149: 표시 기준을 hasVehicleInfoVisible로 옮겼다.
        // 0.7.182: BLE 재연결 중·재시작 직후에는 마지막 정상 배터리·주행가능을 그대로 보여 준다.
        // 0.7.157: 탭하면 도착 예상 순환을 돈다. 기본(-1)은 '최종 목적지'이고,
        // 탭하면 최종 목적지 → 현재 → 경유지 1 → 경유지 2 → 최종 목적지로 순환한다.
        // 현재 정차지는 차량 BLE 값, 뒤 정차지는 소모율 추정이다.
        let continuity = model.hasVehicleInfoVisible
        let stale = model.isShowingStaleDisplay
        let showsInfo = continuity || stale
        let stops = continuity ? model.arrivalBatteryStops(sample: sample) : []
        let carArrival = continuity ? arrivalBatteryPercent(sample) : nil
        // 경로 정차지가 없으면 차량 값 하나로 '최종 목적지'만 순환에 넣는다.
        let cycle: [(label: String, percent: Int, isEstimate: Bool)] = stops.isEmpty
            ? (carArrival.map { [(label: "최종 목적지", percent: $0, isEstimate: false)] } ?? [])
            : stops
        // batteryStopOffset < 0(기본값)이면 cycle의 마지막, 곧 '최종 목적지'를 가리킨다.
        let offset = cycle.isEmpty ? 0
            : (batteryStopOffset < 0 ? cycle.count - 1 : min(batteryStopOffset, cycle.count - 1))
        let selected = cycle.isEmpty ? nil : cycle[offset]
        let mode = continuity ? batteryDisplayMode : DashboardBatteryDisplayMode.current.rawValue
        return DashboardBatteryRowView(percent: showsInfo ? sample.batteryPercent : nil,
                                       rangeKm: showsInfo ? sample.rangeKm : nil,
                                       arrivalPercent: selected?.percent,
                                       arrivalLabel: selected.map {
                                           $0.label == "최종 목적지" ? "최종 도착 예상 배터리" : "\($0.label) 도착 예상 배터리"
                                       },
                                       displayMode: mode) {
            guard !cycle.isEmpty else {
                batteryDisplayMode = DashboardBatteryDisplayMode.current.rawValue
                return
            }
            if batteryDisplayMode != DashboardBatteryDisplayMode.arrivalWithGauge.rawValue {
                batteryDisplayMode = DashboardBatteryDisplayMode.arrivalWithGauge.rawValue
                batteryStopOffset = 0
            } else if offset + 1 < cycle.count {
                batteryStopOffset = offset + 1
            } else {
                batteryDisplayMode = DashboardBatteryDisplayMode.current.rawValue
                batteryStopOffset = 0
            }
        }
    }

    /// 지금 배터리 줄에 보여 줄 도착 예상 잔량(%). 대기 중이거나 목적지·값이 없으면 nil.
    private var visibleArrivalBatteryPercent: Int? {
        guard model.hasVehicleInfoVisible, let sample = model.lastSample else { return nil }
        return arrivalBatteryPercent(sample)
    }

    /// 도착 시 예상 배터리 잔량(%) — 차량 BLE `active_route_energy_at_arrival` 값만 그대로 반올림해 쓴다.
    /// 기온·공조·고도·속도·정체를 무시하는 비례식 계산(0.7.144)은 완전히 제거했다(0.7.147).
    /// 값이 없으면(목적지 없음·필드 누락) nil.
    private func arrivalBatteryPercent(_ sample: VehicleSample) -> Int? {
        model.confirmedArrivalBatteryPercent(sample: sample)
    }

    /// 안내 시작 멘트 중복 방지용 여정 세션 키(0.7.155).
    /// - 자동 전환 켜짐: 전송 그룹 ID만 쓴다. 출발지에서 처음 보내는 경로(stopIndex 0)에서는 시작 멘트가
    ///   나오고, 같은 여정 안에서 다음 목적지로 자동 전환될 때는 키가 같아 시작 멘트를 생략한다.
    /// - 자동 전환 꺼짐: 전송 그룹 + 정차지 단계. 같은 목적지라도 새로 전송하면 새 그룹 ID가 나오고,
    ///   경유지가 다음 단계로 넘어가면 stopIndex가 바뀌어 시작 멘트가 다시 나온다.
    /// 앱 재시작·저장 경로 복원·BLE 재연결에서는 같은 키가 유지돼 시작 멘트를 다시 재생하지 않는다.
    private static func guidanceSessionKey(_ destination: SendRecord) -> String {
        if destination.autoSwitch { return destination.groupId.uuidString }
        return "\(destination.groupId.uuidString)#\(destination.stopIndex)"
    }

    /// 자동 전환으로 다음 정차지(stopIndex > 0)에 넘어가는 안내인지(0.8.4).
    /// 이때는 남은 경유지가 바뀌어 세션 키가 달라지므로 시작 멘트를 저장 키와 무관하게 생략한다.
    private static func suppressesStartGuide(_ destination: SendRecord) -> Bool {
        destination.autoSwitch && destination.stopIndex > 0
    }

    // MARK: 이번 구간 · 주행 시간 · 누적거리

    private func tripSummaryCard(_ sample: VehicleSample) -> some View {
        // 0.7.141: 편집기 배경과 같은 공용 하단 카드를 쓴다.
        // 0.7.148: 대기 중(isDrivingContinuity == false)에는 이번 구간·주행 시간·누적거리를
        // 모두 '-'로 비운다.
        // 0.7.149: 표시 기준을 hasVehicleInfoVisible로 옮겼다.
        let continuity = model.hasVehicleInfoVisible
        return DashboardTripSummaryCardView(distanceText: continuity ? lastTripDistance : "-",
                                            durationText: continuity ? lastTripDuration : "-",
                                            odometerText: continuity ? odometerText(sample) : "-")
    }

    // MARK: 빈 카드 · 하단 안내

    private var emptyCard: some View {
        VStack(spacing: 6) {
            Text(model.isLogging ? "차량 데이터를 기다리는 중" : "아직 차량 데이터가 없습니다")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DriveTheme.textSecondary)
            Text(model.isLogging
                 ? "BLE 연결과 첫 주행 응답이 오면 속도·배터리가 바로 표시돼요"
                 : "설정에서 VIN과 키를 등록하고 기록을 시작하면 속도·배터리가 표시돼요")
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var footer: some View {
        VStack(spacing: 4) {
            if model.vin.isEmpty {
                Text("설정 탭에서 VIN과 키를 등록하면 기록이 시작돼요")
            } else if model.isShowingStaleDisplay {
                // 0.7.182: 마지막 정상 상태를 보여 주는 중임을 작게 알리고, 새 응답이 오면 바로 바뀐다.
                Text("마지막 상태 표시 중 · BLE 재연결 중")
            } else if !kakaoSafety.statusText.isEmpty, !kakaoSafety.isGuiding {
                // '카카오 단속 안내 중'은 0.8.25에서 없앤 맨 윗줄 상태줄에 붙던 문구이고,
                // 여기에는 연결/오류 안내만 남긴다.
                Text(kakaoSafety.statusText)
            } else if model.kakaoNativeKey.isEmpty {
                Text("카카오 단속 안내는 설정에서 네이티브 앱 키를 넣으면 켜져요.")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(DriveTheme.textTertiary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    // MARK: 값 계산

    private var overSpeedFactorValue: Double {
        1 + Double(max(0, overSpeedPercent)) / 100
    }

    /// 지금 화면에 띄울 단속 카메라 안내 (설정이 꺼져 있거나 BLE 미연결이면 nil).
    private var activeCamera: CameraAlert? {
        guard cameraAlerts, model.isDrivingContinuity else { return nil }
        return kakaoSafety.alert
    }

    private var lastLeg: TripLeg? {
        model.legs.max { $0.startAt < $1.startAt }
    }

    private var lastTripDistance: String {
        // 0.7.182: 경유지 자동 전환 중에는 정차지가 바뀌어도 출발지→최종 목적지까지
        // 누적 주행 거리로 끊지 않고 보여 준다. 자동 전환이 꺼져 있으면 정차지별 기존 표시.
        if let routeKm = model.autoSwitchRouteDrivenKm {
            return String(format: "%.1f km", routeKm)
        }
        // 구간이 끝나기 전에도 이번 구간 거리가 바로 보이게 한다.
        if model.isRecordingTrip {
            return String(format: "%.1f km", model.activeTripDistanceKm)
        }
        guard let leg = lastLeg else { return "-" }
        return String(format: "%.1f km", leg.distanceKm)
    }

    private var lastTripDuration: String {
        let seconds: Int
        // 0.7.182: 경유지 자동 전환 중에는 정차지 전환·재전송으로 타이머를 리셋하지 않고
        // 경로 시작부터 이어서 센다. 자동 전환이 꺼져 있으면 정차지별 기존 표시.
        if let routeSeconds = model.autoSwitchRouteElapsedSeconds {
            seconds = max(0, Int(routeSeconds))
        } else if model.isRecordingTrip {
            seconds = max(0, Int(model.activeTripDurationSeconds))
        } else if let leg = lastLeg {
            seconds = max(0, Int(leg.endAt.timeIntervalSince(leg.startAt)))
        } else {
            return "-"
        }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let rest = seconds % 60
        // 한 시간이 넘는 주행은 시:분:초로 보여 준다.
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, rest) }
        return String(format: "%02d:%02d", minutes, rest)
    }

    private func odometerText(_ sample: VehicleSample) -> String {
        guard let km = sample.odometerKm else { return "-" }
        // 0.7.138: 누적거리는 소수점 없이 정수로 표시한다(예: 167,610).
        return Self.odometerFormatter.string(from: NSNumber(value: km)) ?? String(format: "%.0f", km)
    }

    private func gearLabel(_ sample: VehicleSample?) -> String {
        if model.isDrivingContinuity { return sample?.gear.label ?? "-" }
        // BLE 재연결 중·재시작 직후에는 마지막 기어를 그대로 보여 준다(0.7.182).
        if model.isShowingStaleDisplay, let gear = model.displaySample?.gear, gear != .unknown {
            return gear.label
        }
        return "-"
    }

    private func guideMatchesLatest(_ guide: RouteGuide, _ latest: SendRecord) -> Bool {
        let guideName = Self.normalizedPlaceName(guide.destinationName)
        let latestName = Self.normalizedPlaceName(latest.placeName)
        return guideName == latestName || guideName.contains(latestName) || latestName.contains(guideName)
    }

    /// 도착 확정 래치. 같은 전송 그룹은 새 목적지를 보낼 때까지 안내·카드를 되살리지 않는다.
    private func latchArrival(_ destination: SendRecord, reason: String) {
        if destination.stopIndex < destination.stopCount - 1,
           destination.isAutoRouteWaypoint == true,
           model.holdAutomaticPinForManual(reason: "차량 경유지 도착") { return }
        guidanceArrivedGroupId = destination.groupId.uuidString
        // 최종 목적지 도착이면 저장된 경유 경로까지 지운다.
        // 경유지 도착 래치에서는 다음 목적지 자동 전환이 이어져야 하므로 지우지 않는다.
        if destination.stopIndex >= destination.stopCount - 1 {
            model.clearPersistedRouteState(reason: reason)
        }
        holdGuidance(destination, reason: reason)
    }

    /// 경로 안내 표시를 접는다(2026-12-18 확정 규칙).
    /// - 차에 같은 목적지가 살아 있는 채로 다시 달리면 팝업 없이 바로 이어서 안내한다.
    /// - 차 목적지가 사라졌으면(도착·안내 종료) 이 상태 그대로 두어 되살아나지 않게 한다.
    /// 화면 안내와 함께 잠금화면 표시의 목적지·안내 문구도 지운다.
    private func holdGuidance(_ destination: SendRecord, reason: String) {
        let groupId = destination.groupId.uuidString
        // 이미 접혀 있고 지울 안내도 없으면 같은 정리를 매 샘플 되풀이하지 않는다.
        let hadDisplay = guidanceHeldGroupId != groupId
            || routeGuide.guide != nil || routePanelExpanded
        if guidanceHeldGroupId != groupId { guidanceHeldGroupId = groupId }
        if routePanelExpanded { routePanelExpanded = false }
        if routeGuide.guide != nil { routeGuide.clear() }
        guard hadDisplay else { return }
        #if canImport(ActivityKit)
        // 화면에서 안내를 접었으면 잠금화면 표시에서도 목적지·안내 문구를 지운다.
        liveActivity.clearDestination(reason: reason)
        #endif
    }

    /// 앱 시작·차량 연결 시점에 남아 있는 안내를 정리한다.
    /// - 날짜가 바뀐 전송
    /// - P 진입 후 5분 경과 (앱이 꺼져 있던 시간 포함)
    /// - 마지막 안내 갱신 후 5분 경과 (주행 중이 아닐 때)
    /// 중 하나면 안내 표시를 접는다. 주행 중이면 안내를 끊지 않고 갱신 시각만 새로 잡는다.
    /// 접기만 하고 안내 자체를 끝내지는 않으므로, 차에 목적지가 살아 있으면 다시 달릴 때 이어진다.
    private func expireStaleGuidanceIfNeeded(now: Date, gear: Gear?) {
        guard let destination = latestDestination() else {
            // 12시간 지난 전송은 안내 대상이 아니다. 차에 남은 목적지 카드는
            // destinationCard가 차량 목적지로 그대로 보여 준다.
            if routeGuide.guide != nil { routeGuide.clear() }
            return
        }
        let groupId = destination.groupId.uuidString
        // 새 목적지를 보내면 이전 그룹의 접힘·소실 상태는 의미가 없다.
        if !guidanceGroupId.isEmpty, guidanceGroupId != groupId {
            guidanceHeldGroupId = ""
            guidanceCarConfirmedGroupId = ""
            guidanceEndedGroupId = ""
            guidanceArrivedGroupId = ""
            sessionCarConfirmedGroupIds.removeAll()
            carDestinationMissingSince = nil
            guidanceParkedAt = 0
            guidanceUpdatedAt = 0
        }
        if guidanceArrivedGroupId == groupId {
            if routeGuide.guide != nil { routeGuide.clear() }
            return
        }
        if guidanceHeldGroupId == groupId { return }
        if gear?.isDriving == true { return }
        if model.routeQueueVisible, model.isDrivingContinuity,
           model.lastSample?.gear.isDriving == true || model.recentPhoneDrivingSpeedKmh != nil { return }
        // 카카오내비 SDK 경로 안내(KNTrip)가 살아 있으면 주행 중으로 보고
        // 목적지 안내를 오래된 것으로 접지 않는다(0.7.119).
        if KakaoSafetyService.shared.sdkGuide != nil { return }

        let nowTs = now.timeIntervalSince1970
        let sentAnotherDay = !Calendar.current.isDate(destination.sentAt, inSameDayAs: now)
        let parkedLong = guidanceParkedAt > 0 && nowTs - guidanceParkedAt >= 300
        // 구버전에서 올라온 경우 갱신 시각이 없으므로 전송 시각을 기준으로 본다.
        let lastUpdated = guidanceUpdatedAt > 0 && guidanceGroupId == groupId
            ? guidanceUpdatedAt
            : destination.sentAt.timeIntervalSince1970
        let staleLong = nowTs - lastUpdated >= 300
        if sentAnotherDay || parkedLong || staleLong {
            holdGuidance(destination, reason: "오래된 안내 접힘")
        }
    }

    /// 차 목적지와 앱 안내를 매 샘플마다 맞춘다(2026-12-18 확정 규칙).
    /// 1) 차 목적지가 전송 유예(30초) 뒤에도 10초 이상 비어 있으면(도착·안내 종료)
    ///    앱 안내와 잠금화면 안내를 함께 끝낸다. 예전에 차 목적지를 한 번 확인한 그룹인지는
    ///    따지지 않는다(앱 재실행·반영 지연으로 확인 기록이 없어도 남지 않게).
    ///    이때 차가 목적지까지 0km(도착)를 알려 준 뒤 비웠으면 도착으로 래치하고, 그 밖의
    ///    소실(차에서 안내 종료·취소)은 표시만 접는다(0.7.124).
    /// 2) 차가 들고 있는 목적지와 명백히 다르면 앱 안내만 조용히 정리한다.
    /// 3) P 5분은 표시만 접고, 다시 달리면 차에 같은 목적지가 살아 있을 때 묻지 않고 이어서 안내한다.
    ///
    /// 0.7.124: 거리(50m/150m)나 저속(D단 speedKmh <= 15)만으로 미리 도착 처리(latchArrival)하던
    /// 조건을 모두 제거했다. 도착은 차량 내비 목적지 소실(0km 도착 후)·카카오내비 SDK 안내 종료
    /// (onSdkGuideEnded)·P/미갱신 5분 경과(접힘)로만 판단한다. 「도착해야 도착으로」.
    private func updateGuidanceExpiry(sample: VehicleSample) {
        // 내비 모드에서 경로 변경·목적지 선택 팝업을 답하는 동안에는 예전 목적지 기준 만료·불일치
        // 정리를 멈춘다(0.7.118).
        if kakaoSafety.naviRoutePrompt != nil { return }
        // 연결 직후 첫 샘플에서도 밤사이 안내가 되살아나지 않게 먼저 정리한다.
        expireStaleGuidanceIfNeeded(now: sample.date, gear: sample.gear)
        // 0.8.9: 차에서 직접 지정한 목적지 자동 수신. 앱이 안내 중인 목적지가 없거나 차 목적지와 다를 때
        // 디바운스·캐시를 거쳐 즐겨찾기(집·회사·프리셋·최근 보낸 곳) → 카카오 검색으로 좌표를 찾아 안내한다.
        considerCarDestinationAdoption(sample: sample)
        guard let destination = latestDestination() else {
            if routeGuide.guide != nil { routeGuide.clear() }
            return
        }
        let groupId = destination.groupId.uuidString
        if guidanceArrivedGroupId == groupId {
            if routeGuide.guide != nil { routeGuide.clear() }
            return
        }
        // 내비 모드(KNNaviView)에서 직접 고른 목적지는 차량 내비가 아니라 앱 내비(KNSDK)가
        // 경로의 기준이므로, 차 목적지 유무·불일치로 앱 안내를 지우지 않는다(0.7.118).
        let naviPicked = destination.naviPicked == true
        // 주행 데이터를 못 받은 샘플(일시 실패·유예 초과)로는 차 목적지 유무·속도를 판정하지 않는다(0.7.119).
        // 기어가 캐시로 남아 있어도 이번 응답에 driveState가 없었으면 믿지 않는다.
        let carStateKnown = sample.driveStateFresh && sample.gear != .unknown
        let carHasDestination = !naviPicked && carStateKnown && carDestinationIsSet(sample)
        let gracePassed = sample.date.timeIntervalSince(destination.sentAt) >= Self.guidanceSwitchGrace

        // 차가 목적지를 들고 있는 동안 마지막 남은 거리를 기록해 둔다(0.7.124).
        // 차가 목적지를 비운 뒤 이 값(또는 그 직전)이 0km였을 때만 도착으로 래치한다.
        if carHasDestination, let km = sample.routeKmToArrival {
            lastCarRouteKmToArrival = km
            lastCarRouteKmGroupId = groupId
        }
        // 0.7.124: GPS 직선거리(150m/50m/20m)·남은 거리·D단 저속(<=15km/h)으로 미리 도착 처리하지 않는다.
        // 「도착해야 도착으로」 — 실제 도착·종료는 차 목적지 소실(0km 도착 후), SDK 안내 종료,
        // P 5분·미갱신 5분 경과(접힘)로만 판단한다.

        if !naviPicked {
            if carHasDestination {
                // 차가 이 목적지를 실제로 들고 있는 것을 확인했다(0.7.127: 앱 안내 목적지와
                // 일치할 때만 이번 실행 확인으로 기록한다. 일시 실패 샘플로는 기록하지 않는다).
                if destinationMatches(car: sample.routeDestination ?? "", record: destination) {
                    if guidanceCarConfirmedGroupId != groupId { guidanceCarConfirmedGroupId = groupId }
                    if !sessionCarConfirmedGroupIds.contains(destination.groupId) {
                        sessionCarConfirmedGroupIds.insert(destination.groupId)
                    }
                }
                if carDestinationMissingSince != nil { carDestinationMissingSince = nil }
            } else if !carStateKnown {
                // 주행 데이터를 못 받은 샘플(fault 25 등 일시 실패): 차에 목적지가 없다고 판정하지 않는다.
                // 세던 소실 시간도 지우지 않아, 실패 샘플에서 안내를 접었다가 다음 성공 샘플에
                // 다시 띄우는 깜빡임을 막는다(0.7.119).
            } else if !gracePassed {
                // 전송 직후 유예 동안은 차에 목적지가 아직 반영되지 않았을 수 있어 세지 않는다.
                if carDestinationMissingSince != nil { carDestinationMissingSince = nil }
            } else {
                // 차에서 목적지가 사라졌다(도착·안내 종료). 예전에는 차가 목적지를 들고 있는 것을
                // 한 번 확인한 그룹에만 적용했지만, 앱 재실행 등으로 확인 기록이 없어도
                // 전송 유예 뒤 10초 이상 차에 목적지가 없으면 앱 안내와 잠금화면 안내를 끝낸다.
                if carDestinationMissingSince == nil { carDestinationMissingSince = sample.date }
                if let since = carDestinationMissingSince,
                   sample.date.timeIntervalSince(since) >= Self.carDestinationMissingGrace {
                    // 차가 목적지까지 0km(도착)를 알려 준 뒤 목적지를 비웠으면 도착으로 확정한다.
                    // 그 밖의 목적지 소실(차에서 안내 종료·취소)은 표시만 접는다(0.7.124).
                    let lastCarKm = lastCarRouteKmGroupId == groupId ? lastCarRouteKmToArrival : nil
                    let carReachedDestination = (sample.routeKmToArrival ?? lastCarKm ?? .infinity) <= 0.05
                    if carReachedDestination {
                        latchArrival(destination, reason: "목적지 도착")
                    } else {
                        holdGuidance(destination, reason: "차 목적지 사라짐")
                    }
                    return
                }
            }
        }

        // 차가 들고 있는 목적지와 앱이 안내할 목적지가 명백히 다르면 앱 안내를 정리한다.
        // (차에서 직접 다른 곳을 찍었거나, 어젯밤 테스트 기록이 최신 기록으로 남아 있을 때)
        // 이번 응답에 driveState가 실제로 온 샘플에서만 판정한다(0.7.119).
        // 0.8.9: 차에서 직접 지정한 목적지일 수 있으니 바로 접지 않는다. 자동 수신이 진행 중이거나
        // 차 값이 이전 정차지 잔상이면 유지하고, 수신에 실패했을 때만 기존처럼 안전운행 모드로 내린다.
        if !naviPicked, carStateKnown, sample.gear.isDriving, carHasDestination, gracePassed,
           !destinationMatches(car: sample.routeDestination ?? "", record: destination) {
            let carRaw = sample.routeDestination ?? ""
            if !keepsGuidanceOnCarMismatch(car: carRaw, sample: sample, destination: destination) {
                clearMismatchedGuidance(destination, carDestination: carRaw)
            }
        }

        if sample.gear == .park {
            if guidanceParkedAt == 0 { guidanceParkedAt = sample.date.timeIntervalSince1970 }
            if sample.date.timeIntervalSince1970 - guidanceParkedAt >= 300 {
                holdGuidance(destination, reason: "P 5분 경과")
            }
        } else if sample.gear.isDriving {
            if guidanceParkedAt != 0 { guidanceParkedAt = 0 }
            // 접어 둔 안내라도 차에 같은 목적지가 살아 있으면 묻지 않고 바로 이어서 안내한다.
            // 단, 사용자가 '안내 종료'를 누른 그룹은 새 목적지를 보낼 때까지 되살리지 않는다.
            if guidanceHeldGroupId == groupId, guidanceEndedGroupId != groupId, guidanceArrivedGroupId != groupId,
               naviPicked || carHasDestination,
               naviPicked || destinationMatches(car: sample.routeDestination ?? "", record: destination) {
                guidanceHeldGroupId = ""
            }
        }
    }

    /// 오래된 안내를 만료 처리한다. 12시간 지난 전송은 안내 대상이 아니다.
    private func latestDestination() -> SendRecord? {
        guard let latest = model.sendRecordsDescending.first,
              Date().timeIntervalSince(latest.sentAt) < 12 * 3600 else { return nil }
        return model.sendRecords
            .filter { $0.groupId == latest.groupId }
            .max { a, b in a.stopIndex == b.stopIndex ? a.sentAt < b.sentAt : a.stopIndex < b.stopIndex }
    }

    /// 목적지를 보낸 직후에는 차의 routeDestination이 아직 이전 값일 수 있어
    /// 이 시간 동안은 불일치로 지우지 않는다.
    private static let guidanceSwitchGrace: TimeInterval = 30
    /// 차 목적지가 비어 보여도 이 시간까지는 기다린다. 차가 목적지를 다시 싣기까지의
    /// 한두 샘플 공백으로 안내를 끄지 않기 위함이다.
    private static let carDestinationMissingGrace: TimeInterval = 10

    /// 앱이 지금 안내해도 되는 목적지. 차가 다른 목적지를 들고 있으면 nil을 돌려준다.
    /// 차에서 직접 다른 곳을 찍었거나 이전 테스트 기록이 남아 있을 때
    /// 오래된 기록으로 엉뚱한 경로를 안내하는 것을 막는다.
    private func guidedDestination(sample: VehicleSample?) -> SendRecord? {
        guard let destination = latestDestination() else { return nil }
        // 도착 래치·접힌 그룹은 폰 GPS 콜백으로도 안내를 되살리지 않는다.
        guard guidanceArrivedGroupId != destination.groupId.uuidString,
              guidanceHeldGroupId != destination.groupId.uuidString,
              guidanceEndedGroupId != destination.groupId.uuidString,
              !model.isRouteQueueRecordSuppressed(groupID: destination.groupId) else { return nil }
        // 차량 BLE 연결이 확인되지 않은 상태(앱 재실행 직후 lastSample == nil, 또는
        // 샘플이 신선하지 않고 주행 연속도 아닌 '연결 대기 중'). 이때는 이번 앱 실행에서
        // 사용자가 실제로 새로 보낸 목적지(sessionSentGroupIds)만 차량 연결 전에도 안내한다.
        // 지난 실행에서 남은 옛 전송 기록은 차에 타서 BLE 연결이 확인되기 전까지
        // 폰 GPS만으로 목적지 배너를 되살리지 않는다(0.7.126).
        let groupId = destination.groupId.uuidString
        let sentThisRun = model.sessionSentGroupIds.contains(destination.groupId)
        // 0.7.182: BLE 샘플이 없어도 폰 GPS 주행(기록 중·진행 중 경로 복원)이면
        // 재시작 직후·BLE 끊김 중에도 저장된 목적지로 암 안내·단속 안내를 이어 간다.
        let vehicleConnected = (sample != nil && (model.isBLESampleFresh || model.isDrivingContinuity))
            || model.isDrivingContinuity || model.hasPhoneDrivingFallback
        if !vehicleConnected {
            return sentThisRun ? destination : nil
        }
        // 내비 모드에서 직접 고른 목적지는 차량 목적지와 무관하게 앱 내비를 유지한다(0.7.118).
        if destination.naviPicked == true { return destination }
        guard let sample else { return destination }
        // 0.7.127: 지난 앱 실행에서 남은 옛 기록(!sentThisRun)은 이번 실행에서 차 목적지
        // 일치를 한 번 확인하기 전(sessionCarConfirmedGroupIds에 없고 앱 안내도 아직 없음)까지
        // 엄격하게 막는다. 이때는 주행 데이터가 신선하고 차가 같은 목적지를 실제로 들고 있는
        // 샘플에서만 이어 간다(0.7.126 규칙은 미확인 상태에만 적용).
        // 한 번 차 목적지와 일치해 안내가 시작된 뒤에는 주행 요청 일시 실패
        // (Operation timed out·fault 25 등 driveStateFresh == false) 샘플 한두 번으로
        // 절대 nil로 끊지 않는다. 차가 목적지를 실제로 비우거나 바꾼 경우는
        // updateGuidanceExpiry의 carConfirmedMissing 10초 유예·불일치 정리가 맡는다.
        let confirmedThisRun = sessionCarConfirmedGroupIds.contains(destination.groupId)
        let guidanceStarted = routeGuide.guide != nil
        if !sentThisRun && !confirmedThisRun && !guidanceStarted {
            guard sample.driveStateFresh, carDestinationIsSet(sample) else { return nil }
            let carRaw = sample.routeDestination ?? ""
            guard destinationMatches(car: carRaw, record: destination) else {
                // 0.8.9: 차에서 직접 지정한 다른 목적지다. 자동 수신이 처리하므로 지금은 옛 기록을
                // 되살리지 않는다(수신에 성공하면 applyCarDestination이 바로 안내를 시작한다).
                return nil
            }
            confirmCarDestination(destination, sample: sample)
            return destination
        }
        // 이번 실행에서 차 목적지 일치를 확인해 안내가 시작된 목적지(또는 이번 실행에서 직접 보낸
        // 목적지). 주행 데이터를 못 받은 샘플(일시 타임아웃·fault 25 등)에서도 이미 안내가
        // 시작된 뒤(이번 실행 확인 또는 앱 안내 살아 있음)에는 절대 끊지 않는다(0.7.127).
        if !sample.driveStateFresh && (confirmedThisRun || guidanceStarted) {
            return destination
        }
        // 전송 직후 유예 동안은 차에 목적지가 아직 반영되지 않았거나 이전 값일 수 있어 그대로 안내한다.
        // 0.8.9: 앱 재시작 뒤 복원된 경로도 전송 직후(30초)면 차 값이 아직 이전 값일 수 있어 같이 유예한다
        // (그동안에는 sentThisRun이 false라 불일치 한 번에 안내가 끊겼다).
        if sample.date.timeIntervalSince(destination.sentAt) < Self.guidanceSwitchGrace {
            return destination
        }
        // 차 목적지 문자열이 없으면 판정하지 않는다. 다만 주행 데이터를 못 받은 샘플(일시 실패)에서는
        // 불일치 등으로 정리된 안내를 되살리지 않도록 안내가 살아 있을 때만 유지한다(0.7.119).
        // 차가 목적지를 실제로 비운 경우는 updateGuidanceExpiry의 10초 유예가 접도록 둔다.
        guard carDestinationIsSet(sample) else {
            if !sample.driveStateFresh { return routeGuide.guide != nil ? destination : nil }
            return destination
        }
        let carRaw = sample.routeDestination ?? ""
        if destinationMatches(car: carRaw, record: destination) {
            // 0.8.9: 폰 GPS로 먼저 시작한 복원 안내도 첫 BLE 샘플에서 차 목적지가 일치하면 이번 실행
            // 확인으로 기록한다(그동안 확인 기록이 없어 다음 번째 어긋난 샘플에 곧장 끊겼다).
            confirmCarDestination(destination, sample: sample)
            return destination
        }
        // 차에서 직접 다른 목적지를 지정한 경우(0.8.9): 바로 접지 않고 자동 수신을 시도한다.
        // 자동 수신이 결과 없음·모호로 끝나면 nil을 돌려 기존처럼 안전운행 모드로 내린다.
        if keepsGuidanceOnCarMismatch(car: carRaw, sample: sample, destination: destination) {
            return destination
        }
        return nil
    }

    // MARK: 차에서 직접 지정한 목적지 자동 수신 (0.8.9)

    /// 차 목적지가 앱 안내 목적지와 일치하는 것을 확인했다.
    /// 이번 실행에서 차 목적지와 일치해 안내를 시작한 그룹으로 기록해 둔다(0.7.127).
    private func confirmCarDestination(_ destination: SendRecord, sample: VehicleSample) {
        guard sample.driveStateFresh else { return }
        let groupId = destination.groupId.uuidString
        if guidanceCarConfirmedGroupId != groupId { guidanceCarConfirmedGroupId = groupId }
        if !sessionCarConfirmedGroupIds.contains(destination.groupId) {
            sessionCarConfirmedGroupIds.insert(destination.groupId)
        }
    }

    /// 같은 로그를 매 샘플 되풀이하지 않게 남긴다.
    private func logCarAdoptOnce(_ key: String, _ message: String, now: Date) {
        let state = carAdoptState
        if state.lastLogKey == key, let at = state.lastLogAt, now.timeIntervalSince(at) < 20 { return }
        state.lastLogKey = key
        state.lastLogAt = now
        model.appendLog(message)
    }

    /// 차가 알려 준 목적지 문자열이 지금 안내 중인 경로(같은 전송 그룹)의 다른 정차지와 같은지.
    /// (자동 전환 직후 차가 아직 이전 정차지를 들고 있는 경우 — 새 목적지가 아니라 반영 지연이다)
    private func otherStopMatching(car raw: String, destination: SendRecord) -> SendRecord? {
        let key = Self.normalizedPlaceName(raw)
        guard !key.isEmpty else { return nil }
        return model.sendRecords.first {
            $0.groupId == destination.groupId && $0.id != destination.id
                && destinationMatches(car: raw, record: $0)
        }
    }

    /// 차 목적지가 앱 안내와 다를 때, 지금 안내를 유지해야 하는지 본다.
    /// - 방금 보낸 목적지(전송 유예 30초)
    /// - 같은 경로의 다른 정차지 이름(차가 아직 이전 정차지를 들고 있는 반영 지연)
    /// - 차에서 지정한 새 목적지의 자동 수신(디바운스·검색)이 진행 중
    /// 이면 true. 수신에 실패했거나 모호하면 false를 돌려 기존처럼 안전운행 모드로 내린다.
    private func keepsGuidanceOnCarMismatch(car rawCar: String, sample: VehicleSample, destination: SendRecord) -> Bool {
        let now = sample.date
        if now.timeIntervalSince(destination.sentAt) < Self.guidanceSwitchGrace { return true }
        let raw = rawCar.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Self.normalizedPlaceName(raw)
        guard !key.isEmpty else { return false }
        if let other = otherStopMatching(car: raw, destination: destination) {
            logCarAdoptOnce("prev|\(key)|\(other.placeName)",
                            "진단: 차 목적지가 이전 정차지 '\(other.placeName)' 값으로 남아 있음 · 안내 유지 · 차='\(raw)' 앱='\(destination.placeName)'",
                            now: now)
            return true
        }
        if carAdoptState.failedKey == key,
           now.timeIntervalSince(carAdoptState.failedAt ?? .distantPast) < CarDestinationAdoptState.failureCooldown {
            return false
        }
        // 아직 디바운스 중이거나 자동 수신 검색 중이면 기존 안내를 유지한다.
        return carAdoptState.pendingKey == key || carAdoptState.resolvingKey == key
    }

    /// 샘플 하나마다 차 목적지를 보고, 앱이 안내할 목적지와 다르면 차에서 지정한 목적지 자동 수신을 진행한다.
    /// 같은 문자열은 잠시(1.5초) 유지돼야 새 목적지로 보고, 검색이 실패한 문자열은 10분 동안 다시 시도하지 않는다.
    private func considerCarDestinationAdoption(sample: VehicleSample) {
        guard sample.driveStateFresh, sample.gear.isDriving else { return }
        let raw = (sample.routeDestination ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let key = Self.normalizedPlaceName(raw)
        guard !key.isEmpty else { return }
        let now = sample.date
        let current = latestDestination()
        if let current {
            // 내비 모드에서 직접 고른 목적지는 앱 내비(KNSDK)가 기준이라 차 목적지로 바꾸지 않는다(0.7.118).
            if current.naviPicked == true { return }
            if destinationMatches(car: raw, record: current) {
                confirmCarDestination(current, sample: sample)
                resetCarAdoptPending()
                return
            }
        }
        // 방금 보낸 목적지는 차에 아직 반영되지 않았을 수 있어 기다린다.
        if let current, now.timeIntervalSince(current.sentAt) < Self.guidanceSwitchGrace { return }
        // 같은 경로의 다른 정차지 이름이면 반영 지연이므로 새 목적지로 받지 않는다.
        if let current, let other = otherStopMatching(car: raw, destination: current) {
            logCarAdoptOnce("prev|\(key)|\(other.placeName)",
                            "진단: 차 목적지가 이전 정차지 '\(other.placeName)' 값으로 남아 있음 · 안내 유지 · 차='\(raw)' 앱='\(current.placeName)'",
                            now: now)
            return
        }
        // 최근 같은 이름으로 검색이 실패했으면 쿨다운 동안 다시 시도하지 않는다.
        if carAdoptState.failedKey == key,
           now.timeIntervalSince(carAdoptState.failedAt ?? .distantPast) < CarDestinationAdoptState.failureCooldown {
            return
        }
        // 반영 지연·일시 값이 아닌지 목적지 문자열이 잠시 유지되는지 본다(디바운스).
        if carAdoptState.pendingKey != key {
            carAdoptState.pendingKey = key
            carAdoptState.pendingRaw = raw
            carAdoptState.pendingSince = now
            resetCarAdoptFailed()
            logCarAdoptOnce("new|\(key)",
                            "진단: 차 목적지 다름 · 차='\(raw)' 앱='\(current?.placeName ?? "없음")' · 자동 수신 확인 중",
                            now: now)
            return
        }
        guard let since = carAdoptState.pendingSince else {
            carAdoptState.pendingSince = now
            return
        }
        guard now.timeIntervalSince(since) >= CarDestinationAdoptState.settleSeconds else { return }
        guard carAdoptState.resolvingKey != key else { return }
        startCarDestinationAdoption(carRaw: raw, sample: sample)
    }

    /// 자동 수신 대기 상태(디바운스)를 비운다.
    private func resetCarAdoptPending() {
        carAdoptState.pendingKey = ""
        carAdoptState.pendingRaw = ""
        carAdoptState.pendingSince = nil
    }

    /// 검색 실패 기록을 비운다.
    private func resetCarAdoptFailed() {
        carAdoptState.failedKey = ""
        carAdoptState.failedAt = nil
    }

    /// 차 목적지 자동 수신: 1순위 저장된 즐겨찾기(집·회사·출퇴근 프리셋·최근 보낸 곳),
    /// 2순위 카카오 키워드 검색(현재 위치 기준 가까운 순·이름 정확도 우선)으로 좌표를 찾아
    /// 턴바이턴 + 속도 위 1줄 바 안내를 시작한다.
    private func startCarDestinationAdoption(carRaw: String, sample: VehicleSample) {
        let key = Self.normalizedPlaceName(carRaw)
        guard !key.isEmpty else { return }
        carAdoptState.lastAttemptKey = key
        carAdoptState.lastAttemptAt = sample.date
        // 1순위: 앱에 저장된 즐겨찾기·프리셋·최근 보낸 장소.
        if let saved = model.savedPlaceForCarDestination(raw: carRaw) {
            applyCarDestination(carRaw: carRaw, place: saved.place, kind: saved.kind,
                                matched: saved.matched, sample: sample)
            return
        }
        // 2순위: 카카오 키워드 검색. 키가 없거나 현재 위치를 모르면 좌표를 찾을 수 없다.
        let origin = carDestinationOrigin(sample: sample)
        guard !model.kakaoKey.isEmpty, let origin else {
            failCarDestinationAdoption(carRaw: carRaw,
                                       reason: model.kakaoKey.isEmpty ? "카카오 키 없음" : "현재 위치 없음",
                                       sample: sample)
            return
        }
        carAdoptState.resolvingKey = key
        let kakaoKey = model.kakaoKey
        let near: (lat: Double, lon: Double) = origin
        model.appendLog("진단: 차 목적지 자동 수신 검색 · 차='\(carRaw)' · 위치 \(String(format: "%.4f,%.4f", near.lat, near.lon))")
        Task { @MainActor in
            let places = (try? await KakaoPlaceSearch.search(keyword: carRaw, apiKey: kakaoKey, near: near)) ?? []
            if carAdoptState.resolvingKey == key { carAdoptState.resolvingKey = "" }
            // 검색하는 사이 차 목적지가 바뀌었으면 늦게 온 결과로 안내를 바꾸지 않는다.
            let latestRaw = (model.lastSample?.routeDestination ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.normalizedPlaceName(latestRaw) == key, carAdoptState.pendingKey == key else { return }
            let latestSample = model.lastSample ?? sample
            if let picked = Self.pickCarDestinationPlace(query: carRaw, places: places, near: near) {
                applyCarDestination(carRaw: carRaw, place: picked, kind: .place,
                                    matched: "카카오 검색", sample: latestSample)
            } else {
                failCarDestinationAdoption(carRaw: carRaw,
                                           reason: places.isEmpty ? "검색 결과 없음" : "검색 결과 모호",
                                           sample: latestSample)
            }
        }
    }

    /// 차 목적지 검색·안내 출발에 쓸 현재 위치. 샘플 좌표(폰 GPS 우선) → 마지막 폰 위치 순.
    private func carDestinationOrigin(sample: VehicleSample) -> (lat: Double, lon: Double)? {
        if let lat = sample.latitude, let lon = sample.longitude { return (lat, lon) }
        if let location = model.lastPhoneLocation,
           location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100 {
            return (location.coordinate.latitude, location.coordinate.longitude)
        }
        return nil
    }

    /// 카카오 키워드 검색 결과에서 차 목적지로 쓸 '명확한 1순위'를 고른다(0.8.9).
    /// 이름이 검색어와 같거나 포함 관계인 결과만 신뢰하고(주소만 맞는 결과는 뺀다), 현재 위치에서
    /// 가까운 순으로 고른다. 이름이 정확히 같지 않으면 가까운 한 곳이 분명해야 채택한다.
    private static func pickCarDestinationPlace(query: String, places: [DestinationPlace],
                                                near: (lat: Double, lon: Double)) -> DestinationPlace? {
        let key = normalizedPlaceName(query)
        guard !key.isEmpty else { return nil }
        func tier(_ place: DestinationPlace) -> Int {
            let name = normalizedPlaceName(place.name)
            if name == key { return 0 }
            guard min(name.count, key.count) >= 2 else { return 9 }
            if name.hasPrefix(key) { return 1 }
            if name.contains(key) || key.contains(name) { return 2 }
            return 9
        }
        let strong = places.map { place -> (place: DestinationPlace, tier: Int, meters: Double) in
            let meters = GeoMath.distanceM(lat1: near.lat, lon1: near.lon,
                                           lat2: place.latitude, lon2: place.longitude)
            return (place: place, tier: tier(place), meters: meters)
        }.filter { $0.tier <= 2 }
        guard let bestTier = strong.map({ $0.tier }).min() else { return nil }
        let pool = strong.filter { $0.tier == bestTier }.sorted { $0.meters < $1.meters }
        guard let first = pool.first else { return nil }
        // 이름이 정확히 같은 결과는 가장 가까운 한 곳을 쓴다.
        if bestTier == 0 { return first.place }
        // 이름이 포함 관계뿐이면 가까운 한 곳이 분명할 때만(3km 이내·2순위보다 확실히 가까움) 쓴다.
        if pool.count == 1 { return first.meters <= 3000 ? first.place : nil }
        return pool[1].meters >= first.meters * 1.5 + 500 ? first.place : nil
    }

    /// 자동 수신한 목적지로 안내를 시작한다. 이전 경유 경로가 남아 있으면 하단 바·자동 전송이
    /// 새 목적지와 섞이지 않게 정리하고, 다음 샘플부터 이 목적지가 최신 전송 기록으로 안내된다.
    private func applyCarDestination(carRaw: String, place: DestinationPlace, kind: StopKind,
                                     matched: String, sample: VehicleSample) {
        let record = model.adoptCarDestination(name: carRaw, place: place, kind: kind)
        resetCarAdoptPending()
        resetCarAdoptFailed()
        carAdoptState.resolvingKey = ""
        // 이전 경유 경로가 남아 있으면 하단 바·자동 전송이 새 목적지와 섞이므로 정리한다.
        if model.hasActiveRoute || !model.activeRouteText.isEmpty || model.hasRouteStops {
            model.clearPersistedRouteState(reason: "차에서 지정한 목적지 자동 수신")
        }
        guidanceArrivedGroupId = ""
        guidanceHeldGroupId = ""
        guidanceEndedGroupId = ""
        guidanceCarConfirmedGroupId = record.groupId.uuidString
        sessionCarConfirmedGroupIds.insert(record.groupId)
        carDestinationMissingSince = nil
        guidanceParkedAt = 0
        if let origin = carDestinationOrigin(sample: sample) {
            routeGuide.update(lat: origin.lat, lon: origin.lon,
                              destinationName: record.placeName,
                              destLat: record.latitude, destLon: record.longitude,
                              apiKey: model.kakaoKey, dataGoKrKey: dataGoKrKey, exDataKey: exDataKey,
                              course: recentPhoneCourse,
                              sessionKey: Self.guidanceSessionKey(record),
                              suppressStartGuide: false)
            guidanceGroupId = record.groupId.uuidString
            guidanceUpdatedAt = sample.date.timeIntervalSince1970
        }
        model.appendLog("진단: 차 목적지 자동 수신 · 차='\(carRaw)' → \(place.name) (\(matched)) · "
                        + String(format: "%.4f,%.4f", place.latitude, place.longitude)
                        + " → 경로 안내 시작")
    }

    /// 자동 수신 실패(검색 결과 없음·모호). 같은 이름은 쿨다운 동안 다시 시도하지 않고
    /// 지금 안내 중인 목적지가 차 목적지와 다르면 기존처럼 앱 안내를 접는다.
    private func failCarDestinationAdoption(carRaw: String, reason: String, sample: VehicleSample) {
        let key = Self.normalizedPlaceName(carRaw)
        resetCarAdoptPending()
        carAdoptState.resolvingKey = ""
        carAdoptState.failedKey = key
        carAdoptState.failedAt = sample.date
        model.appendLog("진단: 차 목적지 자동 수신 실패 · 차='\(carRaw)' · \(reason) → 안전운행 모드 유지 · "
                        + "\(Int(CarDestinationAdoptState.failureCooldown / 60))분 동안 재시도 안 함")
        if let destination = latestDestination(), !destinationMatches(car: carRaw, record: destination) {
            clearMismatchedGuidance(destination, carDestination: carRaw)
        }
    }

    /// 차 목적지와 앱 안내 목적지가 다를 때 앱 안내만 조용히 정리한다.
    /// 안내를 끝난 것으로 표시하지도(guidanceHeldGroupId를 건드리지 않는다), 팝업을 띄우지도
    /// 않는다. 나중에 차에서 같은 목적지를 다시 잡으면 그대로 이어서 안내한다.
    private func clearMismatchedGuidance(_ destination: SendRecord, carDestination: String) {
        guidanceParkedAt = 0
        carDestinationMissingSince = nil
        // 화면에 떠 있는 앱 안내만 정리한다. 잠금화면은 차가 들고 있는 목적지를 그대로
        // 보여 주므로(update가 차 기준으로 맞춘다) 여기서 되풀이해 지우지 않는다.
        guard routeGuide.guide != nil || routePanelExpanded else { return }
        // 0.8.9: 왜 앱 안내를 접었는지 진단 로그에 남긴다(그동안 조용히 지워 원인을 알 수 없었다).
        model.appendLog("진단: 차 목적지 불일치 정리 · 차='\(carDestination)' 앱='\(destination.placeName)' → 앱 안내 접음")
        routePanelExpanded = false
        if routeGuide.guide != nil { routeGuide.clear() }
        #if canImport(ActivityKit)
        // 방금까지 앱 안내로 떠 있던 잠금화면 목적지·안내 문구도 같이 지운다.
        liveActivity.clearDestination(reason: "안내 목적지 불일치")
        #endif
    }

    /// 차가 알려 주는 목적지 문자열과 앱이 안내할 목적지가 같은 곳을 가리키는지 느슨하게 본다.
    ///
    /// 차는 "회사"처럼 짧은 이름을 주고, 앱은 검색 결과의 정식 장소 이름을 갖는다.
    /// 그래서 공백·괄호·가운뎃점 같은 표기 차이를 걷어 낸 뒤 이름·도로명·지번 주소를 대조하고,
    /// 이름의 두 글자 이상 단어가 겹쳐도 같은 곳으로 본다. (차가 주소 형태로 줄 때 대비)
    private func destinationMatches(car rawCar: String, record: SendRecord) -> Bool {
        let car = Self.normalizedPlaceName(rawCar)
        // 차가 아무것도 주지 않으면 판단하지 않는다(기존 상동 유지).
        guard !car.isEmpty else { return true }
        let candidates = [record.placeName, record.roadAddress, record.lotAddress, record.clientName]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let normalized = candidates.map(Self.normalizedPlaceName).filter { !$0.isEmpty }
        for text in normalized where text == car || text.contains(car) || car.contains(text) {
            return true
        }
        // 차가 도로명 주소 같은 문자열을 줄 때를 위해
        // 이름·주소의 의미 있는 단어도 본다(주소 단어는 네 글자 이상만 —
        // 행정구역 단어로 엉뚱하게 맞아 떨어지지 않게).
        let carTokens = Self.placeTokens(rawCar)
        let nameWords = [record.placeName, record.clientName]
            .flatMap { Self.placeTokens($0) }
        let addressWords = [record.roadAddress, record.lotAddress]
            .flatMap { Self.placeTokens($0) }
            .filter { $0.count >= 4 }
        for token in carTokens {
            if nameWords.contains(where: { $0.contains(token) || token.contains($0) }) { return true }
            if addressWords.contains(where: { $0.contains(token) || token.contains($0) }) { return true }
        }
        return false
    }

    /// 표기 차이를 걷어 낸 목적지 이름. 괄호 안은 지우고 공백·가운뎃점·마침표를 없앤다.
    private static func normalizedPlaceName(_ text: String) -> String {
        PlaceNameNormalizer.normalized(text)
    }

    /// 띄어쓰기·구두점으로 나눈 두 글자 이상 단어.
    private static func placeTokens(_ text: String) -> [String] {
        PlaceNameNormalizer.tokens(text)
    }

    /// 차량이 지금 목적지를 들고 있는지. 비어 있는 문자열은 없는 것으로 본다.
    private func carDestinationIsSet(_ sample: VehicleSample) -> Bool {
        !(sample.routeDestination ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func distanceText(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.1f km", meters / 1000) : "\(Int(meters.rounded())) m"
    }


    private func isOverLimit(_ sample: VehicleSample) -> Bool {
        guard let limit = activeCamera?.limitKmh else { return false }
        return displayedSpeed(sample) >= Double(limit) * overSpeedFactorValue
    }

    private func arrivalText(_ minutes: Double) -> String {
        let date = Date().addingTimeInterval(minutes * 60)
        return Self.arrivalTimeFormatter.string(from: date)
    }
}

