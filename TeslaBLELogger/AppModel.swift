import Foundation
import Combine
import CoreLocation

@MainActor
final class AppModel: ObservableObject {
    @Published var vin: String = ""
    @Published var vehicleName: String = "모델Y"
    @Published var batteryCapacityText: String = ""
    @Published var statusText: String = "대기 중"
    /// 선택된 탭(0 주행 · 1 목적지 · 2 내비 · 3 주행기록 · 4 설정). 목적지 전송 성공 시 주행 탭으로 돌아간다(0.7.137).
    /// 0.7.144: 3번째 탭 '내비'가 추가돼 주행기록·설정 탭이 3·4로 밀렸다.
    @Published var selectedTab: Int = 0 {
        didSet {
            guard oldValue != selectedTab else { return }
            refreshLocationUsage()
        }
    }
    @Published var isLogging = false
    @Published var isRecordingTrip = false
    /// 진행 중인 구간의 실시간 거리·시간. 구간이 확정되기 전에도 주행 화면의
    /// '이번 구간'·'주행 시간'이 채워지도록 샘플마다 갱신한다.
    @Published var activeTripDistanceKm: Double = 0
    @Published var activeTripDurationSeconds: Double = 0
    /// 진행 중인 구간의 실시간 평균 전비(Wh/km). 거리가 짧거나 power가 없으면 nil.
    @Published var activeTripAverageWhPerKm: Double?
    @Published var lastSample: VehicleSample?
    @Published private(set) var fsdPresentation = FSDAssistancePresentation()
    var isAssistedDriving: Bool { fsdPresentation.status == .active }
    private var fsdTracker = FSDAssistanceTracker()
    private var fsdGapStartedAt: Date?
    private var fsdGapNoticeSent = false
    private var lastFSDGapLogAt: Date?
    private var fsdConnectionCheckLogged = false

    private func refreshAssistedDriving(now: Date = Date()) {
        let next = fsdTracker.presentation(now: now, logging: isLogging)
        if case .connectionCheckRequired = next.display {
            if !fsdConnectionCheckLogged {
                fsdConnectionCheckLogged = true
                let gap = next.lastObservation.map { Int(max(0, now.timeIntervalSince($0.date))) } ?? 0
                appendLog("진단: FSD 표시 연결 확인 필요 · 관측 공백 \(gap)초 · 비활성으로 처리하지 않음")
            }
        } else {
            fsdConnectionCheckLogged = false
        }
        if next.hasRecentUnknown {
            if fsdGapStartedAt == nil {
                fsdGapStartedAt = next.lastObservation?.date ?? now
                fsdGapNoticeSent = false
            }
            if let start = fsdGapStartedAt, now.timeIntervalSince(start) >= 3,
               !fsdGapNoticeSent, lastFSDGapLogAt.map({ now.timeIntervalSince($0) >= 15 }) ?? true {
                appendLog("진단: FSD 관측 공백 · 실제 해제 여부 미확인 (\(Int(now.timeIntervalSince(start)))초)")
                fsdGapNoticeSent = true
                lastFSDGapLogAt = now
            }
        } else if let start = fsdGapStartedAt {
            let elapsed = now.timeIntervalSince(start)
            if next.status != .unknown, elapsed >= 1,
               fsdGapNoticeSent || (lastFSDGapLogAt.map({ now.timeIntervalSince($0) >= 15 }) ?? true) {
                let status = next.status == .active ? "활성" : "비활성"
                appendLog("진단: FSD 관측 재개 · \(String(format: "%.1f", elapsed))초 공백 · 상태=\(status)")
                lastFSDGapLogAt = now
            }
            fsdGapStartedAt = nil
            fsdGapNoticeSent = false
        }
        if fsdPresentation != next { fsdPresentation = next }
    }
    /// BLE 샘플이 최근(12초 이내)에 들어왔는지. 상단 '연결됨' 배지와 PiP 주행 판단에 쓴다.
    /// 샘플 수신 때와 1초 타이머에서 갱신한다.
    @Published private(set) var isBLESampleFresh = false
    /// 주행 연속 판정(0.7.125). BLE 샘플이 12초 넘게 공백이어도 차가 계속 달리고 있다고
    /// 볼 수 있으면(기록 중 + 직전 기어 D/R/N + 공백 5분 미만 또는 최근 30초 안 폰 GPS >= 8 km/h)
    /// true를 유지해 계기판 속도·기어·단속 안내·잠금화면을 끊지 않는다.
    /// 샘플이 신선하면 항상 true다. 상단 상태바의 '연결 대기 중'은
    /// isBLESampleFresh(엄격한 12초 기준)를 따로 본다.
    @Published private(set) var isDrivingContinuity = false
    /// 차량 정보 줄(배터리·주행가능·도착 예상, 이번 구간·주행 시간·누적거리) 표시 여부(0.7.149).
    /// 탑승 직후 기어가 '-'/P이고 BLE 폴링 공백이 12초를 넘겨도(주행 연속 판정 전)
    /// 값이 '-'로 깜빡이지 않도록, 주행 연속이거나 최근 120초 안 샘플이 있고
    /// 서비스가 아직 연결 상태면 true를 유지한다. 진짜 하차·종료 후에만 false.
    @Published private(set) var hasVehicleInfoVisible = false
    private static let sampleFreshSeconds: TimeInterval = 12
    /// 0.7.149: 주행 연속이 아니어도 샘플 후 이 시간(초)까지는 차량 정보를 유지한다.
    private static let vehicleInfoGraceSeconds: TimeInterval = 120
    /// BLE 공백이 이 시간(초) 미만이면 도보 속도여도 주행 연속으로 본다(0.7.125).
    /// 0.7.148: 긴 신호대기 등 주행 중 BLE 공백이 30초를 넘겨도 끊기지 않게
    /// 30초 → 5분(300초)으로 늘렸다.
    private static let drivingGapMaxSeconds: TimeInterval = 300
    /// 이 속도(km/h) 이상이면 공백 5분이 지나도 자동차 주행 중으로 본다(0.7.125).
    /// (최근 30초 안의 폰 GPS 위치가 남아 있을 때만)
    private static let phoneDrivingSpeedKmh: Double = 8
    /// 폰 GPS 최신 위치. BLE 샘플이 멈춰도 경로안내·지도 현위치가 이어지게 화면이 본다.
    @Published var lastPhoneLocation: CLLocation?
    @Published var legs: [TripLeg] = [] {
        didSet { cachedLegsDescending = nil }
    }
    @Published var pairAsOwner = false
    @Published var kakaoKey: String = "" {
        didSet {
            guard oldValue != kakaoKey else { return }
            scheduleKeychainSave(kakaoKey, account: "kakao-rest-key")
        }
    }
    @Published var naverClientID = "" {
        didSet { if oldValue != naverClientID { scheduleKeychainSave(naverClientID, account: "naver-client-id") } }
    }
    @Published var naverClientSecret = "" {
        didSet { if oldValue != naverClientSecret { scheduleKeychainSave(naverClientSecret, account: "naver-client-secret") } }
    }
    @Published var routeEngine: RouteEngine = .kakao {
        didSet {
            UserDefaults.standard.set(routeEngine.rawValue, forKey: "routeEngine")
            // A selected route keeps its own provider. Only legacy/manual
            // routes without a selected provider follow the global preference.
            if oldValue != routeEngine, routeProvider == nil { clearFinalDestinationETA() }
        }
    }
    var naverCredentials: NaverMapsCredentials { .init(id: naverClientID, secret: naverClientSecret) }
    var hasRouteProvider: Bool { !kakaoKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || naverCredentials.ready }
    func reversePlaceAddress(latitude: Double, longitude: Double) async -> String? {
        if routeEngine == .naver, let address = try? await NaverMapsService.reverseAddress(lat: latitude, lon: longitude, credentials: naverCredentials) { return address }
        if !kakaoKey.isEmpty, let address = try? await KakaoPlaceSearch.reverseAddress(latitude: latitude, longitude: longitude, apiKey: kakaoKey) { return address }
        if routeEngine != .naver { return try? await NaverMapsService.reverseAddress(lat: latitude, lon: longitude, credentials: naverCredentials) }
        return nil
    }
    /// 카카오내비 KNSDK 초기화용 네이티브 앱 키 (REST 키와 다름, 같은 카카오 앱에서 발급)
    @Published var kakaoNativeKey: String = "" {
        didSet {
            guard oldValue != kakaoNativeKey else { return }
            scheduleKeychainSave(kakaoNativeKey, account: "kakao-native-key")
        }
    }
    @Published var isSendingDestination = false
    @Published var destinationStatus = ""
    @Published private(set) var naviPickedVehicleState: NaviPickedVehicleTransferState?
    private var naviPickedVehicleTask: Task<Void, Never>?
    private var naviPickedVehicleRequest: UUID?
    @Published var sendRecords: [SendRecord] = [] {
        didSet {
            cachedSendRecordsDescending = nil
            cachedRecentSendRecords = nil
            cachedLatestSendRecord = nil
        }
    }
    /// 정렬 캐시. 렌더·샘플마다 전체 정렬하지 않도록 sendRecords/legs가 바뀔 때만 비운다.
    private var cachedSendRecordsDescending: [SendRecord]?
    private var cachedRecentSendRecords: [SendRecord]?
    /// 바깥 nil = 미계산, 안쪽 nil = 기록 없음.
    private var cachedLatestSendRecord: SendRecord??
    private var cachedLegsDescending: [TripLeg]?
    /// 이번 앱 실행(AppModel 인스턴스 생애) 중에 사용자가 실제로 목적지를 전송했거나
    /// 내비 모드에서 목적지·경유지를 고른 그룹 ID. 메모리 전용(UserDefaults 저장 안 함)이라
    /// 앱을 다시 켜면 빈 집합으로 시작한다. Dashboard가 차량 BLE 연결 전에 지난 실행의
    /// 옛 전송 기록을 목적지 배너로 자동 복구하지 않게 하는 데 쓴다(0.7.126).
    private(set) var sessionSentGroupIds: Set<UUID> = []
    // 같은 값 재대입 시 디바운스 저장 예약이 일어나지 않게 oldValue 가드를 둔다(카카오 키와 동일).
    @Published var homeName: String = "집" { didSet { if oldValue != homeName { saveSetting(homeName, "homeName") } } }
    @Published var homeAddress: String = "" { didSet { if oldValue != homeAddress { saveSetting(homeAddress, "homeAddress") } } }
    @Published var homeLatitudeText: String = "" { didSet { if oldValue != homeLatitudeText { saveSetting(homeLatitudeText, "homeLatitude") } } }
    @Published var homeLongitudeText: String = "" { didSet { if oldValue != homeLongitudeText { saveSetting(homeLongitudeText, "homeLongitude") } } }
    @Published var companyName: String = "회사" { didSet { if oldValue != companyName { saveSetting(companyName, "companyName") } } }
    @Published var companyAddress: String = "" { didSet { if oldValue != companyAddress { saveSetting(companyAddress, "companyAddress") } } }
    @Published var companyLatitudeText: String = "" { didSet { if oldValue != companyLatitudeText { saveSetting(companyLatitudeText, "companyLatitude") } } }
    @Published var companyLongitudeText: String = "" { didSet { if oldValue != companyLongitudeText { saveSetting(companyLongitudeText, "companyLongitude") } } }
    @Published var activeRouteText = ""

    /// 사용자가 방금 '기록 중지'를 눌렀을 때, 이 시간 동안은 자동 시작을 건너뛰다.
    /// (앱이 강제 종료되면 초기화되는 메모리 값이라 충분하다.)
    private var autoStartSuppressedUntil: Date?
    private static let autoStartSuppression: TimeInterval = 10 * 60

    /// 글자마다 UserDefaults/Keychain에 쓰지 않도록 키별로 0.5초 디바운스한다.
    /// 메모리 값은 즉시 바뀌므로 화면·전송 동작에는 영향이 없고, 저장만 늦어진다.
    private var pendingSettingSaves: [String: Task<Void, Never>] = [:]
    private var pendingKeychainSaves: [String: Task<Void, Never>] = [:]

    private func saveSetting(_ value: String, _ key: String) {
        pendingSettingSaves[key]?.cancel()
        pendingSettingSaves[key] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.pendingSettingSaves[key] = nil
            guard UserDefaults.standard.string(forKey: key) != value else { return }
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    private func scheduleKeychainSave(_ value: String, account: String) {
        pendingKeychainSaves[account]?.cancel()
        pendingKeychainSaves[account] = nil
        // 비운 경우는 옛 키가 남지 않도록 즉시 지운다.
        if value.isEmpty {
            KeychainStore.delete(account: account)
            return
        }
        pendingKeychainSaves[account] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.pendingKeychainSaves[account] = nil
            let data = Data(value.utf8)
            guard KeychainStore.load(account: account) != data else { return }
            KeychainStore.save(data, account: account)
        }
    }

    // 진행 중 경로 상태. 경유지 자동 전환 거리(기본 2km, 설정 2~10km)에 쓴다.
    // 앱이 재시작돼도 자동 전환이 이어지도록 UserDefaults에 저장한다.
    // (기존에는 메모리 값이라 앱을 다시 열면 경로가 사라져 자동 전환이 안 됐다.)
    private var routeStops: [StopDraft] = []
    private var routeIndex = 0
    private var routePurpose: TripPurpose = .business
    private var routeAutoSwitch = true
    /// 팝업에서 고른 경로 조건(RECOMMEND 카카오 추천경로 · OPTIMAL 네이버 추천경로 · FREE 네이버 무료 도로, 0.7.190).
    /// 자동 전환 최종 목적지 ETA 재조회에도 같은 조건을 쓴다.
    private var routePriority: String = "RECOMMEND"
    /// 실제 선택된 후보의 길찾기 제공자. 구버전·수동 경로에는 없을 수 있다.
    private var routeProvider: RouteEngine?
    /// 경로 시작 시 설정한 자동 전환 거리(m). 기본 2km.
    private var routeAutoSwitchMeters: Double = 2000
    /// 경유지별 자동 전환 거리(m). 경유지(정차지) 순서와 같고, 없거나 넘치면 routeAutoSwitchMeters를 쓴다.
    private var routeAutoSwitchMetersPerStop: [Double]?
    private var routeGroupId = UUID()
    /// Queue edits do not invalidate the already-sent current destination or its retry.
    /// The independent revision invalidates only full-detail/ETA snapshots and prompts.
    private var routePlanRevision = 0
    private var routeRestFacilities: [UUID: String] = [:]
    private var restParkingCandidate: (stopID: UUID, since: Date)?
    /// 현재 정차지 전송이 성공했는지. 실패하면 자동 재시도하고,
    /// 성공 전에는 다음 목적지로 넘어가지 않는다.
    private var routeCurrentSent = false
    /// Persisted data is a queue, not live guidance. Runtime evidence controls UI,
    /// prefetch and automatic progression without deleting the recoverable queue.
    @Published private(set) var routeQueueVisible = false
    private var routeQueueAutomationAllowed = false
    private var routeUserRequestedAt: Date?
    private var routeLastMatchingVehicleAt: Date?
    private var routeLastMatchingWasDriving = false
    /// Current-run acknowledged route travel, independent of Tesla's display name.
    private var routeAcknowledgedTravelAt: Date?
    private var routeWasRestored = false
    private var routeParkedSince: Date?
    private var restoredDrivingSnapshotAt: Date?
    /// Never re-send a restored unacknowledged stop on reconnect alone.
    private var restoredPendingUnsent = false
    /// 전송 세대. 새 경로를 보내거나 취소하면 올라가서, 늦게 끝난 옛 전송
    /// (경유지 재시도 등)이 새 목적지 기록·상태를 덮지 못하게 한다.
    private var routeGeneration = 0
    private var lastRouteSendAttemptAt: Date?
    private var lastAutoSwitchDiagLogAt: Date?
    private var branchHandoffKey: String?
    private var branchHandoffHeldKey: String?
    private var branchHandoffReason = "대기"
    private var branchHandoffTracker = BranchHandoffCorridor.Tracker()
    private var handoffDiagAt: Date?
    private var handoffDiagReason: String?
    private var selectedRouteAdherence: RouteGeometrySupport.PreviewAdherence?
    private var selectedRouteAdherenceAt: Date?
    /// 미전송 정차지 자동 재시도 상태(0.7.180). 같은 정차지는 차량이 연결(.connected)돼
    /// 있을 때만, 실패 후 20초 간격으로 최대 2회까지만 자동 재시도한다.
    private var routeRetryKey: String?
    private var routeAutoRetryCount = 0
    private var routeAutoRetrySuspended = false
    private var lastRouteSendFailureAt: Date?
    private var routeRetryBlockedLogKey: String?
    /// 실패한 정차지에 대해 자동으로 다시 보내는 최대 횟수.
    private static let maxDestinationAutoRetries = 2
    /// 전송 실패·시간 초과 뒤 다음 자동 재시도까지 최소 간격(초).
    private static let destinationRetryCooldownSeconds: TimeInterval = 20
    /// 앱 재시작 때 저장된 미전송 정차지가 이 시간(초)보다 오래됐으면 자동 재전송하지 않는다.
    private static let staleUnsentStopAutoRetryMaxAgeSeconds: TimeInterval = 6 * 3600
    var hasActiveRoute: Bool { !routeStops.isEmpty && routeIndex < routeStops.count - 1 }
    /// 진행 중인 경유 경로(정차지 목록)가 남아 있는지(0.8.9 — 차 목적지 자동 수신 때 정리 판단).
    var hasRouteStops: Bool { !routeStops.isEmpty }

    /// Used by Dashboard to prevent the generic old SendRecord/guide fallback
    /// from bypassing the active queue's suspension.
    func isRouteQueueRecordSuppressed(groupID: UUID) -> Bool {
        !routeStops.isEmpty && groupID == routeGroupId && !routeQueueVisible
    }

    private func routeTargetMatches(_ raw: String?, stop: StopDraft) -> Bool {
        let car = PlaceNameNormalizer.normalized(raw ?? "")
        guard !car.isEmpty else { return false }
        let names = [stop.place.name, stop.place.roadAddress, stop.place.lotAddress, stop.clientName]
            .map { PlaceNameNormalizer.normalized($0) }.filter { !$0.isEmpty }
        // Use a narrower evidence threshold than UI display matching. Generic
        // district words alone are insufficient to resume an old automatic queue.
        return names.contains(where: { text in
            text == car || (min(text.count, car.count) >= 3 && (text.contains(car) || car.contains(text)))
        })
    }

    private func routeVehicleMatches(_ raw: String?) -> Bool {
        guard routeStops.indices.contains(routeIndex) else { return false }
        if routeTargetMatches(raw, stop: routeStops[routeIndex]) { return true }
        // Batch sends already include the final destination in the vehicle route.
        return isBatchRoute && routeStops.last.map { routeTargetMatches(raw, stop: $0) } == true
    }

    private func refreshRouteActivity(now: Date = Date()) {
        guard routeStops.indices.contains(routeIndex) else {
            routeQueueAutomationAllowed = false
            if routeQueueVisible { routeQueueVisible = false }
            return
        }
        func recent(_ date: Date?, seconds: TimeInterval) -> Bool {
            guard let date else { return false }
            let age = now.timeIntervalSince(date)
            return age >= 0 && age <= seconds
        }
        let defaults = UserDefaults.standard
        let group = routeGroupId.uuidString
        let held = defaults.string(forKey: "guidanceHeldGroupId") == group
        let arrived = defaults.string(forKey: "guidanceArrivedGroupId") == group
        let ended = defaults.string(forKey: "guidanceEndedGroupId") == group
        let sample = lastSample
        let known = sample.map { $0.driveStateFresh && recent($0.date, seconds: Self.sampleFreshSeconds) } ?? false
        let moving = known && sample.map { $0.gearFresh && $0.gear.isDriving } == true
        let parked = known && sample.map { $0.gearFresh && $0.gear == .park } == true
        let matching = known && routeVehicleMatches(sample?.routeDestination)
        if parked, routeParkedSince == nil { routeParkedSince = sample?.date }
        if moving { routeParkedSince = nil; restoredDrivingSnapshotAt = nil }
        if matching, let sample {
            routeLastMatchingVehicleAt = sample.date
            if moving || parked { routeLastMatchingWasDriving = moving }
        } else if parked {
            // A real Park sample breaks the earlier driving continuity.
            routeLastMatchingWasDriving = false
        }
        let parkedLong = routeParkedSince.map { now.timeIntervalSince($0) >= 300 } ?? false
        let requested = recent(routeUserRequestedAt, seconds: 300)
        let matchedRecently = recent(routeLastMatchingVehicleAt, seconds: 300)
        // Tesla may label a generated pin with an unexpected nearby address.
        // Preserve an acknowledged current-run active journey while actually
        // driving; UI's existing mismatch/adoption logic can settle its name.
        // A previously hidden/stale queue cannot earn this trust from motion alone.
        if moving, sessionSentGroupIds.contains(routeGroupId),
           (requested || routeQueueVisible || recent(routeAcknowledgedTravelAt, seconds: 300)),
           routeCurrentSent || recent(routeAcknowledgedTravelAt, seconds: 300) {
            routeAcknowledgedTravelAt = sample?.date
        }
        let acknowledgedContinuity = recent(routeAcknowledgedTravelAt, seconds: 300)
            && (moving || (!known && routeParkedSince == nil) || parked)
        let sendGrace = (requested || matchedRecently)
            && (recent(lastRouteSendAttemptAt, seconds: 30) || recent(routeUserRequestedAt, seconds: 30))
        let realRest = routeRestFacilities[routeStops[routeIndex].id] != nil
        let missingVehicleTarget = (sample?.routeDestination ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let restArrival = arrived && realRest && routeCurrentSent && parked
            && (missingVehicleTarget || matching) && recent(routeLastMatchingVehicleAt, seconds: 60)
        // Empty fresh route data after a brief grace is not a continuing journey.
        // Allow a real rest visit to finish after Tesla clears the reached target.
        let conflict = known && !matching && !sendGrace && !restArrival && !acknowledgedContinuity
            && (!missingVehicleTarget || (!requested && !recent(routeLastMatchingVehicleAt, seconds: 10)))
        let continuity = acknowledgedContinuity ||
            (matchedRecently && routeLastMatchingWasDriving && !parked && !conflict)
        let restoredTravel = !known && recent(restoredDrivingSnapshotAt, seconds: Self.drivingGapMaxSeconds)
            && recentPhoneDrivingSpeedKmh != nil
        let activity = RouteDetailSupport.queueActivity(held: held, arrived: arrived, ended: ended,
            parkedLong: parkedLong, recentlyRequested: requested, matchingVehicle: matching,
            conflictingVehicle: conflict, confirmedContinuity: continuity,
            restoredTravelContinuity: restoredTravel, confirmedArrivedRestStop: restArrival)
        // A restored parked queue can show a confirmed live target, but ordinary
        // early-radius handoff must wait for actual driving/current-run intent.
        routeQueueAutomationAllowed = activity.allowsAutomation &&
            (!routeWasRestored || requested || continuity || moving || restArrival || (realRest && matching && parked))
        if routeQueueVisible != activity.showsRoute {
            routeQueueVisible = activity.showsRoute
            if !routeQueueVisible { clearFinalDestinationETA() }
        }
    }

    private func resetRouteRuntimeEvidence() {
        routeUserRequestedAt = nil
        routeLastMatchingVehicleAt = nil
        routeLastMatchingWasDriving = false
        routeAcknowledgedTravelAt = nil
        routeWasRestored = false
        routeParkedSince = nil
        restoredDrivingSnapshotAt = nil
        restoredPendingUnsent = false
        routeQueueAutomationAllowed = false
        branchHandoffKey = nil
        branchHandoffHeldKey = nil
        branchHandoffReason = "대기"
        branchHandoffTracker.reset()
        handoffDiagAt = nil
        handoffDiagReason = nil
        selectedRouteAdherence = nil
        selectedRouteAdherenceAt = nil
        if routeQueueVisible { routeQueueVisible = false }
    }

    // MARK: 최종 목적지 ETA · 저장 경로 요약 · 폰 GPS fallback (0.7.182)

    /// 진행 중인 경유 경로 요약(앱 재시작 직후·BLE 샘플 도착 전 빈 화면 방지).
    struct ActiveRoutePlanSummary: Equatable {
        var currentName: String
        var finalName: String
        /// 현재 정차지가 몇 번째 경유지인지(1부터).
        var waypointNumber: Int
        /// 경유지 수(최종 목적지 제외).
        var waypointTotal: Int
        var autoSwitch: Bool
    }

    /// 진행 중인 경유 경로가 있으면 지금 정차지·최종 목적지 요약을 돌려준다.
    var activeRoutePlanSummary: ActiveRoutePlanSummary? {
        guard routeQueueVisible, hasActiveRoute, routeIndex < routeStops.count - 1 else { return nil }
        return ActiveRoutePlanSummary(
            currentName: routeStops[routeIndex].place.name,
            finalName: routeStops.last?.place.name ?? "",
            waypointNumber: routeIndex + 1,
            waypointTotal: max(1, routeStops.count - 1),
            autoSwitch: routeAutoSwitch)
    }

    /// 0.8.5: 하단 목적지 바 1줄 고정 압축용 요약(자동 전환으로 최종 목적지가 아직 남아 있을 때만).
    struct ActiveRouteBarInfo: Equatable {
        var finalName: String
        var currentName: String
        var currentRoad: String
        /// 현재 정차지 순번(1부터, 최종 목적지 포함).
        var step: Int
        /// 전체 정차지 수(최종 목적지 포함).
        var total: Int
    }

    /// 자동 전환 경로에서 최종 목적지가 아직 남아 있을 때의 하단 바 요약(0.8.5).
    /// 하단 바에는 최종 목적지 이름·단계 배지(`2/3`)를, 펼친 상세 패널에는 지금 향하는 정차지 이름을 보여 준다.
    var activeRouteBarInfo: ActiveRouteBarInfo? {
        guard routeQueueVisible, hasActiveRoute, routeAutoSwitch, routeIndex < routeStops.count,
              let final = routeStops.last else { return nil }
        let current = routeStops[routeIndex].place
        return ActiveRouteBarInfo(finalName: final.place.name,
                                  currentName: current.name,
                                  currentRoad: current.roadAddress,
                                  step: routeIndex + 1,
                                  total: routeStops.count)
    }

    /// 경로 상세 전용 스냅샷. 현재 전송/자동 전환에는 손대지 않고 남은 정차지만 읽는다.
    struct AutoSwitchDetailPlan: Equatable {
        var id: String
        var destination: DestinationPlace
        var waypoints: [DestinationPlace]
        var priority: String
        /// 선택한 경로 제공자. 경로 상세도 ETA와 같은 제공자로 조회한다(0.8.30).
        var provider: RouteEngine
        var allowProviderFallback: Bool
    }

    var autoSwitchDetailPlan: AutoSwitchDetailPlan? {
        guard let requestKey = currentFinalETARequestKey, routeIndex < routeStops.count - 1,
              let final = routeStops.last else { return nil }
        let provider = routeProvider ?? routeEngine
        return AutoSwitchDetailPlan(
            id: requestKey,
            destination: final.place,
            waypoints: routeStops[routeIndex..<(routeStops.count - 1)].map(\.place),
            priority: routePriority, provider: provider, allowProviderFallback: routeProvider == nil)
    }

    // MARK: 자동 전환 경로 누적 거리·시간 (0.7.182)

    /// 경유지 자동 전환 경로의 출발 시각. 정차지가 바뀌어도 리셋하지 않는다.
    private var routeStartedAt: Date?
    /// 경로 시작 시점의 차량 누적거리(km). 있으면 누적거리 차이로 주행 거리를 계산한다.
    private var routeStartOdometerKm: Double?
    /// 누적거리를 못 쓸 때 위치 이동으로 합산하는 경로 주행 거리(km).
    private var routeTrackedKm: Double = 0
    private var routeLastPosition: CLLocation?

    /// 자동 전환 경로의 출발 이후 경과 시간(초).
    /// 정차지 자동 전환·재전송으로 끊기지 않고 경로 시작부터 이어진다. 자동 전환이 꺼졌거나 경로가 없으면 nil.
    var autoSwitchRouteElapsedSeconds: Double? {
        guard routeQueueVisible, routeAutoSwitch, !routeStops.isEmpty, let start = routeStartedAt else { return nil }
        return max(0, Date().timeIntervalSince(start))
    }

    /// 자동 전환 경로의 출발 이후 누적 주행 거리(km).
    /// 차량 누적거리(odometer) 차이를 우선 쓰고, 없으면 위치 이동 합을 쓴다.
    /// 자동 전환이 꺼졌거나 경로가 없으면 nil.
    var autoSwitchRouteDrivenKm: Double? {
        guard routeQueueVisible, routeAutoSwitch, !routeStops.isEmpty, routeStartedAt != nil else { return nil }
        if let startOdo = routeStartOdometerKm,
           let currentOdo = displaySample?.odometerKm, currentOdo >= startOdo {
            return max(0, currentOdo - startOdo, routeTrackedKm)
        }
        return max(0, routeTrackedKm)
    }

    /// 자동 전환 경로 중 위치 이동을 누적한다(누적거리를 못 받을 때 fallback).
    private func accumulateRouteTrackedDistance(lat: Double, lon: Double) {
        guard routeQueueVisible, routeAutoSwitch, !routeStops.isEmpty else {
            routeLastPosition = nil
            return
        }
        let current = CLLocation(latitude: lat, longitude: lon)
        if let last = routeLastPosition {
            let step = current.distance(from: last)
            // 순간이동·GPS 튐(200m 이상)은 버린다.
            if step >= 1, step <= 200 { routeTrackedKm += step / 1000 }
        }
        routeLastPosition = current
    }

    /// 자동 전환 경로에서 지금 정차지 이후 최종 목적지까지 이어지는 구간의 추정 거리(m).
    /// 지금 정차지→다음→…→최종 목적지 직선거리 합에 도로 보정 1.25배를 곱한다.
    /// 자동 전환이 꺼져 있거나 이미 최종 목적지(또는 경로 없음)면 nil.
    var autoSwitchAfterCurrentDistanceM: Double? {
        guard routeQueueVisible, hasActiveRoute, routeAutoSwitch, routeIndex < routeStops.count - 1 else { return nil }
        var total = 0.0
        for index in routeIndex..<(routeStops.count - 1) {
            let a = routeStops[index].place
            let b = routeStops[index + 1].place
            total += CLLocation(latitude: a.latitude, longitude: a.longitude)
                .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
        }
        return total * 1.25
    }

    /// A fresh car estimate must describe the current transmitted stop, not a
    /// carried BLE sample, previous pin, or an unrelated car navigation target.
    private func exactCurrentVehicleTargetMatches(_ raw: String) -> Bool {
        guard routeStops.indices.contains(routeIndex) else { return false }
        let target = PlaceNameNormalizer.normalized(raw)
        let stop = routeStops[routeIndex].place
        let names = [stop.name, stop.roadAddress, stop.lotAddress].map(PlaceNameNormalizer.normalized)
        return !target.isEmpty && names.contains(target)
            && !routeStops.enumerated().contains(where: { index, other in
                guard index != routeIndex else { return false }
                let place = other.place
                return [place.name, place.roadAddress, place.lotAddress]
                    .map(PlaceNameNormalizer.normalized).contains(target)
            })
    }

    private func currentVehicleETA(now: Date) -> FinalETASupport.Amount? {
        guard routeStops.indices.contains(routeIndex), let sample = lastSample,
              let raw = sample.routeDestination, service.status == .connected,
              !isSendingDestination else { return nil }
        let sentAfter = lastRouteSendAttemptAt.map { sample.date >= $0 } ?? true
        return FinalETASupport.freshVehicle(minutes: sample.routeMinutesToArrival,
            km: sample.routeKmToArrival, age: now.timeIntervalSince(sample.date),
            fresh: sample.driveStateFresh, targetMatches: exactCurrentVehicleTargetMatches(raw),
            sent: routeCurrentSent && sentAfter)
    }

    /// Prefer current-stop Tesla ETA + only the subsequent provider legs.
    /// The map-only and explicitly approximate fallbacks are independent.
    func autoSwitchFinalRemaining(guideDurationSec: Double, guideRemainingM: Double) -> FinalETASupport.Result? {
        guard routeQueueVisible, routeAutoSwitch, routeStops.count > 1,
              routeStops.indices.contains(routeIndex) else { return nil }
        let now = Date()
        let vehicle = currentVehicleETA(now: now)
        let isFinal = routeIndex == routeStops.count - 1
        let eta = currentFinalDestinationETA(now: now)
        var mapAmount: FinalETASupport.Amount?
        if let eta {
            let remaining = max(0, eta.etaDate.timeIntervalSince(now))
            let ratio = eta.durationSeconds > 0 ? min(1.0, remaining / eta.durationSeconds) : 0
            let cached = RouteGuideService.finalDetail
            let routeDistance = cached.detailPlanID == eta.requestKey ? cached.detailRemainingM : nil
            mapAmount = .init(seconds: remaining, meters: routeDistance ?? eta.distanceMeters * ratio)
        }
        var fallback: FinalETASupport.Amount?
        if let afterM = autoSwitchAfterCurrentDistanceM,
           vehicle != nil || (guideDurationSec.isFinite && guideRemainingM.isFinite) {
            let duration = vehicle?.seconds ?? max(0, guideDurationSec)
            let meters = vehicle?.meters ?? max(0, guideRemainingM)
            var speedMps = (duration > 1 && meters > 10) ? meters / duration : 60 / 3.6
            speedMps = min(max(speedMps, 5), 35)
            fallback = .init(seconds: duration + afterM / speedMps, meters: meters + afterM)
        }
        return FinalETASupport.select(vehicle: vehicle, tail: eta?.afterFirstStop,
            isFinal: isFinal, provider: mapAmount, fallback: fallback)
    }

    // MARK: 최종 목적지 ETA (선택 경로 제공자, 5분 주기)

    /// 실제 경로 제공자가 반환한 자동 전환 경로의 최종 목적지 ETA.
    struct FinalDestinationETA: Equatable {
        var requestKey: String
        var provider: RouteEngine
        var fetchedAt: Date
        var durationSeconds: Double
        var distanceMeters: Double
        var afterFirstStop: FinalETASupport.Amount?
        /// 조회 시각 기준 최종 도착 예정 시각. 갱신 사이에는 이 시각을 그대로 보여 준다.
        var etaDate: Date
    }
    @Published private(set) var finalDestinationETA: FinalDestinationETA?
    private var finalETAKey: String?
    /// 조회 실패가 한 번 나도 바로 추정치로 떨어지지 않게 두는 유효 시간.
    private static let finalETAValidSeconds: TimeInterval = 600
    private static let etaClockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    /// Correlate a response to the exact selected route, remaining stop
    /// index, priority, and provider policy (selected vs legacy/manual).
    private var currentFinalETARequestKey: String? {
        guard routeQueueVisible, hasActiveRoute, routeAutoSwitch else { return nil }
        let preferred = routeProvider ?? routeEngine
        let selection = routeProvider == nil ? "legacy" : "selected"
        return "\(routeGroupId.uuidString)#\(routePlanRevision)#\(routeIndex)#\(routeStops.count)#\(routePriority)#\(preferred.rawValue)#\(selection)"
    }

    private func currentFinalDestinationETA(now: Date = Date()) -> FinalDestinationETA? {
        guard let key = currentFinalETARequestKey, let eta = finalDestinationETA,
              eta.requestKey == key,
              routeProvider.map({ $0 == eta.provider }) ?? true else { return nil }
        let age = now.timeIntervalSince(eta.fetchedAt)
        return age >= 0 && age < Self.finalETAValidSeconds ? eta : nil
    }

    private func clearFinalDestinationETA() {
        finalETAKey = nil
        let detail = RouteGuideService.finalDetail
        if detail.detailPlanID != nil || detail.guide != nil { detail.clear() }
        if finalDestinationETA != nil { finalDestinationETA = nil }
    }

    /// One foreground/active-journey cache supplies both final ETA and detail.
    /// The route service coalesces calls, retains same-plan data and owns timing.
    func refreshFinalDestinationETAIfNeeded() {
        guard let plan = autoSwitchDetailPlan else {
            clearFinalDestinationETA()
            return
        }
        if finalETAKey != plan.id { clearFinalDestinationETA() }
        guard let origin = finalETAOriginCoordinate() else { return }
        finalETAKey = plan.id
        let course = lastPhoneLocation.flatMap { location -> Double? in
            guard Date().timeIntervalSince(location.timestamp) < 30, location.course >= 0 else { return nil }
            return location.course
        }
        RouteGuideService.finalDetail.update(lat: origin.lat, lon: origin.lon,
            destinationName: plan.destination.name, destLat: plan.destination.latitude,
            destLon: plan.destination.longitude, apiKey: kakaoKey,
            dataGoKrKey: UserDefaults.standard.string(forKey: DriveSettingsKey.dataGoKrKey) ?? "",
            exDataKey: UserDefaults.standard.string(forKey: DriveSettingsKey.exDataKey) ?? "",
            course: course, detailPlan: plan, naver: naverCredentials)
    }

    private func acceptFinalDetailETA(key: String, provider: RouteEngine, duration: Double, distance: Double,
                                      afterFirstStop: FinalETASupport.Amount?) {
        guard currentFinalETARequestKey == key, finalETAKey == key,
              routeProvider.map({ $0 == provider }) ?? true,
              duration.isFinite, duration >= 0, distance.isFinite, distance >= 0 else { return }
        let fetchedAt = Date()
        let eta = FinalDestinationETA(requestKey: key, provider: provider, fetchedAt: fetchedAt,
                                      durationSeconds: duration, distanceMeters: distance,
                                      afterFirstStop: afterFirstStop,
                                      etaDate: fetchedAt.addingTimeInterval(duration))
        finalDestinationETA = eta
        if let car = currentVehicleETA(now: fetchedAt), let tail = afterFirstStop,
           car.valid, tail.valid {
            appendLog("진단: 최종 ETA 차량 현재 구간 \(Int((car.seconds / 60).rounded()))분 + 지도 후속 구간 \(Int((tail.seconds / 60).rounded()))분")
        }
        let priorityLabel = Self.finalETAPriorityLabel(routePriority, provider: provider)
        appendLog("진단: 최종 목적지 ETA · \(provider.label) 길찾기(\(priorityLabel)) · \(Self.kmText(distance)) · \(Int((duration / 60).rounded()))분 · \(Self.etaClockFormatter.string(from: eta.etaDate)) 도착")
    }

    /// 최종 목적지 ETA 조회의 출발지(현재 위치). 폰 GPS 최신 위치 우선, 없으면 차량 샘플 위치.
    private func finalETAOriginCoordinate() -> (lat: Double, lon: Double)? {
        if let location = lastPhoneLocation,
           Date().timeIntervalSince(location.timestamp) < 30,
           location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100 {
            return (location.coordinate.latitude, location.coordinate.longitude)
        }
        if let location = locationManager.lastLocation,
           Date().timeIntervalSince(location.timestamp) < 30,
           location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100 {
            return (location.coordinate.latitude, location.coordinate.longitude)
        }
        if let sample = lastSample, Date().timeIntervalSince(sample.locationDate ?? sample.date) < 30,
           let lat = sample.latitude, let lon = sample.longitude {
            return (lat, lon)
        }
        return nil
    }

    /// 최근 30초 안의 폰 GPS가 자동차 주행 속도(8km/h 이상)일 때의 km/h.
    /// 앱 재시작 직후·BLE 연결 대기 중 첫 BLE 샘플 전 속도계 fallback에 쓴다(0.7.182).
    var recentPhoneDrivingSpeedKmh: Double? {
        guard let location = lastPhoneLocation,
              Date().timeIntervalSince(location.timestamp) < 30,
              location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100,
              location.speed >= 0,
              location.speed * 3.6 >= Self.phoneDrivingSpeedKmh else { return nil }
        return location.speed * 3.6
    }

    /// 폰 GPS가 자동차 속도(8km/h 이상)이고 기록 중이거나 진행 중 경로가 복원돼 있으면
    /// BLE 연결이 없어도(재시작 직후·주행 중 끊김) 단속 안내·속도계를 폰 GPS로 구동한다(0.7.182).
    /// 걷기·정차 속도(<8km/h)는 기존처럼 제외해 0.7.120 보호 규칙을 지킨다.
    var hasPhoneDrivingFallback: Bool {
        guard recentPhoneDrivingSpeedKmh != nil else { return false }
        return isLogging || isRecordingTrip || routeQueueVisible
    }

    // MARK: 마지막 정상 주행 표시 상태 복원 (0.7.182)

    /// 마지막 정상 주행 표시 상태. 다른 앱에 다녀오거나 iOS가 앱을 재시작해 BLE가 끊긴 동안
    /// 첫 샘플이 오기 전에도 속도·기어·배터리·남은 거리/도착 시각을 바로 보여 준다.
    struct DriveDisplaySnapshot: Codable {
        var savedAt: Date
        var speedKmh: Double?
        var gear: Gear
        var batteryPercent: Int?
        var rangeKm: Double?
        var odometerKm: Double?
        var routeDestination: String?
        var routeMinutesToArrival: Double?
        var routeKmToArrival: Double?
        var routeEnergyAtArrival: Double?
        var latitude: Double?
        var longitude: Double?
    }
    private static let displaySnapshotKey = "driveDisplaySnapshot"
    /// 복원한 마지막 표시 상태(30분 이내만). 새 BLE 샘플이 오면 비운다.
    @Published private(set) var restoredDisplaySnapshot: DriveDisplaySnapshot?
    private var lastSnapshotSaveAt = Date.distantPast
    /// 너무 오래된 상태를 현재처럼 보여 주지 않는다.
    private static let displaySnapshotMaxAge: TimeInterval = 30 * 60

    /// 화면 표시용 샘플. 새 BLE 샘플이 있으면 그것을, 없으면 복원한 마지막 상태를 돌려준다.
    var displaySample: VehicleSample? {
        if let lastSample { return lastSample }
        guard let s = restoredDisplaySnapshot else { return nil }
        return VehicleSample(date: s.savedAt, gear: s.gear, speedKmh: s.speedKmh,
                             odometerKm: s.odometerKm, batteryPercent: s.batteryPercent,
                             rangeKm: s.rangeKm, powerKw: nil,
                             routeDestination: s.routeDestination,
                             routeMinutesToArrival: s.routeMinutesToArrival,
                             routeKmToArrival: s.routeKmToArrival,
                             routeEnergyAtArrival: s.routeEnergyAtArrival,
                             latitude: s.latitude, longitude: s.longitude,
                             driveStateFresh: false)
    }

    /// BLE 샘플이 살아 있지 않아 마지막 정상 상태를 대신 보여 주는 중인지(0.7.182).
    /// - 앱 재시작 직후: 복원한 스냅샷이나 저장된 경유 경로가 있으면 그 값을 보여 준다.
    /// - 주행 중 다른 앱에 다녀와 BLE가 끊긴 경우: 기록 중·주행 중일 때만 마지막 상태를 유지한다.
    /// 새 BLE 샘플이 신선하게 들어오면 false가 되어 실제 값으로 바로 바뀐다.
    var isShowingStaleDisplay: Bool {
        if isDrivingContinuity { return false }
        if lastSample != nil { return isLogging || isRecordingTrip || hasActivePiPRoute }
        return restoredDisplaySnapshot != nil || routeQueueVisible
    }

    private func loadDisplaySnapshot() {
        guard let data = UserDefaults.standard.data(forKey: Self.displaySnapshotKey),
              let snapshot = try? JSONDecoder().decode(DriveDisplaySnapshot.self, from: data),
              Date().timeIntervalSince(snapshot.savedAt) < Self.displaySnapshotMaxAge else { return }
        restoredDisplaySnapshot = snapshot
    }

    /// 마지막 정상 표시 상태를 저장한다. 연결 중에는 2초에 한 번만 쓴다.
    private func saveDisplaySnapshot(from sample: VehicleSample, force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastSnapshotSaveAt) >= 2 else { return }
        lastSnapshotSaveAt = now
        let snapshot = DriveDisplaySnapshot(
            savedAt: now, speedKmh: sample.speedKmh, gear: sample.gear,
            batteryPercent: sample.batteryPercent, rangeKm: sample.rangeKm,
            odometerKm: sample.odometerKm, routeDestination: sample.routeDestination,
            routeMinutesToArrival: sample.routeMinutesToArrival,
            routeKmToArrival: sample.routeKmToArrival,
            routeEnergyAtArrival: sample.routeEnergyAtArrival,
            latitude: sample.latitude, longitude: sample.longitude)
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.displaySnapshotKey)
        }
    }

    /// 지금 향하는 정차지의 재시도 식별자(그룹 ID + 정차지 순번 + 정차지 ID).
    private var currentRouteRetryKey: String {
        guard routeIndex < routeStops.count else { return "" }
        return "\(routeGroupId.uuidString)#\(routeIndex)#\(routeStops[routeIndex].id.uuidString)"
    }

    /// 배터리 도착 예상 순환의 기준이 되는 경로·정차지 구성 서명.
    /// 새 경로가 시작되거나 정차지 수(자동 전환 포함)가 바뀌면 값이 달라져,
    /// 대시보드가 기본 표시인 '최종 목적지'로 되돌리는 데 쓴다.
    var arrivalBatteryRouteKey: String {
        "\(routeIndex)/\(routeStops.count)/" + routeStops.map { $0.id.uuidString }.joined(separator: ",")
    }

    /// A battery forecast needs a real active vehicle destination, not an
    /// orphan energy value or a restored parked sample.
    func hasArrivalBatteryTarget(sample: VehicleSample) -> Bool {
        RouteDetailSupport.hasArrivalBatteryTarget(destination: sample.routeDestination,
            sampleFresh: isBLESampleFresh, driveFresh: sample.driveStateFresh,
            drivingContinuity: isDrivingContinuity && sample.gear.isDriving)
    }

    func confirmedArrivalBatteryPercent(sample: VehicleSample) -> Int? {
        guard hasArrivalBatteryTarget(sample: sample) else { return nil }
        return RouteDetailSupport.arrivalBatteryPercent(sample.routeEnergyAtArrival)
    }

    /// 남은 정차지별 도착 예상 배터리(0.7.157). 배터리 칸을 탭하면 경유지 1 → 경유지 2 →
    /// 최종 목적지 순서로 순환 표시하는 데 쓴다.
    /// - 현재 정차지: 차량 BLE `active_route_energy_at_arrival` 값을 그대로 쓴다.
    /// - 뒤 정차지: 차량이 주지 않으므로, 현재 구간 소모율(%/km)로 추정한다.
    ///   소모율은 (현재% - 현재 정차지 도착%) / 남은 km로 구하고, 못 구하면
    ///   주행가능 거리에서 역산한다. 구간 거리는 직선거리 × 1.25(도로 보정) 추정이다.
    /// 경로가 없으면 빈 배열(호출 쪽이 차량 값 하나로 최종 목적지만 표시).
    func arrivalBatteryStops(sample: VehicleSample) -> [(label: String, percent: Int, isEstimate: Bool)] {
        guard hasArrivalBatteryTarget(sample: sample),
              routeQueueVisible, routeIndex < routeStops.count,
              let current = sample.batteryPercent else { return [] }
        let remaining = Array(routeStops[routeIndex...])
        guard remaining.count > 1 else { return [] }
        let carArrival = confirmedArrivalBatteryPercent(sample: sample)
        // 소모율(%/km) 추정.
        var ratePerKm: Double?
        if let carArrival, let km = sample.routeKmToArrival, km > 5, current > carArrival {
            ratePerKm = Double(current - carArrival) / km
        } else if let range = sample.rangeKm, range > 10 {
            ratePerKm = Double(current) / range
        }
        guard let rate = ratePerKm.map({ min(max($0, 0.05), 0.6) }) else {
            return carArrival.map { [(label: stopLabel(index: routeIndex, total: routeStops.count),
                                       percent: $0, isEstimate: false)] } ?? []
        }
        var result: [(label: String, percent: Int, isEstimate: Bool)] = []
        var cumulativeKm = 0.0
        var previous: (lat: Double, lon: Double)?
        if let lat = sample.latitude, let lon = sample.longitude {
            previous = (lat, lon)
        } else if let location = lastPhoneLocation {
            previous = (location.coordinate.latitude, location.coordinate.longitude)
        }
        for (offset, stop) in remaining.enumerated() {
            let index = routeIndex + offset
            if offset == 0, let km = sample.routeKmToArrival, km > 0 {
                cumulativeKm = km
            } else if let previous {
                let straight = CLLocation(latitude: previous.lat, longitude: previous.lon)
                    .distance(from: CLLocation(latitude: stop.place.latitude,
                                               longitude: stop.place.longitude)) / 1000
                cumulativeKm += straight * 1.25
            }
            previous = (stop.place.latitude, stop.place.longitude)
            if offset == 0, let carArrival {
                result.append((stopLabel(index: index, total: routeStops.count), carArrival, false))
            } else {
                let estimate = max(0, Int((Double(current) - rate * cumulativeKm).rounded()))
                result.append((stopLabel(index: index, total: routeStops.count), estimate, true))
            }
        }
        return result
    }

    private func stopLabel(index: Int, total: Int) -> String {
        index >= total - 1 ? "최종 목적지" : "경유지 \(index + 1)"
    }

    /// 경유지 자동 전환이 꺼진 '일괄 전송' 모드인가(0.7.111).
    /// 경유지+최종 목적지를 한 번의 BLE(field 90)로 보내고, 도착하면 차량 재전송 없이
    /// 앱 안내(routeIndex)만 다음 정차지로 넘긴다. 경유지가 없으면 단일 전송과 같아 false.
    var isBatchRoute: Bool { routeStops.count > 1 && !routeAutoSwitch }
    /// 진행 중 경로가 일괄 전송 모드인지(화면 버튼·문구용).
    var activeRouteIsBatch: Bool { hasActiveRoute && !routeAutoSwitch }
    /// 일괄 전송 모드에서 현재 정차지에 이 거리(m) 이내로 들어오면 다음 정차지로 앱 안내를 넘긴다.
    private static let batchWaypointArrivalMeters: Double = 150

    /// PiP 자동 표시 기준이 되는 '설정된 경로' — 경유 경로 진행 중, 전송 재시도 중,
    /// 앱 길안내(경로)가 살아 있음, 또는 목적지 전송 직후 길찾기 준비 중이면 true.
    /// 경로가 없으면 주행 중이어도 PiP를 띄우지 않는다.
    var hasActivePiPRoute: Bool {
        if routeQueueVisible && (hasActiveRoute || isSendingDestination || !routeCurrentSent) { return true }
        if routeStops.isEmpty, isSendingDestination { return true }
        if RouteGuideService.shared.guide != nil && (routeStops.isEmpty || routeQueueVisible) { return true }
        // 샘플마다 전체 전송 기록을 훑지 않고 캐시된 최신 전송 기록을 본다(0.8.8).
        if let latest = latestSendRecord, !isRouteQueueRecordSuppressed(groupID: latest.groupId),
           Date().timeIntervalSince(latest.sentAt) < 60 { return true }
        return false
    }

    /// 경로 유무를 PiPManager에 반영한다(주행 중 경로가 생기면 무장, 없어지면 즉시 내림).
    private func syncPiPRouteActive() {
        PiPManager.shared.updateRouteActive(hasActivePiPRoute)
    }

    /// 1초 타이머용 폰 GPS 속도(m/s). 최근 30초 안의 유효한 위치가 없으면 nil.
    private func currentPhoneSpeedMps(now: Date = Date()) -> Double? {
        guard let location = lastPhoneLocation,
              now.timeIntervalSince(location.timestamp) < 30,
              location.speed >= 0 else { return nil }
        return location.speed
    }

    /// BLE 샘플 신선도(최근 12초 이내 수신)와 주행 연속 상태를 갱신한다.
    /// 1초 타이머와 샘플 수신 때마다 불리므로, 공백 중 폰 GPS 속도가 바뀌면
    /// 다음 틱에 바로 하차/주행 연속 상태가 전환된다(0.7.125).
    private func refreshSampleFreshness(now: Date = Date()) {
        refreshAssistedDriving(now: now)
        let fresh = lastSampleAt.map { now.timeIntervalSince($0) < Self.sampleFreshSeconds } ?? false
        let continuity = isDrivingContinuityNow(fresh: fresh, now: now)
        setBLESampleFresh(fresh, continuity: continuity)
        refreshVehicleInfoVisibility(continuity: continuity, now: now)
    }

    /// 0.7.149: 배터리·주행가능·이번 구간·주행 시간·누적거리 표시 여부를 갱신한다.
    /// - 주행 연속(isDrivingContinuity)이면 true.
    /// - 아니어도 기록 중이고 마지막 샘플이 있으며, 서비스가 아직 연결 상태이거나
    ///   마지막 샘플 후 120초 이내면 true(탑승 직후 기어 '-'/P·짧은 BLE 공백에서 값 유지).
    /// - 그 밖(하차·기록 중지·120초 이상 공백)은 false로 비운다.
    private func refreshVehicleInfoVisibility(continuity: Bool, now: Date = Date()) {
        let visible: Bool
        if continuity {
            visible = true
        } else if isLogging, lastSample != nil, let lastAt = lastSampleAt {
            visible = service.status == .connected
                || now.timeIntervalSince(lastAt) < Self.vehicleInfoGraceSeconds
        } else {
            visible = false
        }
        if hasVehicleInfoVisible != visible { hasVehicleInfoVisible = visible }
    }

    /// 이 순간을 '차량 연결 상태'로 간주할지(0.7.125).
    /// - 샘플이 신선하면 정상 연결 상태.
    /// - 공백이어도 기록 중이고 직전 유효 기어가 D/R/N이며
    ///   (BLE 공백 5분 미만 또는 최근 30초 이내 폰 GPS 속도 >= 8 km/h)이면
    ///   주행 중 일시 공백·재연결 구간으로 본다.
    /// - 직전 기어 P · 기록 중 아님 · 공백 5분 이상 + 도보/정차 속도면 하차 상태(false).
    private func isDrivingContinuityNow(fresh: Bool, now: Date) -> Bool {
        if fresh { return true }
        // 앱 재시작 직후·BLE 끊김 중에도 기록 중이거나 복원된 경로가 있고 폰 GPS가 자동차 속도면
        // 주행 중으로 본다 → 폰 GPS로 속도계·카카오 단속 안내가 계속/자동 재개된다(0.7.182).
        if hasPhoneDrivingFallback { return true }
        guard isLogging, let lastAt = lastSampleAt,
              let gear = lastSample?.gear,
              gear == .drive || gear == .reverse || gear == .neutral else { return false }
        return now.timeIntervalSince(lastAt) < Self.drivingGapMaxSeconds
    }

    /// BLE 연결 상태가 바뀌면 속도 표시·단속 안내·PiP·잠금화면을 함께 맞춘다(0.7.120).
    /// 끊기면('연결 대기 중') 폰 GPS로 걸어 다녀도 계기판 속도('-')·단속 안내·경고음·배지·
    /// 잠금화면/PiP 단속 표시를 멈추고, 차에 다시 타서 샘플이 들어오면 자동으로 재개한다.
    /// 주행 중 일시 공백(0.7.125)에는 isDrivingContinuity를 true로 유지해 속도·기어·
    /// 단속 안내·잠금화면 Live Activity를 끊지 않는다. 반대로 하차 판정으로 false가 될 때만
    /// 단속·Live Activity를 정리한다.
    private func setBLESampleFresh(_ fresh: Bool, continuity: Bool) {
        // 차량 BLE가 다시 연결되거나 주행 연속이 확인되면 백그라운드 자동 절전 카운트다운을 취소한다(0.8.15).
        if continuity { backgroundIdleStartedAt = nil }
        let freshChanged = isBLESampleFresh != fresh
        let continuityChanged = isDrivingContinuity != continuity
        guard freshChanged || continuityChanged else { return }
        if freshChanged { isBLESampleFresh = fresh }
        if continuityChanged {
            isDrivingContinuity = continuity
            DriveLiveState.shared.updateVehicleConnected(continuity)
            KakaoSafetyService.shared.setVehicleConnected(continuity)
        }
        refreshLocationUsage()
        guard continuityChanged, !continuity else { return }
        // 연결 대기 중(하차): 과속 경고(깜빡임·경고음)도 바로 끈다(0.7.135).
        OverSpeedWarning.shared.reset()
        #if canImport(ActivityKit)
        // BLE가 끊기면('연결 대기 중') lastSample 유무와 무관하게 잠금화면 Live Activity
        // (옛 목적지·주행 카드)를 OS 목록까지 즉시 정리한다(0.7.122).
        LiveActivityManager.shared.end(reason: "BLE 연결 끊김")
        #endif
    }

    private struct PersistedRoute: Codable {
        var stops: [StopDraft]
        var index: Int
        var purpose: TripPurpose
        var autoSwitch: Bool
        /// 자동 전환 거리(km). 구버전 저장값에는 없을 수 있어 옵셔널(기본 2km).
        var autoSwitchKm: Double?
        /// 경유지별 자동 전환 거리(km). 구버전 저장값에는 없을 수 있어 옵셔널.
        var autoSwitchKmPerStop: [Double]?
        /// 팝업에서 고른 경로 조건(RECOMMEND·OPTIMAL·FREE, 0.7.190). 구버전 저장값에는 없어 옵셔널(없으면 RECOMMEND).
        var priority: String?
        /// Optional raw value keeps older persisted routes and unknown future providers decodable.
        var providerRaw: String?
        var groupId: UUID
        var currentSent: Bool
        /// optional for routes persisted before this feature
        var planRevision: Int?
        var restFacilities: [UUID: String]?
        var savedAt: Date
        /// 경유지 자동 전환 경로의 출발 시각·시작 누적거리(0.7.182). 구버전 저장값에는 없다.
        var startedAt: Date?
        var startOdometerKm: Double?
    }
    private static let routeStateKey = "activeRouteState"

    private func saveRouteState() {
        if routeStops.isEmpty {
            routeProvider = nil
            routePlanRevision = 0
            routeRestFacilities = [:]
            restParkingCandidate = nil
            resetRouteRuntimeEvidence()
        }
        // Includes cancellation, replacement, final stop, and every index advance.
        if finalETAKey != currentFinalETARequestKey { clearFinalDestinationETA() }
        guard !routeStops.isEmpty else {
            UserDefaults.standard.removeObject(forKey: Self.routeStateKey)
            return
        }
        let state = PersistedRoute(stops: routeStops, index: routeIndex,
                                   purpose: routePurpose, autoSwitch: routeAutoSwitch,
                                   autoSwitchKm: routeAutoSwitchMeters / 1000,
                                   autoSwitchKmPerStop: routeAutoSwitchMetersPerStop.map { list -> [Double] in
                                       var kmList: [Double] = []
                                       for meters in list { kmList.append(meters / 1000) }
                                       return kmList
                                   },
                                   priority: routePriority,
                                   providerRaw: routeProvider?.rawValue,
                                   groupId: routeGroupId, currentSent: routeCurrentSent,
                                   planRevision: routePlanRevision, restFacilities: routeRestFacilities,
                                   savedAt: Date(),
                                   startedAt: routeStartedAt,
                                   startOdometerKm: routeStartOdometerKm)
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.routeStateKey)
        }
    }

    private func restoreRouteState() {
        guard let data = UserDefaults.standard.data(forKey: Self.routeStateKey),
              let state = try? JSONDecoder().decode(PersistedRoute.self, from: data),
              !state.stops.isEmpty, state.index >= 0, state.index < state.stops.count,
              Date().timeIntervalSince(state.savedAt) < 24 * 3600 else { return }
        // 도착 확정·안내 종료된 그룹의 저장 경로는 복원하지 않는다.
        // (집 도착 뒤 앱을 다시 열면 옛 경유지가 안내 대기 중으로 되살아나던 문제)
        // 단, 경유지 도착 래치만으로는 최종 목적지 자동 전환을 막지 않도록
        // 마지막 정차지인 경우에만 버린다. 안내 종료는 사용자가 끝낸 것이라 무조건 버린다.
        let defaults = UserDefaults.standard
        let arrivedGroup = defaults.string(forKey: "guidanceArrivedGroupId") ?? ""
        let endedGroup = defaults.string(forKey: "guidanceEndedGroupId") ?? ""
        if endedGroup == state.groupId.uuidString
            || (arrivedGroup == state.groupId.uuidString && state.index >= state.stops.count - 1) {
            defaults.removeObject(forKey: Self.routeStateKey)
            appendLog("진단: 도착·종료된 저장 경유 경로 버림")
            return
        }
        routeStops = state.stops
        routeIndex = state.index
        routePurpose = state.purpose
        routeAutoSwitch = state.autoSwitch
        routePriority = Self.normalizedRoutePriority(state.priority ?? "RECOMMEND")
        routeProvider = state.providerRaw.flatMap { RouteEngine(rawValue: $0) }
        routeAutoSwitchMeters = (state.autoSwitchKm ?? 2) * 1000
        routeAutoSwitchMetersPerStop = state.autoSwitchKmPerStop?.map { $0 * 1000 }
        routeGroupId = state.groupId
        routePlanRevision = state.planRevision ?? 0
        let savedStopIDs = Set(state.stops.map(\.id))
        routeRestFacilities = (state.restFacilities ?? [:]).filter { savedStopIDs.contains($0.key) }
        restParkingCandidate = nil
        routeCurrentSent = state.currentSent
        resetRouteRuntimeEvidence()
        routeWasRestored = true
        restoredPendingUnsent = !state.currentSent
        // Only a recently saved, matching *driving* vehicle sample paired with
        // recent real travel can support temporary display before BLE confirmation.
        if let snapshot = restoredDisplaySnapshot,
           snapshot.gear.isDriving,
           routeVehicleMatches(snapshot.routeDestination),
           Date().timeIntervalSince(snapshot.savedAt) >= 0,
           Date().timeIntervalSince(snapshot.savedAt) <= Self.drivingGapMaxSeconds {
            restoredDrivingSnapshotAt = snapshot.savedAt
        }
        if defaults.string(forKey: "guidanceGroupId") == state.groupId.uuidString {
            let parked = defaults.double(forKey: "guidanceParkedAt")
            if parked > 0 { routeParkedSince = Date(timeIntervalSince1970: parked) }
        }
        refreshRouteActivity()
        // 0.7.182: 경로 시작 시각·시작 누적거리도 복원해 재시작 후에도 이번 구간·주행 시간이 이어진다.
        routeStartedAt = state.startedAt ?? state.savedAt
        routeStartOdometerKm = state.startOdometerKm
        routeTrackedKm = 0
        routeLastPosition = nil
        resetRouteRetryState()
        if !state.currentSent,
           Date().timeIntervalSince(state.savedAt) >= Self.staleUnsentStopAutoRetryMaxAgeSeconds {
            // 오래된 미전송 정차지는 앱 시작·재연결 때 자동으로 다시 보내지 않는다(0.7.180).
            // 표시는 남겨 두고 '경로 취소'나 다시 전송으로만 처리하게 한다.
            routeAutoRetrySuspended = true
            appendLog("진단: 오래된 미전송 정차지 자동 재시도 보류 · \(routeStops[routeIndex].place.name)")
        }
        updateActiveRouteText()
        startLocationForDestination()
        startLiveTicker()
        syncPiPRouteActive()
        appendLog("진단: 저장된 경유 경로 복원 · \(routeIndex + 1)/\(routeStops.count) · 자동전환=\(routeAutoSwitch) · 경로조건=\(routePriority) · 현재전송됨=\(routeCurrentSent)")
        // Do not run auto-switch from a cached location during restoration.
    }

    /// 이름·주소가 모두 비었거나 좌표가 0,0인 목적지는 보내지 않는다.
    /// 그대로 보내면 차가 주소를 다시 검색해 A·B·C·D 후보 목록을 띄운다.
    private func isSendable(_ place: DestinationPlace) -> Bool {
        let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = place.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !(name.isEmpty && address.isEmpty) else { return false }
        return place.latitude != 0 || place.longitude != 0
    }

    let service = TeslaBLEService()
    let recorder = TripRecorder()
    let locationManager = LocationManager()
    let logStore = LogStore()
    let logbook = LogbookStore()
    let logbookTemplate = LogbookTemplateStore.shared
    let driveSync = GoogleDriveSync()
    /// 진단 로그가 하나라도 있는지. 설정 화면의 '진단 로그 공유/지우기' 활성화에 쓴다.
    /// 0.7.139: 로그 한 줄마다 logText 전체를 @Published로 전파하지 않고 이 Bool만 바꾼다.
    @Published private(set) var hasLogs = false
    /// 실제로 로그를 보거나 내보낼 때만 `refreshLogText()`·`makeLogFile()`로 채운다.
    private(set) var logText: String = ""

    private var cancellables = Set<AnyCancellable>()
    private var backupQueue: Task<Void, Never>?
    private var liveTickerTask: Task<Void, Never>?
    /// 앱이 앞에 떠 있는지(scenePhase != .background). 위치 프로필 계산에 쓴다(0.7.144).
    private var appInForeground = true
    private var routePreviewLocationRequested = false
    private var lastSampleStaleLogAt: Date?
    private var lastSampleAt: Date?
    /// 백그라운드 유휴 자동 절전(0.8.15).
    /// 차량 BLE 미연결 + 주행·기록 아님 상태로 백그라운드에 이 시간(초) 이상 머물면
    /// 위치·BLE 폴링·타이머·오디오 세션을 멈춰 배터리를 아낀다(강제 종료가 아니라 복귀 시 즉시 재개).
    private static let backgroundIdleSleepSeconds: TimeInterval = 300
    /// 백그라운드에 있는 동안 유휴 조건을 1초마다 지켜보는 감시 태스크.
    private var backgroundIdleTask: Task<Void, Never>?
    /// 유휴 조건이 시작된 시각. 조건이 깨지면 nil로 되돌려 카운트다운을 취소한다.
    private var backgroundIdleStartedAt: Date?
    /// 자동 절전 상태. true면 위치·BLE 폴링·타이머·오디오 세션이 멈춰 있다.
    private(set) var isBackgroundIdleSleeping = false
    private var lastLaunchBackupAt: Date?

    init() {
        vin = service.savedVIN ?? ""
        if let data = KeychainStore.load(account: "kakao-rest-key") {
            kakaoKey = String(data: data, encoding: .utf8) ?? ""
        }
        if let data = KeychainStore.load(account: "kakao-native-key") {
            kakaoNativeKey = String(data: data, encoding: .utf8) ?? ""
        }
        naverClientID = KeychainStore.load(account: "naver-client-id").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        naverClientSecret = KeychainStore.load(account: "naver-client-secret").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        routeEngine = RouteEngine(rawValue: UserDefaults.standard.string(forKey: "routeEngine") ?? "") ?? .kakao
        legs = recorder.legs
        recorder.vehicleName = vehicleName
        let finalDetail = RouteGuideService.finalDetail
        finalDetail.onLog = { [weak self] line in self?.appendLog(line) }
        finalDetail.onDetailResult = { [weak self] key, provider, duration, distance, afterFirstStop in
            self?.acceptFinalDetailETA(key: key, provider: provider, duration: duration, distance: distance,
                                       afterFirstStop: afterFirstStop)
        }

        // 로그북·드라이브 상태가 바뀌면 이 모델을 보고 있는 화면도 다시 그린다.
        logbook.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        driveSync.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        recorder.onLog = { [weak self] message in self?.appendLog(message) }
        AlertSound.shared.onLog = { [weak self] message in self?.appendLog(message) }
        KakaoSafetyService.shared.onLog = { [weak self] message in self?.appendLog(message) }
        RouteGuideService.shared.onLog = { [weak self] message in self?.appendLog(message) }
        // 분류·수정·확정·삭제 즉시 해당 월 백업.
        logbook.onMutate = { [weak self] dateKey in
            self?.backupAfterEdit(dateKey: dateKey)
        }
        // 외근 초안·주행 구간 삭제 같은 로그북 진단을 앱 진단 로그에 한 줄로 남긴다.
        logbook.onLog = { [weak self] message in
            self?.appendLog(message)
        }

        service.onStatusChange = { [weak self] status in
            guard let self else { return }
            if status != .connected {
                // A failed poll, reconnect or sleep must not retain a confirmed
                // FSD state or connect two recorded intervals across the gap.
                self.fsdTracker.invalidate()
                self.recorder.breakFSDContinuity()
                self.refreshAssistedDriving()
            }
            switch status {
            case .idle: self.setStatusText("대기 중")
            case .connecting: self.setStatusText("차량 연결 중...")
            case .pairing: self.setStatusText("페어링 요청 중... 차량 화면에서 카드키를 대고 승인하세요")
            case .connected: self.setStatusText("연결됨, 기록 중")
            case .paired: self.setStatusText("키 등록 완료. 상태 탭에서 기록 시작을 누르세요")
            case .info(let message): self.setStatusText(message)
            case .failed(let message): self.setStatusText(message)
            }
        }
        service.onSample = { [weak self] sample in
            guard let self else { return }
            // 늦게 도착한 옛 샘플이 최신 화면·구간 값을 되돌리지 않게 버린다.
            // 누적거리는 뒤로 갈 수 없으므로, 눈에 띄게 줄어든 샘플도 옛 응답으로 본다.
            if let last = self.lastSample {
                let outOfOrder = sample.date <= last.date
                let odometerRegressed = (sample.odometerKm ?? .infinity) < (last.odometerKm ?? -.infinity) - 0.05
                if outOfOrder || odometerRegressed {
                    if self.lastSampleStaleLogAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
                        self.lastSampleStaleLogAt = Date()
                        self.appendLog("진단: 옛 BLE 샘플 버림 · 순서역행=\(outOfOrder) 누적거리역행=\(odometerRegressed)")
                    }
                    return
                }
            }
            if let last = self.lastSampleAt {
                let gap = sample.date.timeIntervalSince(last)
                if gap > 10 {
                    self.appendLog("진단: BLE 샘플 공백 \(Int(gap))초 후 재개 (기어 \(sample.gear.label))")
                }
            }
            self.lastSampleAt = sample.date
            self.fsdTracker.observe(sample)
            self.refreshSampleFreshness(now: Date())
            var sample = sample
            // Use measured accuracy and age, never stale coordinates as current.
            let phone = self.locationManager.lastLocation
            let carAge = sample.locationDate.map { sample.date.timeIntervalSince($0) } ?? .infinity
            let phoneAge = phone.map { sample.date.timeIntervalSince($0.timestamp) } ?? .infinity
            let carUsable = BLELocationFix.usable(age: carAge, accuracy: sample.locationAccuracyM)
            let phoneUsable = BLELocationFix.usable(age: phoneAge, accuracy: phone?.horizontalAccuracy)
            if let phone, phoneUsable,
               !BLELocationFix.preferVehicle(carAge: carAge, carAccuracy: sample.locationAccuracyM,
                    phoneAge: phoneAge, phoneAccuracy: phone.horizontalAccuracy) {
                sample.latitude = phone.coordinate.latitude
                sample.longitude = phone.coordinate.longitude
                sample.locationDate = phone.timestamp
                sample.locationAccuracyM = phone.horizontalAccuracy
                sample.locationSource = "폰 GPS"
            } else if !carUsable {
                // No reliable current fix. Navigation's independent phone stream may recover.
                sample.latitude = nil
                sample.longitude = nil
                sample.locationDate = nil
                sample.locationAccuracyM = nil
                sample.locationSource = nil
            }
            // 표시 보장 2중 캐시: 서비스 캐시를 우회한 샘플(재연결 직후 등)이 와도
            // 직전 기어·누적거리를 유지해 화면에서 사라지지 않게 한다.
            // Unknown gear stays unknown for the recorder; the display has its own cache.
            if sample.odometerKm == nil {
                sample.odometerKm = self.lastSample?.odometerKm
            }
            // 배터리·주행가능 값이 빠진 샘플(chargeState 누락 등)이 와도 직전 유효값을 유지해
            // 계기판 배터리·주행가능이 '-'로 깜빡이지 않게 한다(0.7.111).
            if sample.batteryPercent == nil {
                sample.batteryPercent = self.lastSample?.batteryPercent
            }
            if sample.rangeKm == nil {
                sample.rangeKm = self.lastSample?.rangeKm
            }
            let wasDrivingGear = self.lastSample?.gear.isDriving ?? false
            self.lastSample = sample
            self.refreshRouteActivity(now: Date())
            // 새 BLE 샘플이 왔으니 복원 상태는 비우고 마지막 정상 상태를 갱신한다(0.7.182).
            if self.restoredDisplaySnapshot != nil { self.restoredDisplaySnapshot = nil }
            self.saveDisplaySnapshot(from: sample)
            // 기어가 P → D/R로 바뀐 순간(또는 그 반대) 위치 정밀도 프로필을 바로 맞춘다(0.7.144).
            if sample.gear.isDriving != wasDrivingGear { self.refreshLocationUsage() }
            // 자동 전환 경로의 누적 주행 거리 fallback(0.7.182).
            if let lat = sample.latitude, let lon = sample.longitude {
                self.accumulateRouteTrackedDistance(lat: lat, lon: lon)
            }
            // 화면 밖 표시(PiP)용 공유 상태와 카카오 단속 안내를 여기서 구동한다.
            // 대시보드 뷰가 떠 있지 않거나 앱이 백그라운드여도 갱신이 이어진다.
            DriveLiveState.shared.updateVehicleSpeed(sample.speedKmh)
            if let lat = sample.latitude, let lon = sample.longitude {
                KakaoSafetyService.shared.startIfNeeded(nativeKey: self.kakaoNativeKey)
            }
            // 과속 깜빡임·경고음 단일 판정(설정 퍼센트)을 샘플마다 맞춘다(0.7.135).
            self.updateOverSpeedWarning(sampleSpeedKmh: sample.speedKmh)
            if let leg = self.recorder.handle(sample) {
                self.legs = self.recorder.legs
                self.handleFinalizedLeg(leg)
            }
            self.refreshRecordingState()
            self.refreshActiveTrip()
            // 폰 위치 콜백이 백그라운드에서 멈춰도 BLE 샘플 위치로 자동 전환을 판정한다.
            if let lat = sample.latitude, let lon = sample.longitude {
                self.checkAutoSwitch(
                    location: CLLocation(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                        altitude: 0, horizontalAccuracy: sample.locationAccuracyM ?? -1,
                        verticalAccuracy: -1, timestamp: sample.locationDate ?? .distantPast),
                    source: sample.locationSource ?? "BLE샘플")
            }
            // PiP 왼쪽 기어 배지·하단 정보 바(배터리/이번 구간)에 쓸 공유 상태.
            DriveLiveState.shared.updateGear(sample.gear)
            DriveLiveState.shared.updateBattery(sample.batteryPercent)
            DriveLiveState.shared.updateActiveTripDistance(
                self.isRecordingTrip ? self.activeTripDistanceKm : nil)
            // PiP 자동 표시는 주행 중이고 설정된 경로가 있을 때만: 경로 유무를 먼저 반영하고
            // 주행 상태(기어 D·R 또는 구간 기록 중)를 갱신한다.
            self.syncPiPRouteActive()
            PiPManager.shared.updateDriving(sample.gear.isDriving || self.recorder.isRecording)
            #if canImport(ActivityKit)
            // 잠금화면 표시에도 실제 안내·단속 상태를 넘긴다(0.7.119).
            // 전에는 guide·camera를 늘 nil로 넘겨서, 대시보드 화면이 아닐 때는 단속이 끝나도
            // 잠금화면에 마지막 단속 배지가 남았다(이제 camera nil이면 목적지 유무와 무관하게 비운다).
            // BLE 미연결('연결 대기 중')이면 잠금화면에도 단속 표시를 넘기지 않는다(0.7.120).
            // 주행 중 일시 공백(0.7.125)에는 isDrivingContinuity로 계속 넘긴다.
            var liveCamera: CameraAlert? = DriveSettings.cameraAlerts && self.isDrivingContinuity
                ? KakaoSafetyService.shared.alert
                : nil
            // 잠금화면 과속 표시도 SDK 판정(onViolation)이 아니라 설정 퍼센트
            // 단일 판정을 따른다(0.7.135).
            liveCamera?.isOverSpeed = OverSpeedWarning.shared.isActive
            LiveActivityManager.shared.update(sample: sample,
                                              guide: RouteGuideService.shared.guide,
                                              camera: liveCamera)
            #endif
        }
        logText = logStore.text
        let hasAnyLog = !logStore.isEmpty
        if hasLogs != hasAnyLog { hasLogs = hasAnyLog }
        service.onLog = { [weak self] message in
            self?.appendLog(message)
        }
        #if canImport(ActivityKit)
        LiveActivityManager.shared.onLog = { [weak self] message in
            self?.appendLog(message)
        }
        // 이전 실행(앱 재시작)에서 OS에 남은 좀비 Live Activity(옛 목적지·주행 카드)를 정리한다(0.7.122).
        LiveActivityManager.shared.end(reason: "앱 재시작 초기화")
        #endif
        #if canImport(CallKit)
        // 통화 중 내비 음성 안내를 쉬게 하려고 앱을 열 때부터 통화를 감시한다.
        _ = CallObserver.shared
        #endif
        homeName = UserDefaults.standard.string(forKey: "homeName") ?? homeName
        homeAddress = UserDefaults.standard.string(forKey: "homeAddress") ?? ""
        homeLatitudeText = UserDefaults.standard.string(forKey: "homeLatitude") ?? ""
        homeLongitudeText = UserDefaults.standard.string(forKey: "homeLongitude") ?? ""
        companyName = UserDefaults.standard.string(forKey: "companyName") ?? companyName
        companyAddress = UserDefaults.standard.string(forKey: "companyAddress") ?? ""
        companyLatitudeText = UserDefaults.standard.string(forKey: "companyLatitude") ?? ""
        companyLongitudeText = UserDefaults.standard.string(forKey: "companyLongitude") ?? ""
        sendRecords = Self.loadSendRecords()
        locationManager.onLocation = { [weak self] location in
            Task { @MainActor in
                guard let self else { return }
                // 좌표·정확도·속도가 직전과 완전히 같으면 재대입하지 않아 불필요한 재렌더를 막는다.
                // 단, 속도 신선도 판정(최근 30초)이 낡지 않도록 25초가 지나면 한 번은 갱신한다.
                if let previous = self.lastPhoneLocation,
                   previous.coordinate.latitude == location.coordinate.latitude,
                   previous.coordinate.longitude == location.coordinate.longitude,
                   previous.horizontalAccuracy == location.horizontalAccuracy,
                   previous.speed == location.speed,
                   location.timestamp.timeIntervalSince(previous.timestamp) < 25 {
                    // 같은 위치 재대입 생략
                } else {
                    self.lastPhoneLocation = location
                }
                DriveLiveState.shared.updateGPSSpeed(
                    metersPerSecond: location.speed,
                    horizontalAccuracy: location.horizontalAccuracy,
                    speedAccuracy: location.speedAccuracy)
                // BLE 샘플이 멈춰도 이번 구간 거리·단속 안내가 폰 GPS로 이어지게 한다.
                self.recorder.accumulatePhoneLocation(location)
                self.refreshRecordingState()
                self.refreshActiveTrip()
                if self.isRecordingTrip {
                    DriveLiveState.shared.updateActiveTripDistance(self.activeTripDistanceKm)
                }
                if location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100 {
                    // 단속 음성 필터(경로선 이탈 판정)가 KNSDK 현위치(KATEC)와 짝지어 쓸 폰 GPS 좌표.
                    ActiveRouteSafetyFilter.shared.updatePosition(
                        lat: location.coordinate.latitude, lon: location.coordinate.longitude)
                    // 자동 전환 경로의 누적 주행 거리 fallback(0.7.182).
                    self.accumulateRouteTrackedDistance(lat: location.coordinate.latitude,
                                                        lon: location.coordinate.longitude)
                    // BLE 미연결('연결 대기 중')에는 걸어 다니는 폰 GPS로 단속 안내를 구동하지 않는다(0.7.120).
                    // 주행 중 일시 공백(0.7.125)·앱 재시작·BLE 끊김 중 폰 GPS 주행(0.7.182)에는
                    // 단속 안내를 폰 GPS로 계속/자동 재개한다.
                    // 사용자가 직접 연 내비 모드(KNNaviView)는 SDK 안내를 유지한다.
                    if self.isDrivingContinuity || self.hasPhoneDrivingFallback
                        || KakaoSafetyService.shared.isNaviModeActive {
                        KakaoSafetyService.shared.startIfNeeded(nativeKey: self.kakaoNativeKey)
                    }
                    if self.isDrivingContinuity || self.hasPhoneDrivingFallback {
                        // GPS 속도가 바뀐 순간에도 판정이 바로 따라가게 한다(0.7.135).
                        self.updateOverSpeedWarning()
                    }
                }
                self.refreshRouteActivity()
                self.checkAutoSwitch(location: location, source: "폰GPS")
            }
        }
        vehicleName = UserDefaults.standard.string(forKey: "vehicleName") ?? vehicleName
        batteryCapacityText = UserDefaults.standard.string(forKey: "batteryCapacity") ?? ""
        recorder.vehicleName = vehicleName
        loadDisplaySnapshot()
        restoreRouteState()
        // 기록 자동 시작은 autoStartLogging()이 맡는다(설정 토글·방금 중지한 경우를 반영).
    }

    /// 과속 경고 단일 판정(0.7.135): 깜빡임과 경고음이 같은 기준을 쓴다.
    /// 기준은 사용자가 설정한 퍼센트 하나뿐이다. 카카오 단속 카메라의 제한속도가 있는
    /// 상태에서 표시 속도 >= 제한속도 × (1 + 설정 퍼센트)이면 경고가 켜지고,
    /// 켜지는 순간 앱 비프가 울리며 켜져 있는 동안 반복된다.
    /// BLE 샘플(주행 중 0.2초)과 폰 GPS 콜백 양쪽에서 불러 판정이 늦지 않게 한다.
    private func updateOverSpeedWarning(sampleSpeedKmh: Double? = nil) {
        guard DriveSettings.cameraAlerts, isDrivingContinuity || hasPhoneDrivingFallback else {
            OverSpeedWarning.shared.reset()
            return
        }
        guard let camera = KakaoSafetyService.shared.alert,
              let limit = camera.limitKmh,
              let speed = DriveLiveState.shared.displaySpeedKmh ?? sampleSpeedKmh
                  ?? recentPhoneDrivingSpeedKmh else {
            OverSpeedWarning.shared.update(active: false, limitKmh: nil)
            return
        }
        let active = speed >= Double(limit) * DriveSettings.overSpeedFactor
        OverSpeedWarning.shared.update(active: active, limitKmh: limit)
    }

    func requestPairing() {
        guard vin.count == 17 else { statusText = "VIN은 17자리여야 합니다"; return }
        service.saveVIN(vin)
        Task { await service.requestPairing(vin: vin, asOwner: pairAsOwner) }
    }

    func toggleLogging() {
        if isLogging {
            stopLogging()
        } else {
            guard vin.count == 17 else { statusText = "VIN은 17자리여야 합니다"; return }
            beginLogging(auto: false)
        }
    }

    /// 앱 시작·포그라운드 복귀·단축어(drivelog://start)에서 부른다.
    /// 설정이 꺼져 있거나 방금 사용자가 '중지'를 누른 직후에는 건너뛴다.
    /// - Parameter forced: 단축어처럼 사용자가 직접 부른 경우에는 설정·중지 억제를 무시한다.
    @discardableResult
    func autoStartLogging(forced: Bool = false) -> Bool {
        // 앱 시작·포그라운드 복귀 때마다 백업부터 시도한다(10분 간격 제한).
        // 구간 확정 때만 돌던 기존 구조에서는 확정 이벤트를 놓치면 백업이 멈췄다.
        backupOnLaunch()
        guard vin.count == 17 else {
            if forced { statusText = "VIN 17자리를 먼저 등록해 주세요" }
            return false
        }
        guard !isLogging else { return false }
        guard forced || DriveSettings.autoConnectOnLaunch else { return false }
        if !forced, let until = autoStartSuppressedUntil, Date() < until { return false }
        beginLogging(auto: true)
        return true
    }

    /// drivelog://start, drivelog:// 같은 주소를 단축어·자동화에서 열었을 때.
    func handleOpenURL(_ url: URL) {
        guard url.scheme?.lowercased() == "drivelog" else { return }
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard host.isEmpty || host == "start" || path == "start" else { return }
        autoStartLogging(forced: true)
    }

    private func beginLogging(auto: Bool) {
        // 자동 절전 중에 기록을 시작하면 절전을 먼저 풀고 정상 상태로 돌아간다(0.8.15).
        if isBackgroundIdleSleeping { exitBackgroundIdleSleep() }
        if auto { statusText = "자동으로 연결하는 중..." }
        service.saveVIN(vin)
        UserDefaults.standard.set(vehicleName, forKey: "vehicleName")
        UserDefaults.standard.set(batteryCapacityText, forKey: "batteryCapacity")
        UserDefaults.standard.set(true, forKey: "wasLogging")
        recorder.vehicleName = vehicleName
        recorder.batteryCapacityKwh = Double(batteryCapacityText) ?? 0
        locationManager.requestPermission()
        // A new logging session may target a different vehicle.
        fsdTracker = FSDAssistanceTracker()
        fsdGapStartedAt = nil
        fsdGapNoticeSent = false
        fsdConnectionCheckLogged = false
        lastFSDGapLogAt = nil
        refreshAssistedDriving()
        startLiveTicker()
        service.startLogging(vin: vin)
        isLogging = true
        refreshLocationUsage()
        autoStartSuppressedUntil = nil
    }

    /// 기록 중지. 바로 다시 자동 시작되지 않도록 잠깐 억제한다.
    /// - Parameter suppressAutoStart: 차와 멀어져 자동으로 멈출 때는 false — 돌아와 앱을 열면 다시 연결되게.
    private func stopLogging(suppressAutoStart: Bool = true) {
        liveTickerTask?.cancel()
        liveTickerTask = nil
        service.stopLogging()
        if let leg = recorder.finishCurrentTrip() {
            legs = recorder.legs
            handleFinalizedLeg(leg)
        }
        isRecordingTrip = false
        refreshActiveTrip()
        DriveLiveState.shared.updateActiveTripDistance(nil)
        // 기록을 멈췄으면 자동 PiP도 내린다.
        PiPManager.shared.updateDriving(false)
        syncPiPRouteActive()
        #if canImport(ActivityKit)
        // 기록 중지 시 잠금화면 Live Activity(옛 목적지·주행 카드)도 즉시 정리한다(0.7.122).
        LiveActivityManager.shared.end(reason: "기록 중지")
        #endif
        if isLogging { isLogging = false }
        // Intentional stop is unlike a reconnect: do not carry stats into another car.
        fsdTracker = FSDAssistanceTracker()
        fsdGapStartedAt = nil
        fsdGapNoticeSent = false
        fsdConnectionCheckLogged = false
        refreshAssistedDriving()
        setBLESampleFresh(false, continuity: false)
        refreshVehicleInfoVisibility(continuity: false)
        if hasActiveRoute || (!routeStops.isEmpty && !routeCurrentSent) { startLiveTicker() }
        UserDefaults.standard.set(false, forKey: "wasLogging")
        // 기록 중지 뒤에는 위치 프로필을 다시 계산한다: 백그라운드에서는 멈추고,
        // 앞에 떠 있을 때만 거리 표시용 저정밀도(10m)로 남는다(0.7.144).
        refreshLocationUsage()
        if suppressAutoStart {
            autoStartSuppressedUntil = Date().addingTimeInterval(Self.autoStartSuppression)
        }
    }

    /// BLE 샘플 도착과 무관하게 1초마다 주행 시간·구간 거리를 다시 계산하고,
    /// 샘플이 오래 끊기면 진단 로그를 남긴다(경로안내 멈춤 원인 추적용).
    /// 주차 60초 경과·BLE 공백 60초+정지 상태에서는 새 샘플 없이도 구간을 마감하고,
    /// 차와 120초 이상 멀어졌으면 백그라운드 로깅·카카오 단속 안내를 자동으로 멈춘다.
    private func startLiveTicker() {
        liveTickerTask?.cancel()
        liveTickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                // 자동 절전·기록 중지로 취소되면 깨어난 직후 한 번 더 돌지 않고 바로 끝낸다(0.8.15).
                guard !Task.isCancelled else { return }
                // 기록도 경로도 없으면 1초마다 깨는 루프를 끝낸다(0.7.164).
                // 다시 필요해지는 진입점(기록 시작·경로 전송·복원)은 모두 startLiveTicker를 부른다.
                guard let self, self.isLogging || self.hasActiveRoute
                        || (!self.routeStops.isEmpty && !self.routeCurrentSent) else {
                    // 취소된 옛 티커가 새로 시작된 티커의 참조를 지우지 않게 한다.
                    if !Task.isCancelled { self?.liveTickerTask = nil }
                    return
                }
                self.refreshRouteActivity()
                // 위치 콜백이 끊겨도 1초마다 마지막 폰 위치로 자동 전환을 다시 판정한다.
                if let location = self.lastPhoneLocation,
                   Date().timeIntervalSince(location.timestamp) < 30 {
                    self.checkAutoSwitch(location: location, source: "타이머")
                }
                self.retryUnsentRouteStopIfNeeded()
                // 자동 전환 경로의 최종 목적지 ETA(카카오 길찾기) — 시작·정차지 변경 직후와 5분마다(0.7.182).
                self.refreshFinalDestinationETAIfNeeded()
                // BLE 샘플 신선도(연결 배지)와 PiP용 경로 유무를 1초마다 반영한다.
                self.refreshSampleFreshness()
                self.syncPiPRouteActive()
                // 주행·경로·탭 상태가 바뀌면 위치 정밀도 프로필도 1초 안에 맞춘다(0.7.144).
                self.refreshLocationUsage()
                guard self.isLogging else { continue }

                let now = Date()
                let phoneSpeed = self.currentPhoneSpeedMps(now: now)
                // 주차 60초 경과 또는 BLE 공백 60초 + 폰 GPS 정지/도보이면 새 샘플 없이도 구간 마감.
                if let leg = self.recorder.finishIfParkedOrStale(now: now, phoneSpeedMps: phoneSpeed) {
                    self.legs = self.recorder.legs
                    self.handleFinalizedLeg(leg)
                }
                self.refreshRecordingState()
                self.refreshActiveTrip()
                if self.isRecordingTrip {
                    DriveLiveState.shared.updateActiveTripDistance(self.activeTripDistanceKm)
                } else {
                    DriveLiveState.shared.updateActiveTripDistance(nil)
                }
                // PiP 주행 상태도 신선한 BLE 기어·기록 여부로 다시 맞춘다(끊긴 옛 기어 D로
                // 무한정 '주행 중'을 유지하지 않게). 주행 연속 구간(0.7.125)에는 유지한다.
                let gearDriving = self.isDrivingContinuity
                    && (self.lastSample?.gear.isDriving ?? false)
                PiPManager.shared.updateDriving(gearDriving || self.recorder.isRecording)

                if let last = self.lastSampleAt {
                    let stale = now.timeIntervalSince(last)
                    if stale > 10,
                       self.lastSampleStaleLogAt.map({ now.timeIntervalSince($0) > 30 }) ?? true {
                        self.lastSampleStaleLogAt = now
                        self.appendLog("진단: BLE 샘플 \(Int(stale))초째 없음 · 폰 GPS로 안내/구간 갱신 중 · 기록중=\(self.recorder.isRecording)")
                    }
                    // 차와 완전히 멀어짐: 120초 이상 BLE 샘플 없음 + 구간 기록 끝 + 경로 없음 +
                    // 주행 속도 없음. 이때만 백그라운드 로깅과 카카오 단속 안내를 자동 종료한다.
                    if stale >= 120, !self.recorder.isRecording,
                       !self.hasActivePiPRoute, (phoneSpeed ?? 0) < 1.5 {
                        self.appendLog("진단: BLE \(Int(stale))초째 없음·구간 종료·경로 없음 — 자동 기록 중지")
                        KakaoSafetyService.shared.stop()
                        self.stopLogging(suppressAutoStart: false)
                        continue
                    }
                }
            }
        }
    }

    /// 구간 기록 상태가 실제로 바뀔 때만 @Published에 대입한다(0.7.139).
    private func refreshRecordingState() {
        let recording = recorder.isRecording
        // 기록이 시작되면 백그라운드 자동 절전 카운트다운을 취소한다(0.8.15).
        if recording { backgroundIdleStartedAt = nil }
        if isRecordingTrip != recording {
            isRecordingTrip = recording
            refreshLocationUsage()
        }
    }

    /// 진행 중 구간의 실시간 거리·시간을 화면에 반영한다.
    /// 기록이 끝났으면 0으로 되돌려 다음 구간 전까지 빈 값이 남지 않게 한다.
    /// 0.2초 샘플마다 불려도 표시 단위(거리 0.01km·시간 1초)가 바뀔 때만 @Published에 대입한다(0.7.139).
    private func refreshActiveTrip() {
        guard recorder.isRecording else {
            if activeTripDistanceKm != 0 { activeTripDistanceKm = 0 }
            if activeTripDurationSeconds != 0 { activeTripDurationSeconds = 0 }
            if activeTripAverageWhPerKm != nil { activeTripAverageWhPerKm = nil }
            return
        }
        // 같은 구간 안에서는 거리가 뒤로 튀지 않게 단조 증가로 유지한다(옛 샘플·GPS 흔들림 차단).
        let distance = max(activeTripDistanceKm, recorder.currentTripDistanceKm)
        if distance - activeTripDistanceKm >= 0.01 {
            activeTripDistanceKm = distance
        }
        let duration = recorder.currentTripDurationSeconds
        if Int(duration) != Int(activeTripDurationSeconds) {
            activeTripDurationSeconds = duration
        }
        let average = recorder.currentTripAverageWhPerKm
        if activeTripAverageWhPerKm != average {
            activeTripAverageWhPerKm = average
        }
    }

    func searchPlaces(keyword: String) async -> [DestinationPlace] {
        let near = locationManager.lastLocation.map {
            (lat: $0.coordinate.latitude, lon: $0.coordinate.longitude)
        }
        let key = kakaoKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            destinationStatus = "설정에서 카카오 REST 키를 먼저 넣어 주세요"
            return []
        }
        do {
            let places = try await KakaoPlaceSearch.search(keyword: keyword, apiKey: key, near: near, prioritizeIntent: true)
            destinationStatus = "검색 결과 \(places.count)개"
            return places
        } catch {
            destinationStatus = error.localizedDescription
            return []
        }
    }

    /// 주소 한 줄을 카카오 주소 검색으로 좌표로 바꾼다. 집/회사 설정에서 쓴다.
    func geocodeAddress(_ address: String) async -> DestinationPlace? {
        let query = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        if routeEngine == .naver, let place = try? await NaverMapsService.geocode(query, credentials: naverCredentials) { return place }
        if let place = try? await KakaoPlaceSearch.geocode(address: query, apiKey: kakaoKey) { return place }
        if routeEngine != .naver, let place = try? await NaverMapsService.geocode(query, credentials: naverCredentials) { return place }
        destinationStatus = "주소 검색 실패 · API 키 및 주소 확인"
        return nil
    }

    var homePlace: DestinationPlace? {
        place(name: homeName, address: homeAddress,
              latitudeText: homeLatitudeText, longitudeText: homeLongitudeText)
    }

    var companyPlace: DestinationPlace? {
        place(name: companyName, address: companyAddress,
              latitudeText: companyLatitudeText, longitudeText: companyLongitudeText)
    }

    private func place(name: String, address: String,
                       latitudeText: String, longitudeText: String) -> DestinationPlace? {
        guard let lat = Double(latitudeText), let lon = Double(longitudeText) else { return nil }
        return DestinationPlace(name: name.isEmpty ? address : name,
                                roadAddress: address, lotAddress: "",
                                latitude: lat, longitude: lon)
    }

    func startLocationForDestination() {
        locationManager.requestPermission()
        refreshLocationUsage()
    }

    /// Prefer the newest actual phone fix, rather than only the throttled UI value.
    /// Route previews may be requested away from the car, so don't substitute an old vehicle fix.
    func freshRoutePreviewLocation(now: Date = Date()) -> CLLocation? {
        [locationManager.lastLocation, lastPhoneLocation].compactMap { $0 }
            .filter {
                RouteDetailSupport.usablePreviewOrigin(latitude: $0.coordinate.latitude,
                    longitude: $0.coordinate.longitude, age: now.timeIntervalSince($0.timestamp),
                    accuracy: $0.horizontalAccuracy)
            }.max { $0.timestamp < $1.timestamp }
    }

    /// Wake the paused low-power phone GPS only while a foreground route preview
    /// is waiting. Bound the wait and restore the original profile on every exit.
    func acquireRoutePreviewLocation() async -> CLLocation? {
        guard appInForeground, selectedTab == 1,
              !locationManager.routeLocationPermissionDenied else { return nil }
        if let fix = freshRoutePreviewLocation() { return fix }
        guard !routePreviewLocationRequested else { return nil }
        routePreviewLocationRequested = true
        defer {
            routePreviewLocationRequested = false
            refreshLocationUsage()
        }
        locationManager.requestPermission()
        refreshLocationUsage()
        let deadline = ProcessInfo.processInfo.systemUptime + 12
        while !Task.isCancelled, appInForeground, selectedTab == 1,
              !locationManager.routeLocationPermissionDenied,
              ProcessInfo.processInfo.systemUptime < deadline {
            if let fix = freshRoutePreviewLocation() { return fix }
            do { try await Task.sleep(nanoseconds: 250_000_000) }
            catch { return nil }
        }
        guard !Task.isCancelled, appInForeground, selectedTab == 1,
              !locationManager.routeLocationPermissionDenied else { return nil }
        return freshRoutePreviewLocation()
    }

    /// 앱의 포그라운드/백그라운드 전환을 반영한다(0.7.144, 0.7.147 보완, 0.8.15 자동 절전).
    /// 백그라운드에서도 주행·기록·경로 안내 중에는 위치 업데이트를 유지하고,
    /// 주차 중이고 기록도 경로 안내도 없을 때만 멈춰 배터리를 아낸다.
    /// 백그라운드로 내려가면 차량 미연결 + 주행·기록 아님 상태를 5분 지켜보다 자동 절전에 들어가고,
    /// 포그라운드로 돌아오면 카운트다운을 취소하고 멈췄던 서비스를 바로 재개한다.
    func handleScenePhase(isForeground: Bool) {
        guard appInForeground != isForeground else { return }
        appInForeground = isForeground
        if isForeground {
            stopBackgroundIdleWatcher(reset: true)
            if isBackgroundIdleSleeping { exitBackgroundIdleSleep() }
        } else {
            startBackgroundIdleWatcher()
        }
        refreshLocationUsage()
    }

    // MARK: - 백그라운드 유휴 자동 절전 (0.8.15)

    /// 백그라운드에 있는 동안 '차량 BLE 미연결 + 주행·기록 아님' 상태가 5분 이어지면 자동 절전에 들어간다.
    /// 1초마다 조건을 다시 확인해, BLE가 연결되거나 주행·기록이 시작되면 카운트다운을 0으로 되돌린다.
    private func startBackgroundIdleWatcher() {
        backgroundIdleTask?.cancel()
        backgroundIdleStartedAt = nil
        backgroundIdleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard !self.appInForeground, !self.isBackgroundIdleSleeping else { return }
                if self.isBackgroundIdleNow {
                    let started = self.backgroundIdleStartedAt ?? Date()
                    if self.backgroundIdleStartedAt == nil { self.backgroundIdleStartedAt = started }
                    if Date().timeIntervalSince(started) >= Self.backgroundIdleSleepSeconds {
                        self.enterBackgroundIdleSleep()
                        return
                    }
                } else {
                    self.backgroundIdleStartedAt = nil
                }
            }
        }
    }

    /// 유휴 감시 태스크를 멈춘다. reset이 true면 카운트다운 시작 시각도 지운다.
    private func stopBackgroundIdleWatcher(reset: Bool) {
        backgroundIdleTask?.cancel()
        backgroundIdleTask = nil
        if reset { backgroundIdleStartedAt = nil }
    }

    /// 자동 절전 후보(차량 BLE 미연결 + 주행·기록 아님)인지.
    /// 차량 세션이 살아 있거나 주행 연속·폰 GPS 주행·구간 기록·내비 모드 중이면 절전하지 않는다.
    private var isBackgroundIdleNow: Bool {
        if service.status == .connected || isBLESampleFresh { return false }
        if isRecordingTrip || recorder.isRecording { return false }
        if isDrivingContinuity || hasPhoneDrivingFallback { return false }
        if KakaoSafetyService.shared.isNaviModeActive { return false }
        return true
    }

    /// 5분 유휴가 확인되면 위치·BLE 폴링·타이머·오디오 세션을 멈춘다(앱은 종료하지 않는다).
    private func enterBackgroundIdleSleep() {
        guard !isBackgroundIdleSleeping else { return }
        isBackgroundIdleSleeping = true
        backgroundIdleTask = nil
        backgroundIdleStartedAt = nil
        // 1) 위치 업데이트 중지(우리 CLLocationManager + 카카오내비 SDK 백그라운드 GPS)
        refreshLocationUsage()
        if let sdk = KNSDK.sharedInstance() { KNSetGPSBackgroundUpdate(sdk, false) }
        // 2) BLE 폴링·재연결 루프 중지(기록 의도·캐시는 유지해 복귀 시 그대로 재개)
        service.pauseForIdleSleep()
        // 3) 1초 티커 등 타이머 중지
        liveTickerTask?.cancel()
        liveTickerTask = nil
        // 4) 백그라운드 오디오 세션 반납(PiP가 실제로 떠 있으면 PiP 유지를 위해 건드리지 않는다)
        if !PiPManager.shared.isActive {
            AlertSound.shared.releaseAudioSessionForIdleSleep()
        }
        appendLog("진단: 백그라운드 유휴 5분 경과 · 자동 절전 진입")
    }

    /// 포그라운드 복귀 시 자동 절전을 풀고 멈췄던 서비스를 바로 재개한다.
    private func exitBackgroundIdleSleep() {
        guard isBackgroundIdleSleeping else { return }
        isBackgroundIdleSleeping = false
        if let sdk = KNSDK.sharedInstance() { KNSetGPSBackgroundUpdate(sdk, true) }
        service.resumeFromIdleSleep()
        if isLogging || hasActiveRoute || (!routeStops.isEmpty && !routeCurrentSent) {
            startLiveTicker()
        }
        refreshLocationUsage()
        appendLog("진단: 자동 절전 해제 · 서비스 재개")
    }

    /// 지금 필요한 위치 정밀도를 계산해 LocationManager에 반영한다(0.7.144 → 0.7.147).
    /// - 정밀(최고 정확도): 구간 기록 중 · 기어 D/R 주행 중 · 경로 안내/경유 경로 있음 · 앞화면의 내비 탭.
    /// - 보통(10m): 앱이 앞에 있거나 기록 중인데 주차 중일 때. 거리 표시·검색·기록 유지용.
    /// - 꺼짐: 백그라운드에서 주차 중이고 기록도 경로 안내도 없을 때만(위치 업데이트 자체를 멈춘다).
    ///
    /// 0.7.147 회귀 수정: 예전에는 `high`만 보고 백그라운드 유지 여부를 정해,
    /// BLE 샘플이 잠깐 낡아 isDrivingContinuity·기어(D/R)가 풀리면 기록 중이어도
    /// 위치 업데이트가 멈췄다. 그러면 iOS가 앱을 정지·종료해 복귀 시 앱이 콜드 스타트되고
    /// 수신 정보·경로 안내 세션이 끊겼다. 이제는 기록 중(isLogging·isRecordingTrip)이거나
    /// 주행(D/R)·활성 경로 안내 중이면 백그라운드에서도 위치 업데이트를 끊지 않는다.
    func refreshLocationUsage() {
        // 백그라운드 유휴 자동 절전 중에는 위치 업데이트를 완전히 멈춘다(0.8.15).
        if isBackgroundIdleSleeping {
            locationManager.configure(active: false, highAccuracy: false)
            return
        }
        let gearDriving = isDrivingContinuity && (lastSample?.gear.isDriving ?? false)
        let parkedSample = lastSample?.gear == .park
        let naviForeground = appInForeground && selectedTab == 2
        // 활성 경로 안내: 경유 경로 진행·전송 재시도·앱 길안내(REST/SDK) 살아 있음·카카오 목적지 안내 중.
        let routeGuidance = hasActivePiPRoute || routeQueueVisible
            || KakaoSafetyService.shared.hasActiveTripDestination
        // 앱이 백그라운드로 내려가도 위치 업데이트를 유지해야 하는 상태.
        let keepInBackground = isLogging || isRecordingTrip || gearDriving || routeGuidance
        // 최고 정확도가 필요한 상태: 기록 중 구간 · 기어 D/R 주행 · 활성 경로 안내 · 앞화면 내비 탭,
        // 또는 기록 중이면서 주차(P)는 아닌 상태.
        let high = isRecordingTrip || gearDriving || hasActivePiPRoute || naviForeground
            || (routePreviewLocationRequested && appInForeground && selectedTab == 1)
            || (isLogging && !parkedSample)
        let active = high || keepInBackground || appInForeground
        // 저정밀 대기 상태에서의 자동 일시정지는 앱이 앞에 있을 때만 허용한다.
        // 백그라운드 유지 중에는 iOS가 앱을 잠들게 두지 않도록 끈다(0.7.147).
        locationManager.configure(active: active, highAccuracy: high, allowAutoPause: appInForeground)
    }

    func distanceText(to place: DestinationPlace) -> String? {
        guard let location = locationManager.lastLocation else { return nil }
        let meters = location.distance(
            from: CLLocation(latitude: place.latitude, longitude: place.longitude))
        if meters < 1000 { return String(format: "%.0fm", meters) }
        return String(format: "%.1fkm", meters / 1000)
    }

    /// 경유지 + 최종 목적지 전송.
    /// - 자동 전환 켜짐: 첫 정차지를 지금 보내고 나머지는 autoSwitchKm km 전에 자동 전송한다.
    /// - 자동 전환 꺼짐(일괄 모드): 경유지+최종 목적지를 한 번에 보내고, 도착 시 앱 안내만 넘긴다.
    func sendRoute(waypoints: [StopDraft], final: StopDraft,
                   purpose: TripPurpose, autoSwitch: Bool,
                   autoSwitchKm: Double = DriveSettings.waypointAutoSwitchKm,
                   autoSwitchKmPerStop: [Double]? = nil,
                   priority: String = "RECOMMEND",
                   provider: RouteEngine? = nil,
                   selectedPreview: [CLLocationCoordinate2D]? = nil) {
        // Don't overlap a confirmed native-map transfer with another vehicle command.
        guard naviPickedVehicleTask == nil else {
            destinationStatus = "내비 목적지를 전송 중이에요. 응답 뒤 다시 보내 주세요."
            return
        }
        dismissNaviPickedVehicleState()
        // New routes cannot silently transmit unverifiable generated pins.
        // Existing active/restored routes keep their explicit manual controls.
        // 0.8.59: `via`로만 승인된 핀(autoSwitchAllowed == false)은 자동 전환(단일
        // destination 전송)에 쓰지 않고 수동 전체 전송(sendDestinations 일괄 전송)으로만
        // 보낸다. 자동 전환 ON으로는 보내지 않는다.
        if waypoints.contains(where: { stop in
            guard stop.isAutoRouteWaypoint == true else { return false }
            guard let corridor = stop.branchHandoffCorridor, corridor.isReadyForAutomaticHandoff,
                  corridor.matchesPin(lat: stop.place.latitude, lon: stop.place.longitude) else { return true }
            let manualOnly = stop.autoSwitchAllowed == false
            if autoSwitch { return manualOnly }
            return false
        }) {
            destinationStatus = "자동 경유지를 다시 확인해 주세요. 미검증 지점은 전송하지 않았어요."
            appendLog("진단: 미검증 자동 경유지 전송 차단 · 새 경로 필요")
            return
        }
        routeGeneration += 1
        routeStops = waypoints + [final]
        routeIndex = 0
        // 정차지 중 하나라도 업무용을 켰으면 경로 전체가 업무용이다.
        // 끈 경유지는 업체명 없이 거리만 포함된다(단순 경유).
        routePurpose = routeStops.contains(where: \.businessOn) ? .business : purpose
        routeAutoSwitch = autoSwitch
        // 팝업에서 고른 경로 조건(추천·최단 시간·무료 도로)을 저장해 최종 목적지 ETA에도 쓴다(0.7.190).
        routePriority = Self.normalizedRoutePriority(priority)
        routeProvider = provider
        // 출퇴근 즐겨찾기는 1~5km(0.7.154), 목적지 화면 슬라이더는 2~10km라서 하한을 1km로 둔다.
        routeAutoSwitchMeters = min(max(autoSwitchKm, 1), 10) * 1000
        // 경유지별로 다른 자동 전환 거리가 오면 정차지 순서대로 저장한다(혼합 도로 방어).
        if let list = autoSwitchKmPerStop {
            var metersList: [Double] = []
            for km in list { metersList.append(min(max(km, 1), 10) * 1000) }
            routeAutoSwitchMetersPerStop = metersList
        } else {
            routeAutoSwitchMetersPerStop = nil
        }
        routeGroupId = UUID()
        resetRouteRuntimeEvidence()
        if let selectedPreview, selectedPreview.count <= 50_000 {
            selectedRouteAdherence = RouteGeometrySupport.PreviewAdherence(
                selectedPreview.map { (lat: $0.latitude, lon: $0.longitude, alongM: 0.0) })
        }
        routeUserRequestedAt = Date()
        routePlanRevision = 0
        routeRestFacilities = [:]
        restParkingCandidate = nil
        clearFinalDestinationETA()
        routeCurrentSent = false
        // 자동 전환 경로의 주행 거리·시간은 정차지 전환과 무관하게 경로 시작부터 이어진다(0.7.182).
        routeStartedAt = Date()
        refreshRouteActivity()
        routeStartOdometerKm = displaySample?.odometerKm
        routeTrackedKm = 0
        routeLastPosition = nil
        lastRouteSendAttemptAt = nil
        resetRouteRetryState()
        saveRouteState()
        startLocationForDestination()
        startLiveTicker()
        syncPiPRouteActive()
        appendLog("진단: 경유 경로 시작 · 정차지 \(routeStops.count)개 · 자동전환=\(autoSwitch) (\(Self.kmText(routeAutoSwitchMeters)) 전) · 경로조건=\(routePriority)\(isBatchRoute ? " · 일괄 전송" : "")")
        if isBatchRoute {
            sendBatchStops()
        } else {
            sendCurrentStop()
        }
    }

    /// 경로 조건 문자열을 RECOMMEND·OPTIMAL·FREE 중 하나로 정리한다(그 밖의 값은 RECOMMEND).
    private static func normalizedRoutePriority(_ priority: String) -> String {
        switch priority {
        case "OPTIMAL", "FREE": return priority
        default: return "RECOMMEND"
        }
    }

    /// 최종 목적지 ETA 진단 로그에 표시할 경로 조건 이름(0.7.190).
    private static func finalETAPriorityLabel(_ priority: String, provider: RouteEngine) -> String {
        switch priority {
        case "OPTIMAL": return "네이버 추천경로"
        case "FREE": return "무료 도로"
        default: return provider == .naver ? "네이버 추천경로" : "카카오 추천경로"
        }
    }

    /// 정차지 index에 적용되는 자동 전환 거리(m). 경유지별 값이 있으면 그 값을, 없으면 공통 값을 쓴다.
    private func switchMeters(at index: Int) -> Double {
        if routeStops.indices.contains(index), routeStops[index].isAutoRouteWaypoint == true,
           let radius = routeStops[index].branchSwitchRadiusM,
           radius.isFinite, radius >= 35, radius <= 10_000 {
            return radius
        }
        return configuredSwitchMeters(at: index)
    }

    private func configuredSwitchMeters(at index: Int) -> Double {
        if let list = routeAutoSwitchMetersPerStop, index >= 0, index < list.count {
            return list[index]
        }
        return routeAutoSwitchMeters
    }

    /// 현재 향하는 정차지에 적용되는 자동 전환 거리(m).
    private var currentSwitchMeters: Double { switchMeters(at: routeIndex) }

    private var currentHandoffKey: String? {
        guard routeStops.indices.contains(routeIndex) else { return nil }
        return "\(routeGroupId.uuidString)#\(routePlanRevision)#\(routeGeneration)#\(routeStops[routeIndex].id.uuidString)"
    }

    var activeAutoRoutingPin: Bool {
        guard routeQueueVisible && hasActiveRoute && routeAutoSwitch,
              routeStops.indices.contains(routeIndex) else { return false }
        let stop = routeStops[routeIndex]
        return stop.isAutoRouteWaypoint == true && routeRestFacilities[stop.id] == nil
    }

    /// Ending a separate SDK leg or reaching a synthetic pin does not mean
    /// the final trip ended. Retain the queue, but require an explicit
    /// manual handoff. An explicit cancel still clears it normally.
    @discardableResult
    func holdAutomaticPinForManual(reason: String) -> Bool {
        guard activeAutoRoutingPin, routeCurrentSent,
              let key = currentHandoffKey else { return false }
        if branchHandoffHeldKey != key {
            branchHandoffHeldKey = key
            branchHandoffReason = reason + " · 수동 전환"
            branchHandoffTracker.invalidate()
            appendLog("진단: 자동 핀 전환 보류 · \(reason) · 현재 핀이 차량 목적지로 남을 수 있음 · 정차 후 수동 전환")
            updateActiveRouteText()
        }
        return true
    }

    var activeAutoHandoffWarning: String? {
        guard routeQueueVisible && hasActiveRoute && routeAutoSwitch,
              routeStops.indices.contains(routeIndex) else { return nil }
        let stop = routeStops[routeIndex]
        guard stop.isAutoRouteWaypoint == true, routeRestFacilities[stop.id] == nil else { return nil }
        // 0.8.59: via로만 승인된 핀은 자동 전환을 쓰지 않는다(수동 유지).
        if stop.autoSwitchAllowed == false { return "자동 전환 비활성 · 수동 전환" }
        guard let corridor = stop.branchHandoffCorridor, corridor.isReadyForAutomaticHandoff,
              let minimum = corridor.minimumAheadM,
              corridor.matchesPin(lat: stop.place.latitude, lon: stop.place.longitude),
              corridor.policyMaximumM != nil else {
            return "조기 전환 미검증 · 수동 전환"
        }
        if let held = branchHandoffHeldKey, held == currentHandoffKey {
            return "자동 전환 보류 · 핀 잔류 가능"
        }
        if let fix = lastPhoneLocation,
           Date().timeIntervalSince(fix.timestamp) >= -0.5,
           Date().timeIntervalSince(fix.timestamp) <= 3 {
            let meters = fix.distance(from: CLLocation(latitude: stop.place.latitude, longitude: stop.place.longitude))
            if BranchHandoffCorridor.isDirectlyTooClose(meters, accuracyM: fix.horizontalAccuracy, minimumM: minimum) {
                return routeCurrentSent ? "자동 전환 보류 · 핀 잔류 가능" : "직선거리 부족 · 자동 전환 보류"
            }
        }
        return nil
    }

    private func switchStatusText(at index: Int) -> String {
        guard routeStops.indices.contains(index), routeAutoSwitch else { return "일괄 전송" }
        let stop = routeStops[index]
        if stop.isAutoRouteWaypoint == true {
            if stop.autoSwitchAllowed == false { return "자동 전환 비활성 · 수동 전환" }
            if index == routeIndex, let warning = activeAutoHandoffWarning { return warning }
            if let corridor = stop.branchHandoffCorridor, corridor.isReadyForAutomaticHandoff,
               let minimum = corridor.minimumAheadM, let maximum = corridor.policyMaximumM {
                return "\(Self.kmText(minimum))~\(Self.kmText(maximum)) 진입 확인 후 자동 전환"
            }
            return "조기 전환 미검증 · 수동 전환"
        }
        return "\(Self.kmText(switchMeters(at: index))) 전 자동 전환"
    }


    /// Build a confirmation from the current remaining-legs snapshot. A facility
    /// between C and D is inserted immediately before D, never before B or after D.
    func activeRestStopPrompt(place: DestinationPlace, facilityID: String, planID: String,
                              remainingInsertionIndex: Int) -> NaviPlacePrompt? {
        guard let plan = autoSwitchDetailPlan, plan.id == planID, finalETAOriginCoordinate() != nil,
              hasActiveRoute, routeAutoSwitch, !facilityID.isEmpty,
              remainingInsertionIndex >= 0,
              remainingInsertionIndex < routeStops.count - routeIndex,
              !routeRestFacilities.values.contains(facilityID), isSendable(place),
              place.latitude.isFinite, place.longitude.isFinite,
              abs(place.latitude) <= 90, abs(place.longitude) <= 180 else {
            destinationStatus = "경로 또는 휴게소 정보가 바뀌었어요. 경로 상세를 다시 확인해 주세요."
            return nil
        }
        let index = routeIndex + remainingInsertionIndex
        let previous = index > 0 ? routeStops[index - 1] : nil
        let next = routeStops[index]
        let proposal = ActiveRestStopInsertion(facilityID: facilityID, planID: planID,
            currentStopID: routeStops[routeIndex].id, previousStopID: previous?.id, nextStopID: next.id,
            remainingInsertionIndex: remainingInsertionIndex,
            previousName: remainingInsertionIndex > 0 ? previous?.place.name : nil, nextName: next.place.name)
        return NaviPlacePrompt(place: place, suggestedRole: .waypoint, currentGoal: plan.destination,
            source: .manualSearch, tripSignature: nil, activeRestInsertion: proposal)
    }

    /// A dedicated queue mutation, not the generic Navi picker: no new group,
    /// no previous-record rewrite, no logbook re-link, no BLE re-send for future stops.
    @discardableResult
    func applyActiveRestStop(_ place: DestinationPlace, proposal: ActiveRestStopInsertion) -> Bool {
        guard let plan = autoSwitchDetailPlan, hasActiveRoute, routeAutoSwitch,
              finalETAOriginCoordinate() != nil, isSendable(place), place.latitude.isFinite, place.longitude.isFinite,
              abs(place.latitude) <= 90, abs(place.longitude) <= 180,
              RouteGuideService.finalDetail.revalidatedRestInsertionIndex(facilityID: proposal.facilityID,
                  plan: plan, place: place) == proposal.remainingInsertionIndex,
              let insertionIndex = RouteDetailSupport.insertionIndex(proposal, currentPlanID: plan.id,
                  stopIDs: routeStops.map(\.id), currentIndex: routeIndex,
                  registeredFacilities: routeRestFacilities) else {
            destinationStatus = "경로가 바뀌었거나 이미 추가된 휴게소예요. 경로 상세를 다시 확인해 주세요."
            return false
        }
        let atCurrent = insertionIndex == routeIndex
        if atCurrent {
            // Changing the immediate vehicle destination needs a confirmed Park,
            // a working BLE connection, and no pending/stale current-send retry.
            guard routeCurrentSent, !isSendingDestination, service.status == .connected,
                  vin.count == 17, let sample = lastSample,
                  sample.driveStateFresh, sample.gearFresh, sample.gear == .park,
                  (sample.speedKmh.map { $0.isFinite && abs($0) <= 2 } ?? true),
                  Date().timeIntervalSince(sample.date) >= 0,
                  Date().timeIntervalSince(sample.date) <= 5 else {
                destinationStatus = "현재 경유지보다 앞선 휴게소는 차량이 연결된 정차 상태(P)에서만 추가할 수 있어요."
                return false
            }
        }
        // Same manually entered facility/coordinate should not be duplicated;
        // opposite-direction facilities are not merged solely by coordinates.
        let pickedName = PlaceNameNormalizer.normalized(place.name)
        if routeStops.contains(where: { candidate in
            !pickedName.isEmpty && PlaceNameNormalizer.normalized(candidate.place.name) == pickedName &&
            CLLocation(latitude: candidate.place.latitude, longitude: candidate.place.longitude)
                .distance(from: CLLocation(latitude: place.latitude, longitude: place.longitude)) <= 75
        }) {
            destinationStatus = "이미 경로에 포함된 휴게소예요."
            return false
        }
        let inserted = StopDraft(place: place, isBusiness: false)
        routeAutoSwitchMetersPerStop = RouteDetailSupport.insertingSwitchDistance(
            in: routeAutoSwitchMetersPerStop, stopCount: routeStops.count,
            at: insertionIndex, defaultM: routeAutoSwitchMeters)
        routeStops.insert(inserted, at: insertionIndex)
        routeRestFacilities[inserted.id] = proposal.facilityID
        routePlanRevision += 1
        // The original preview is no longer the same selected route.
        selectedRouteAdherence = nil
        selectedRouteAdherenceAt = nil
        if atCurrent {
            routeGeneration += 1
            routeCurrentSent = false
            restParkingCandidate = nil
            lastRouteSendAttemptAt = nil
            resetRouteRetryState()
        }
        saveRouteState()
        updateActiveRouteText()
        syncPiPRouteActive()
        refreshFinalDestinationETAIfNeeded()
        destinationStatus = "휴게소를 경로 순서에 맞춰 추가했어요."
        appendLog("진단: 휴게소 경유지 추가 · 정차지 \(routeStops.count)개 · 현재 안내 변경=\(atCurrent)")
        // Future insertions leave the current destination and retry state untouched.
        if atCurrent { sendCurrentStop() }
        return true
    }

    func sendNextStop(manual: Bool = true) {
        // 전송 중에 자동 전환과 버튼이 겹쳐 두 번 보내면 routeIndex가 건너뛰어
        // 엉뚱한 목적지가 나가므로, 보내는 중이면 무시한다.
        guard hasActiveRoute, !isSendingDestination else { return }
        if manual {
            routeUserRequestedAt = Date()
            routeWasRestored = false
            restoredPendingUnsent = false
        } else if !routeQueueAutomationAllowed { return }
        appendLog("진단: 다음 경유지 전환 · 방식=\(manual ? "수동" : "자동") · \(routeIndex + 1)/\(routeStops.count) → \(routeIndex + 2)/\(routeStops.count)")
        routeIndex += 1
        branchHandoffHeldKey = nil
        branchHandoffReason = "대기"
        lastAutoSwitchDiagLogAt = nil
        restParkingCandidate = nil
        restoredPendingUnsent = false
        resetRouteRetryState()
        refreshRouteActivity()
        if isBatchRoute {
            // 일괄 전송 모드: 차에는 이미 경유지+최종 목적지가 모두 들어가 있다.
            // BLE 재전송 없이 앱 안내와 상태만 다음 정차지로 바로 넘긴다.
            routeCurrentSent = true
            saveRouteState()
            recordSend(stop: routeStops[routeIndex], index: routeIndex, total: routeStops.count)
            updateActiveRouteText()
            syncPiPRouteActive()
            destinationStatus = "\(routeStops[routeIndex].place.name) 안내로 전환했어요 (차량 경로는 그대로)"
            service.onLog?("일괄 전송 모드: 버튼으로 앱 안내만 \(routeIndex + 1)/\(routeStops.count) \(routeStops[routeIndex].place.name)(으)로 전환")
            return
        }
        // A previous destination's timeout must not fire during the next send.
        routeGeneration += 1
        routeCurrentSent = false
        saveRouteState()
        syncPiPRouteActive()
        sendCurrentStop()
    }

    /// 도착 확정·안내 종료 때 저장된 경유 경로까지 지운다.
    /// 메모리 상태만 접으면 앱 재실행 때 restoreRouteState가 옛 경유지를 되살린다.
    func clearPersistedRouteState(reason: String) {
        cancelNaviPickedVehicleTransfer()
        let hadRoute = !routeStops.isEmpty
            || UserDefaults.standard.data(forKey: Self.routeStateKey) != nil
        routeGeneration += 1
        routeStops = []
        routeIndex = 0
        routeCurrentSent = false
        routePriority = "RECOMMEND"
        routeStartedAt = nil
        routeStartOdometerKm = nil
        routeTrackedKm = 0
        routeLastPosition = nil
        lastRouteSendAttemptAt = nil
        resetRouteRetryState()
        activeRouteText = ""
        saveRouteState()
        syncPiPRouteActive()
        if hadRoute {
            appendLog("진단: 저장된 경유 경로 삭제 · \(reason)")
        }
    }

    func cancelRoute() {
        cancelNaviPickedVehicleTransfer()
        routeGeneration += 1
        if isSendingDestination { isSendingDestination = false }
        routeStops = []
        routeIndex = 0
        routeCurrentSent = false
        routePriority = "RECOMMEND"
        routeStartedAt = nil
        routeStartOdometerKm = nil
        routeTrackedKm = 0
        routeLastPosition = nil
        resetRouteRetryState()
        saveRouteState()
        if !activeRouteText.isEmpty { activeRouteText = "" }
        syncPiPRouteActive()
        if destinationStatus != "경로를 취소했어요" { destinationStatus = "경로를 취소했어요" }
    }

    /// Real visits can legitimately trigger the arrival latch while parked.
    /// Resume the same group's display only after the following destination is sent.
    private func resumeGuidanceAfterRestSend() {
        let defaults = UserDefaults.standard
        let group = routeGroupId.uuidString
        guard defaults.string(forKey: "guidanceEndedGroupId") != group else { return }
        for key in ["guidanceArrivedGroupId", "guidanceHeldGroupId"] where defaults.string(forKey: key) == group {
            defaults.set("", forKey: key)
        }
        defaults.set(0.0, forKey: "guidanceParkedAt")
    }

    private func sendCurrentStop() {
        guard routeIndex < routeStops.count else { return }
        let stop = routeStops[routeIndex]
        let index = routeIndex
        guard vin.count == 17 else {
            lastRouteSendAttemptAt = Date()
            destinationStatus = "VIN은 17자리여야 합니다"; return
        }
        guard isSendable(stop.place) else {
            // 이름·주소·좌표가 빈 목적지를 보내면 차가 주소 검색을 다시 해
            // A·B·C·D 후보 목록을 띄우므로 여기서 막는다.
            lastRouteSendAttemptAt = Date()
            destinationStatus = "\(stop.place.name) 주소·좌표가 비어 있어 전송하지 않았어요"
            service.onLog?("목적지 전송 건너뜀: 주소·좌표 비어 있음 · \(stop.place.name) · \(stop.place.address)")
            return
        }
        service.saveVIN(vin)
        lastRouteSendAttemptAt = Date()
        let generation = routeGeneration
        isSendingDestination = true
        destinationStatus = "\(stop.place.name) 전송 중..."
        updateActiveRouteText()
        Task {
            defer {
                // 성공·실패·세대 변경 어느 경로로 끝나도(시간 초과로 정리될 때도) 이 세대의
                // '전송 중' 표시는 여기서 반드시 끈다(0.7.179).
                if generation == routeGeneration {
                    isSendingDestination = false
                    updateActiveRouteText()
                    self.syncPiPRouteActive()
                }
            }
            do {
                try await service.sendDestination(vin: vin, place: stop.place)
                // 그 사이 새 목적지를 보냈으면 옛 전송 완료가 새 상태를 덮지 않는다.
                guard generation == routeGeneration, routeStops.indices.contains(index),
                      routeIndex == index, routeStops[index].id == stop.id else { return }
                let confirmedTotal = routeStops.count
                // 목적지 탭에서 전송에 성공하면 주행 탭으로 자동 전환(0.7.137).
                if selectedTab == 1 { selectedTab = 0 }
                routeCurrentSent = true
                saveRouteState()
                recordSend(stop: stop, index: index, total: confirmedTotal)
                if routeRestFacilities[stop.id] != nil ||
                    (index > 0 && (routeRestFacilities[routeStops[index - 1].id] != nil
                        || routeStops[index - 1].isAutoRouteWaypoint == true)) {
                    resumeGuidanceAfterRestSend()
                }
                #if canImport(ActivityKit)
                LiveActivityManager.shared.start(destination: stop.place.name,
                                                 sample: lastSample, reason: "목적지 전송")
                #endif
                self.syncPiPRouteActive()
                PiPManager.shared.prepareIfEnabled()
                if index < confirmedTotal - 1 {
                    destinationStatus = routeRestFacilities[stop.id] != nil
                        ? "\(stop.place.name) 전송 완료. 실제 정차 확인 후 다음 목적지로 전환해요"
                        : (routeAutoSwitch
                            ? "\(stop.place.name) 전송 완료 · \(switchStatusText(at: index))"
                            : "\(stop.place.name) 전송 완료.")
                } else {
                    destinationStatus = "\(stop.place.name) 전송 완료"
                    routeStops = []
                    routeIndex = 0
                    routeCurrentSent = false
                    saveRouteState()
                    activeRouteText = ""
                }
            } catch {
                guard generation == routeGeneration else { return }
                // 실패해도 경로는 버리지 않는다. 다만 자동 재시도는 차량이 연결돼 있을
                // 때만, 실패 후 20초 간격으로 최대 2회까지만 한다(0.7.180).
                let suspended = registerRouteSendFailure(generation: generation, name: stop.place.name)
                if suspended {
                    destinationStatus = "\(stop.place.name) 전송 실패 — 자동 재시도를 멈췄어요. 차량 연결을 확인한 뒤 다시 보내 주세요"
                    service.onLog?("목적지 BLE 전송 실패: \(error.localizedDescription) · \(stop.place.name)")
                } else {
                    destinationStatus = "전송 실패(자동 재시도 예정): \(error.localizedDescription)"
                    service.onLog?("목적지 BLE 전송 실패: \(error.localizedDescription) · 20초 후 재시도")
                }
            }
        }
        scheduleDestinationSendTimeout(generation: generation, name: stop.place.name)
    }

    /// 경유지 자동 전환이 꺼져 있을 때 routeStops 전체(경유지 + 최종 목적지)를
    /// field 90 `waypoints` 한 문자열로 묶어 차에 한 번에 보낸다(0.7.111).
    /// 첫 정차지의 전송 기록만 남기고, 앱 안내는 기존처럼 그룹의 stopIndex로
    /// 현재 정차지를 따라간다. 도착하면 checkAutoSwitch가 앱 안내만 다음 정차지로 넘긴다.
    private func sendBatchStops() {
        guard !routeStops.isEmpty else { return }
        let stops = routeStops
        let total = stops.count
        guard vin.count == 17 else {
            lastRouteSendAttemptAt = Date()
            destinationStatus = "VIN은 17자리여야 합니다"; return
        }
        if let invalid = stops.first(where: { !isSendable($0.place) }) {
            lastRouteSendAttemptAt = Date()
            destinationStatus = "\(invalid.place.name) 주소·좌표가 비어 있어 전송하지 않았어요"
            service.onLog?("목적지 일괄 전송 건너뜀: 주소·좌표 비어 있음 · \(invalid.place.name) · \(invalid.place.address)")
            return
        }
        service.saveVIN(vin)
        lastRouteSendAttemptAt = Date()
        let generation = routeGeneration
        isSendingDestination = true
        destinationStatus = "경유지 \(total - 1)곳+최종 목적지 일괄 전송 중..."
        updateActiveRouteText()
        Task {
            defer {
                // 성공·실패·세대 변경 어느 경로로 끝나도(시간 초과로 정리될 때도) 이 세대의
                // '전송 중' 표시는 여기서 반드시 끈다(0.7.179).
                if generation == routeGeneration {
                    isSendingDestination = false
                    updateActiveRouteText()
                    self.syncPiPRouteActive()
                }
            }
            do {
                try await service.sendDestinations(vin: vin, places: stops.map(\.place))
                guard generation == routeGeneration else { return }
                // 목적지 탭에서 일괄 전송에 성공하면 주행 탭으로 자동 전환(0.7.137).
                if selectedTab == 1 { selectedTab = 0 }
                routeCurrentSent = true
                saveRouteState()
                recordSend(stop: stops[0], index: 0, total: total)
                #if canImport(ActivityKit)
                LiveActivityManager.shared.start(destination: stops[0].place.name,
                                                 sample: lastSample, reason: "목적지 일괄 전송")
                #endif
                self.syncPiPRouteActive()
                PiPManager.shared.prepareIfEnabled()
                destinationStatus = "경유지 \(total - 1)곳과 최종 목적지를 한 번에 전송했어요. \(stops[0].place.name) 도착하면 다음 목적지 안내로 자동 전환돼요"
            } catch {
                guard generation == routeGeneration else { return }
                let suspended = registerRouteSendFailure(generation: generation, name: stops[0].place.name)
                if suspended {
                    destinationStatus = "\(stops[0].place.name) 전송 실패 — 자동 재시도를 멈췄어요. 차량 연결을 확인한 뒤 다시 보내 주세요"
                    service.onLog?("목적지 BLE 일괄 전송 실패: \(error.localizedDescription) · \(stops[0].place.name)")
                } else {
                    destinationStatus = "전송 실패(자동 재시도 예정): \(error.localizedDescription)"
                    service.onLog?("목적지 BLE 일괄 전송 실패: \(error.localizedDescription) · 20초 후 재시도")
                }
            }
        }
        scheduleDestinationSendTimeout(generation: generation, name: stops[0].place.name)
    }

    private func updateActiveRouteText() {
        guard hasActiveRoute else {
            if !activeRouteText.isEmpty { activeRouteText = "" }
            return
        }
        let current = routeStops[routeIndex]
        let next = routeStops[routeIndex + 1]
        var text = "현재: \(current.place.name) → 다음: \(next.place.name)"
        if let location = locationManager.lastLocation {
            let meters = location.distance(from: CLLocation(
                latitude: current.place.latitude, longitude: current.place.longitude))
            text += String(format: " · 경유지까지 %.1fkm", meters / 1000)
        }
        if routeRestFacilities[current.id] != nil {
            text += " · 휴게소 정차 확인 후 자동 전환"
        } else {
            text += routeAutoSwitch ? " · " + switchStatusText(at: routeIndex) : " · 일괄 전송(도착 시 자동 전환)"
        }
        if activeRouteText != text { activeRouteText = text }
    }

    /// 현재 경유지 설정 거리(routeAutoSwitchMeters) 이내면 다음 목적지를 자동 전송한다.
    /// 폰 GPS 콜백·BLE 샘플·1초 타이머 세 경로에서 모두 호출돼,
    /// 어느 한쪽이 멈춰도(BLE 공백, 백그라운드 위치 정지) 판정이 이어진다.
    /// 일괄 전송 모드(자동 전환 꺼짐)에서는 BLE 재전송 없이 앱 안내만 다음 정차지로 넘긴다.
    private func checkAutoSwitch(location: CLLocation, source: String) {
        guard hasActiveRoute, routeQueueAutomationAllowed else {
            branchHandoffTracker.invalidate()
            return
        }
        let current = routeStops[routeIndex]
        if routeAutoSwitch, current.isAutoRouteWaypoint == true {
            let now = Date()
            if service.status != .connected || (lastSample.map({
                !$0.gearFresh || !$0.driveStateFresh || $0.gear != .drive ||
                !(0...5.0).contains(now.timeIntervalSince($0.date)) ||
                !($0.speedKmh.map { $0.isFinite && $0 >= 5 } ?? false) ||
                !($0.routeDestination.map { exactCurrentVehicleTargetMatches($0) } ?? false)
            }) ?? true) {
                branchHandoffTracker.invalidate()
            }
        }
        let meters = location.distance(from: CLLocation(
            latitude: current.place.latitude, longitude: current.place.longitude))
        updateActiveRouteText()
        if source == "폰GPS", routeCurrentSent, let adherence = selectedRouteAdherence,
           let sample = lastSample, sample.gear == .drive, sample.gearFresh, sample.driveStateFresh,
           (sample.speedKmh ?? 0) >= 5, (0...5).contains(Date().timeIntervalSince(sample.date)),
           (-0.5...3).contains(Date().timeIntervalSince(location.timestamp)),
           selectedRouteAdherenceAt.map({ Date().timeIntervalSince($0) >= 30 }) ?? true {
            selectedRouteAdherenceAt = Date()
            appendLog("진단: 핀 사이 경로 관찰 · 단계 \(routeIndex + 1)/\(routeStops.count) · \(adherence.observation(lat: location.coordinate.latitude, lon: location.coordinate.longitude, accuracy: location.horizontalAccuracy))")
        }
        // 자동 핀은 설정된 조기 창(최대 5km)부터 상태를 남기되 과도한 로그는 금지.
        let logRange = current.isAutoRouteWaypoint == true && routeAutoSwitch
            ? max(3_000, current.branchHandoffCorridor?.policyMaximumM ?? 5_000) : 3_000
        if meters <= logRange,
           lastAutoSwitchDiagLogAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
            lastAutoSwitchDiagLogAt = Date()
            let autoPin = routeAutoSwitch && current.isAutoRouteWaypoint == true
            let early = current.branchHandoffCorridor?.isReadyForAutomaticHandoff == true ? "진입 확인 우선" : "없음"
            let minimum = current.branchHandoffCorridor?.minimumAheadM
            let criterion = autoPin ? (minimum.map { "최소거리=\(Self.kmText($0))" } ?? "자동 미검증") : "근접기준=\(Self.kmText(currentSwitchMeters))"
            appendLog("진단: 경유 자동전환 판정 · 경유지까지 \(Int(meters))m · 출처=\(source) · 자동=\(routeAutoSwitch) · 전송중=\(isSendingDestination) · 현재전송됨=\(routeCurrentSent) · 정확도=\(Int(location.horizontalAccuracy))m · \(criterion) · 조기=\(early) · 판정=\(autoPin ? branchHandoffReason : "일반")")
        }
        guard routeCurrentSent, !isSendingDestination else {
            branchHandoffTracker.invalidate()
            return
        }
        if routeAutoSwitch, routeRestFacilities[current.id] != nil {
            // No radius-based early handoff while passing a rest area on the mainline.
            let now = Date()
            guard BLELocationFix.usable(age: now.timeIntervalSince(location.timestamp),
                                        accuracy: location.horizontalAccuracy, maxAge: 5),
                  let sample = lastSample,
                  RouteDetailSupport.restVisitEvidence(distanceM: meters, accuracyM: location.horizontalAccuracy,
                    parked: sample.gear == .park && sample.gearFresh && sample.driveStateFresh,
                    speedKmh: sample.speedKmh, sampleAge: now.timeIntervalSince(sample.date)) else {
                restParkingCandidate = nil
                return
            }
            if restParkingCandidate?.stopID != current.id {
                restParkingCandidate = (current.id, now)
                return
            }
            guard let candidate = restParkingCandidate, now.timeIntervalSince(candidate.since) >= 5 else { return }
            service.onLog?("휴게소 정차 확인 · 다음 목적지 자동 전송")
            sendNextStop(manual: false)
            return
        }
        // 정확도가 너무 낮으면 엉뚱한 위치로 조기 전환할 수 있어 건너뛴다.
        guard BLELocationFix.usable(age: Date().timeIntervalSince(location.timestamp), accuracy: location.horizontalAccuracy, maxAge: 5) else {
            if current.isAutoRouteWaypoint == true, source == "폰GPS" || source == "타이머" {
                branchHandoffTracker.invalidate()
                branchHandoffReason = "폰 GPS 오래됨/부정확 · 초기화"
            }
            return
        }
        if !routeAutoSwitch {
            // 일괄 전송 모드: 현재 정차지 150m 이내 진입 시 차량에 다시 보내지 않고
            // 앱 routeIndex만 다음 정차지로 넘겨 TBT·단속 안내·상태 표시를 차량 내비와 맞춘다.
            if meters <= Self.batchWaypointArrivalMeters {
                advanceBatchStop(meters: meters, source: source)
            }
            return
        }
        let threshold = currentSwitchMeters
        if current.isAutoRouteWaypoint == true {
            if confirmEarlyBranchHandoff(current: current, location: location, source: source, meters: meters) {
                service.onLog?("분기 진입·진행 방향 확인 (\(Int(meters))m 전), 다음 목적지 자동 전송")
                sendNextStop(manual: false)
            }
            updateActiveRouteText()
            return
        }
        if meters <= threshold {
            service.onLog?("경유지 \(Self.kmText(threshold)) 이내 (\(Int(meters))m · \(source)), 다음 목적지 자동 전송")
            sendNextStop(manual: false)
        }
    }

    /// Early evidence comes from distinct raw phone fixes only. The timer's
    /// repeated last fix keeps its original timestamp, and rebuilt BLE fixes
    /// lack independent course/provenance, so neither can double-count it.
    private func confirmEarlyBranchHandoff(current: StopDraft, location: CLLocation,
                                           source: String, meters: Double) -> Bool {
        // The BLE sample label "폰 GPS" is reconstructed from cached coordinates.
        // Only the original callback ("폰GPS") and ticker can count as evidence.
        guard source == "폰GPS" || source == "타이머", let key = currentHandoffKey else { return false }
        if branchHandoffKey != key {
            branchHandoffKey = key
            branchHandoffReason = "대기"
            branchHandoffTracker.reset()
        }
        let now = Date()
        var roadEvidence: (matched: Bool, receiptOffset: Double?, receiptAge: Double?, distance: Double?)?
        defer {
            let maximum = current.branchHandoffCorridor?.policyMaximumM ?? 5_000
            if meters.isFinite, meters <= maximum,
               handoffDiagAt.map({ now.timeIntervalSince($0) >= (handoffDiagReason == branchHandoffReason ? 30 : 3) }) ?? true {
                handoffDiagAt = now
                handoffDiagReason = branchHandoffReason
                func number(_ value: Double?) -> String {
                    guard let value, value.isFinite else { return "-" }
                    return String(format: "%.1f", value)
                }
                appendLog("진단: 자동 핀 증거 · 출처=\(source) · GPS나이=\(number(now.timeIntervalSince(location.timestamp)))초 · SDK수신나이=\(number(roadEvidence?.receiptAge))초 · SDK수신-GPS시각=\(number(roadEvidence?.receiptOffset))초 · SDK거리=\(number(roadEvidence?.distance))m · 판정=\(branchHandoffReason)")
            }
        }
        // 0.8.59: via로만 승인돼 네이버 단독 destination 교차검증을 통과하지 못한 핀은
        // 자동 전환(단일 destination 전송)을 쓰지 않는다(수동 유지).
        guard current.autoSwitchAllowed != false else {
            branchHandoffReason = "자동 전환 비활성 · 수동 전환"
            branchHandoffTracker.invalidate(fixTimestamp: location.timestamp, now: now)
            return false
        }
        guard let corridor = current.branchHandoffCorridor, corridor.isReadyForAutomaticHandoff,
              let minimum = corridor.minimumAheadM, let maximum = corridor.policyMaximumM,
              corridor.matchesPin(lat: current.place.latitude, lon: current.place.longitude) else {
            branchHandoffReason = "조기 구간 미검증 · 수동 전환"
            branchHandoffTracker.invalidate(fixTimestamp: location.timestamp, now: now)
            return false
        }
        guard meters.isFinite, location.horizontalAccuracy > 0, location.horizontalAccuracy <= 15,
              now.timeIntervalSince(location.timestamp) >= -0.5, now.timeIntervalSince(location.timestamp) <= 3 else {
            branchHandoffReason = "신선한 폰 GPS 확인 대기"
            branchHandoffTracker.invalidate(fixTimestamp: location.timestamp, now: now)
            return false
        }
        // Do not latch on direct distance alone: a winding approach may
        // initially pass near the pin and later enter its verified window.
        // The strict distance gate still prohibits a late automatic send.
        guard branchHandoffHeldKey != key else {
            branchHandoffTracker.invalidate(fixTimestamp: location.timestamp, now: now)
            return false
        }
        guard BranchHandoffCorridor.distanceAllowsHandoff(meters, accuracyM: location.horizontalAccuracy,
                                                            minimumM: minimum, maximumM: maximum) else {
            branchHandoffReason = BranchHandoffCorridor.isDirectlyTooClose(meters, accuracyM: location.horizontalAccuracy, minimumM: minimum) ? "직선거리 부족 · 핀 잔류 가능 · 정차 후 수동 전환" : "자동 거리 범위 밖"
            branchHandoffTracker.invalidate(fixTimestamp: location.timestamp, now: now)
            return false
        }
        guard routeCurrentSent, !isSendingDestination, service.status == .connected,
              let sample = lastSample, sample.driveStateFresh, sample.gearFresh, sample.gear == .drive,
              let speed = sample.speedKmh, speed.isFinite, speed >= 5,
              now.timeIntervalSince(sample.date) >= 0, now.timeIntervalSince(sample.date) <= 5 else {
            branchHandoffReason = "신선한 차량 주행 정보 대기 · 초기화"
            branchHandoffTracker.invalidate(fixTimestamp: location.timestamp, now: now)
            return false
        }
        guard let target = sample.routeDestination, exactCurrentVehicleTargetMatches(target),
              lastRouteSendAttemptAt.map({ sample.date >= $0 && location.timestamp >= $0 }) ?? true else {
            branchHandoffReason = "현재 차량 목적지 확인 대기 · 초기화"
            branchHandoffTracker.invalidate(fixTimestamp: location.timestamp, now: now)
            return false
        }
        let lat = location.coordinate.latitude, lon = location.coordinate.longitude
        let course: Double? = location.course >= 0 && location.course < 360
            && location.courseAccuracy >= 0 && location.courseAccuracy <= 30 ? location.course : nil
        roadEvidence = corridor.requiredRoadName.map {
            KakaoSafetyService.shared.handoffRoadEvidence($0, lat: lat, lon: lon, gpsTimestamp: location.timestamp, now: now)
        }
        let fix = BranchHandoffCorridor.Fix(lat: lat, lon: lon, accuracyM: location.horizontalAccuracy,
                                          timestamp: location.timestamp, course: course)
        // Do not reset on an SDK mismatch before Tracker's duplicate guard.
        // Fresh checks still require the exact named road + 25m corroboration.
        let confirmed = branchHandoffTracker.observe(fix, corridor: corridor, now: now,
                                                        maximumAheadM: maximum, roadMatches: roadEvidence?.matched ?? true)
        branchHandoffReason = branchHandoffTracker.decision
        return confirmed
    }

    /// 일괄 전송 모드에서 경유지 도착 시 차량 BLE 재전송 없이 앱 안내만 다음 정차지로 넘긴다.
    private func advanceBatchStop(meters: Double, source: String) {
        guard hasActiveRoute, !routeAutoSwitch else { return }
        let completed = routeStops[routeIndex]
        routeIndex += 1
        routeCurrentSent = true
        resetRouteRetryState()
        saveRouteState()
        let stop = routeStops[routeIndex]
        let index = routeIndex
        let total = routeStops.count
        service.onLog?("경유지 도착(\(Int(meters))m · \(source)) — 차량 재전송 없이 앱 안내를 \(index + 1)/\(total) \(stop.place.name)(으)로 전환 (\(completed.place.name) 경유)")
        recordSend(stop: stop, index: index, total: total)
        updateActiveRouteText()
        syncPiPRouteActive()
    }

    /// 자동 전환 거리를 화면·로그 문구에 쓰이는 짧은 문자열로 만든다(2km·3.5km).
    static func kmText(_ meters: Double) -> String {
        if meters >= 0, meters < 1000 { return "\(Int(meters.rounded(.down)))m" }
        let km = meters / 1000
        if abs(km - km.rounded()) < 0.01 { return "\(Int(km.rounded()))km" }
        return String(format: "%.1fkm", km)
    }

    /// 목적지 BLE 전송 응답을 기다리는 최대 시간(초). 차량 연결이 끊긴 채 응답이 오지 않아도
    /// isSendingDestination이 잠긴 채 남지 않도록 이 시간 뒤 시간 초과로 정리한다(0.7.179).
    private static let destinationSendTimeoutSeconds: TimeInterval = 25

    /// 전송 응답이 제한 시간 안에 끝나지 않으면 '전송 중' 표시를 내리고 실패로 정리한다(0.7.179).
    /// 늦게 끝날 수 있는 원래 전송 Task의 결과는 세대(routeGeneration)를 올려 무시한다.
    private func scheduleDestinationSendTimeout(generation: Int, name: String) {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.destinationSendTimeoutSeconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            guard self.routeGeneration == generation, self.isSendingDestination else { return }
            self.service.onLog?("목적지 BLE 전송 시간 초과(\(Int(Self.destinationSendTimeoutSeconds))초) · 응답 없음 · \(name)")
            // 워치독 발동도 실패 1회로 집계해, 시간 초과 → 즉시 재시도 무한 루프를 막는다(0.7.180).
            let suspended = self.registerRouteSendFailure(generation: generation, name: name)
            self.routeGeneration += 1
            self.isSendingDestination = false
            self.destinationStatus = suspended
                ? "\(name) 전송 실패 — 자동 재시도를 멈췄어요. 차량 연결을 확인한 뒤 다시 보내 주세요"
                : "전송 실패(차량 응답 시간 초과): 차량 연결을 확인하세요"
            self.updateActiveRouteText()
            self.syncPiPRouteActive()
        }
    }

    /// 새 정차지·새 경로를 보낼 때 자동 재시도 횟수와 중단 상태를 초기화한다(0.7.180).
    private func resetRouteRetryState() {
        routeRetryKey = currentRouteRetryKey
        routeAutoRetryCount = 0
        routeAutoRetrySuspended = false
        lastRouteSendFailureAt = nil
        routeRetryBlockedLogKey = nil
    }

    /// 전송 실패·시간 초과를 한 번만 집계한다. 같은 정차지를 최대 2회까지 자동
    /// 재시도한 뒤에도 실패하면 자동 재시도를 멈추고 대기 상태만 남긴다(0.7.180).
    /// - Returns: 자동 재시도를 멈췄으면 true.
    @discardableResult
    private func registerRouteSendFailure(generation: Int, name: String) -> Bool {
        guard generation == routeGeneration else { return routeAutoRetrySuspended }
        lastRouteSendAttemptAt = Date()
        lastRouteSendFailureAt = Date()
        routeCurrentSent = false
        saveRouteState()
        guard routeAutoRetryCount >= Self.maxDestinationAutoRetries else { return false }
        let alreadySuspended = routeAutoRetrySuspended
        routeAutoRetrySuspended = true
        if !alreadySuspended {
            service.onLog?("진단: 미전송 정차지 자동 재시도 중단(\(Self.maxDestinationAutoRetries)회 실패) · \(name)")
        }
        return true
    }

    /// 현재 정차지 전송이 실패한 상태면 자동으로 다시 보낸다(0.7.180).
    /// - 차량이 BLE로 연결(.connected)돼 있을 때만 시도한다. 연결이 끊겨 있으면
    ///   25초 타임아웃을 반복하지 않고 연결이 돌아올 때까지 보류한다.
    /// - 같은 정차지는 최대 2회까지만 자동 재시도하고, 실패 후에는 20초 이상 기다린다.
    private func retryUnsentRouteStopIfNeeded() {
        guard routeQueueAutomationAllowed, !restoredPendingUnsent,
              !routeStops.isEmpty, routeIndex < routeStops.count,
              !routeCurrentSent, !isSendingDestination else { return }
        let key = currentRouteRetryKey
        if routeRetryKey != key {
            routeRetryKey = key
            routeAutoRetryCount = 0
            routeAutoRetrySuspended = false
            lastRouteSendFailureAt = nil
            routeRetryBlockedLogKey = nil
        }
        guard !routeAutoRetrySuspended else { return }
        let name = routeStops[routeIndex].place.name
        guard service.status == .connected else {
            if routeRetryBlockedLogKey != key {
                routeRetryBlockedLogKey = key
                appendLog("진단: 미전송 정차지 자동 재시도 보류 · 차량 미연결 · \(name)")
            }
            return
        }
        guard routeAutoRetryCount < Self.maxDestinationAutoRetries else {
            routeAutoRetrySuspended = true
            service.onLog?("진단: 미전송 정차지 자동 재시도 중단(\(Self.maxDestinationAutoRetries)회 실패) · \(name)")
            return
        }
        if let failedAt = lastRouteSendFailureAt,
           Date().timeIntervalSince(failedAt) < Self.destinationRetryCooldownSeconds { return }
        if let last = lastRouteSendAttemptAt,
           Date().timeIntervalSince(last) < Self.destinationRetryCooldownSeconds { return }
        routeAutoRetryCount += 1
        appendLog("진단: 미전송 정차지 재시도 · \(routeIndex + 1)/\(routeStops.count) \(name)\(isBatchRoute ? " (일괄)" : "") · \(routeAutoRetryCount)/\(Self.maxDestinationAutoRetries)")
        if isBatchRoute {
            sendBatchStops()
        } else {
            sendCurrentStop()
        }
    }

    private func recordSend(stop: StopDraft, index: Int, total: Int) {
        let record = SendRecord(
            groupId: routeGroupId,
            sentAt: Date(),
            stopIndex: index,
            stopCount: total,
            isWaypoint: index < total - 1,
            autoSwitch: routeAutoSwitch,
            purpose: routePurpose,
            kind: stop.kind,
            placeName: stop.place.name,
            roadAddress: stop.place.roadAddress,
            lotAddress: stop.place.lotAddress,
            latitude: stop.place.latitude,
            longitude: stop.place.longitude,
            isClient: stop.effectiveIsClient,
            clientName: stop.effectiveClientName,
            isAutoRouteWaypoint: stop.isAutoRouteWaypoint
        )
        sendRecords.append(record)
        sessionSentGroupIds.insert(routeGroupId)
        Self.saveSendRecords(sendRecords)
    }

    var sendRecordsDescending: [SendRecord] {
        if let cached = cachedSendRecordsDescending { return cached }
        let sorted = sendRecords.sorted { $0.sentAt > $1.sentAt }
        cachedSendRecordsDescending = sorted
        return sorted
    }

    /// 가장 최근 전송 기록. 샘플마다 호출되므로 전체 정렬 없이 max 탐색 결과를 캐시한다(0.8.8).
    var latestSendRecord: SendRecord? {
        if let cached = cachedLatestSendRecord { return cached }
        let latest = sendRecords.max { $0.sentAt < $1.sentAt }
        cachedLatestSendRecord = latest
        return latest
    }

    /// 차에서 직접 지정한 목적지를 자동 수신해 안내용 전송 기록으로 등록한다(0.8.9).
    /// - 사용자가 직접 보낸 기록처럼 최근 전송 목록·차계부 자동 연결에 섞이지 않게 `isCarAuto = true`로 남긴다.
    /// - 이전에 자동 수신한 기록은 지워 목록이 불어나지 않게 한다.
    /// - 이번 실행에서 사용자가 보낸 목록(sessionSentGroupIds)에는 넣지 않는다.
    @discardableResult
    func adoptCarDestination(name: String, place: DestinationPlace, kind: StopKind) -> SendRecord {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let record = SendRecord(
            groupId: UUID(),
            sentAt: Date(),
            stopIndex: 0,
            stopCount: 1,
            isWaypoint: false,
            autoSwitch: false,
            purpose: .personal,
            kind: kind,
            placeName: trimmed.isEmpty ? place.name : trimmed,
            roadAddress: place.roadAddress,
            lotAddress: place.lotAddress,
            latitude: place.latitude,
            longitude: place.longitude,
            isClient: false,
            clientName: "",
            isCarAuto: true
        )
        sendRecords.removeAll { $0.isCarAuto == true }
        sendRecords.append(record)
        Self.saveSendRecords(sendRecords)
        return record
    }

    /// 차가 알려 준 목적지 이름과 앱에 저장된 즐겨찾기(집·회사·출퇴근 프리셋·최근 보낸 장소)를 대조한다(0.8.9).
    /// 일치하면 카카오 검색보다 먼저 그 좌표를 그대로 쓴다.
    func savedPlaceForCarDestination(raw: String) -> (place: DestinationPlace, kind: StopKind, matched: String)? {
        let key = PlaceNameNormalizer.normalized(raw)
        guard !key.isEmpty else { return nil }
        func nameMatches(_ name: String) -> Bool {
            let k = PlaceNameNormalizer.normalized(name)
            guard !k.isEmpty else { return false }
            if k == key { return true }
            guard min(k.count, key.count) >= 2 else { return false }
            return k.contains(key) || key.contains(k)
        }
        // 1) 집·회사 (별칭 '집'·'회사'·'사무실' 포함)
        if let home = homePlace,
           nameMatches(homeName) || key == "집" || nameMatches(homeAddress) {
            return (home, .home, "집")
        }
        if let company = companyPlace,
           nameMatches(companyName) || key == "회사" || key == "사무실" || nameMatches(companyAddress) {
            return (company, .company, "회사")
        }
        // 2) 출퇴근 경로 즐겨찾기(프리셋)의 경유지
        for defaultsKey in ["commuteRoutePresetJSON", "commuteRoutePresetHomeJSON"] {
            guard let text = UserDefaults.standard.string(forKey: defaultsKey),
                  let data = text.data(using: .utf8),
                  let preset = try? JSONDecoder().decode(CommuteRoutePreset.self, from: data) else { continue }
            for stop in preset.waypoints
            where nameMatches(stop.place.name) || nameMatches(stop.place.roadAddress) || nameMatches(stop.place.lotAddress) {
                return (stop.place, stop.kind == .place ? .place : stop.kind, "즐겨찾기 경로")
            }
        }
        // 3) 최근 보낸 장소
        for record in recentSendRecords
        where nameMatches(record.placeName) || nameMatches(record.address) {
            return (record.place, record.kind, "최근 보낸 장소")
        }
        return nil
    }

    /// 주행 중 경유지를 끼워 넣을 때 쓸 현재 최종 목적지.
    /// 목적지 하나로 가는 중이면 마지막 전송 기록(최종 목적지)을 그대로
    /// 최종 목적지로 채워, 경유지만 검색해 추가하면 바로 전송할 수 있게 한다.
    /// 이미 경유 경로가 진행 중이거나 도착·안내 종료된 목적지는 채우지 않는다.
    func currentFinalStopForWaypoint() -> (stop: StopDraft, purpose: TripPurpose)? {
        guard !hasActiveRoute,
              let record = sendRecordsDescending.first(where: { !$0.isWaypoint && $0.isCarAuto != true }),
              Date().timeIntervalSince(record.sentAt) < 12 * 3600 else { return nil }
        let defaults = UserDefaults.standard
        let arrivedGroup = defaults.string(forKey: "guidanceArrivedGroupId") ?? ""
        let endedGroup = defaults.string(forKey: "guidanceEndedGroupId") ?? ""
        guard arrivedGroup != record.groupId.uuidString,
              endedGroup != record.groupId.uuidString else { return nil }
        // 업무용 토글 복원: 거래처였던 장소와 업무 복귀(집/회사)만 켜진 상태로 채운다.
        // 단순 경유였던 장소는 꺼진 상태라 업체명이 다시 들어가지 않는다.
        let wasBusiness = record.purpose == .business
            && (record.kind != .place || record.isClient)
        let stop = StopDraft(place: record.place, kind: record.kind,
                             isClient: record.isClient && record.purpose == .business,
                             clientName: record.clientName.isEmpty
                                 ? record.placeName : record.clientName,
                             isBusiness: wasBusiness)
        return (stop, record.purpose)
    }

    // MARK: - 내비 모드(KNNaviView)에서 고른 목적지·경유지 반영 (0.7.118)

    /// 지금 앱이 안내 중인 목적지 그룹의 정차지 기록(경유지 → 최종 목적지 순).
    /// 12시간이 지난 기록이나 도착·안내 종료된 그룹은 쓰지 않는다.
    private func currentNaviRouteRecords() -> [SendRecord] {
        guard let latest = sendRecordsDescending.first,
              Date().timeIntervalSince(latest.sentAt) < 12 * 3600 else { return [] }
        let defaults = UserDefaults.standard
        let arrived = defaults.string(forKey: "guidanceArrivedGroupId") ?? ""
        let ended = defaults.string(forKey: "guidanceEndedGroupId") ?? ""
        if arrived == latest.groupId.uuidString || ended == latest.groupId.uuidString { return [] }
        return sendRecords.filter { $0.groupId == latest.groupId }
            .sorted { $0.stopIndex < $1.stopIndex }
    }

    /// 내비 모드에서 새 목적지·경유지를 고르면 지금 진행 중이던 BLE 경유 경로 자동 전송 상태를 정리한다.
    /// 새 경로는 내비 모드(KNSDK)가 기준이므로 예전 경로의 자동 전환이 뒤늦게 차로 나가지 않게 한다.
    private func clearBleRouteForNaviPick() {
        dismissNaviPickedVehicleState()
        guard !routeStops.isEmpty || isSendingDestination || !activeRouteText.isEmpty else { return }
        routeGeneration += 1
        isSendingDestination = false
        routeStops = []
        routeIndex = 0
        routeCurrentSent = false
        lastRouteSendAttemptAt = nil
        resetRouteRetryState()
        activeRouteText = ""
        saveRouteState()
    }

    /// 내비 모드(KNNaviView) 안에서 고른 장소를 앱 목적지 상태와 주행기록에 반영한다(0.7.118).
    /// - role == .waypoint: 지금 최종 목적지를 그대로 두고 경유지로 앞에 추가한다.
    /// - role == .destination: 최종 목적지를 이 장소로 바꿑다(기존 경유지는 산다).
    /// - 업무용/개인용 purpose는 전송 기록(SendRecord)에 남아 LogbookStore.autoLink가
    ///   목적지별로 주행구간에 그대로 적용한다(앱 목적지 전송과 같은 규칙).
    /// - 앱 안내용 기록을 한 번만 생성한다. 명시적인 새 목적지 확정은 UI에서 별도 차량 전송을 요청하며,
    ///   실패하더라도 내비 모드의 경로(KNTrip)와 업무 기록은 보존한다.
    /// - 반환: 내비 경로(KNTrip)를 맞출 때 쓸 최종 목적지와 경유지 목록.
    @discardableResult
    func applyNaviPickedPlace(_ place: DestinationPlace, role: NaviPlaceRole,
                              purpose: TripPurpose, kind: StopKind = .place)
    -> (goal: DestinationPlace, vias: [DestinationPlace], groupId: UUID) {
        let picked = StopDraft(place: place, kind: kind,
                               isClient: purpose == .business && kind == .place,
                               clientName: kind == .place ? place.name : "",
                               isBusiness: purpose == .business)
        let previous = currentNaviRouteRecords()
        var stops: [StopDraft] = []
        var stopPurposes: [TripPurpose] = []
        if role == .waypoint, let final = previous.last {
            // 기존 경유지 → 새 경유지 → (같은) 최종 목적지 순으로 둔다.
            for record in previous.dropLast() {
                stops.append(StopDraft(place: record.place, kind: record.kind,
                                       isClient: record.isClient && record.purpose == .business,
                                       clientName: record.clientName,
                                       isBusiness: record.purpose == .business
                                           && (record.kind != .place || record.isClient)))
            }
            stops.append(picked)
            stops.append(StopDraft(place: final.place, kind: final.kind,
                                   isClient: final.isClient && final.purpose == .business,
                                   clientName: final.clientName,
                                   isBusiness: final.purpose == .business
                                       && (final.kind != .place || final.isClient)))
            // 하나라도 업무용을 켰거나 원래 업무 경로였으면 전체가 업무용이다.
            // 끈 경유지는 업체명 없이 거리만 포함된다.
            let anyBusiness = stops.contains(where: \.businessOn)
                || previous.contains { $0.purpose == .business }
            stopPurposes = Array(repeating: anyBusiness ? .business : .personal,
                                 count: stops.count)
        } else {
            stops = [picked]
            stopPurposes = [purpose]
        }
        let groupId = UUID()
        let total = stops.count
        let now = Date()
        for (index, stop) in stops.enumerated() {
            let record = SendRecord(
                groupId: groupId,
                sentAt: now.addingTimeInterval(Double(index) * 0.001),
                stopIndex: index,
                stopCount: total,
                isWaypoint: index < total - 1,
                autoSwitch: false,
                purpose: stopPurposes[index],
                kind: stop.kind,
                placeName: stop.place.name,
                roadAddress: stop.place.roadAddress,
                lotAddress: stop.place.lotAddress,
                latitude: stop.place.latitude,
                longitude: stop.place.longitude,
                isClient: stop.effectiveIsClient,
                clientName: stop.effectiveClientName,
                naviPicked: true
            )
            sendRecords.append(record)
        }
        Self.saveSendRecords(sendRecords)
        sessionSentGroupIds.insert(groupId)
        clearBleRouteForNaviPick()
        let goal = stops[total - 1].place
        let vias = stops.dropLast().map(\.place)
        destinationStatus = role == .waypoint
            ? "내비 모드 경유지 추가: \(place.name) (\(purpose.label))"
            : "내비 모드 목적지 설정: \(place.name) (\(purpose.label))"
        appendLog("진단: 내비 모드 \(role == .waypoint ? "경유지 추가" : "목적지 설정") · \(place.name) · \(purpose.label)\(kind == .place ? "" : " · \(kind.rawValue)") · 경유지 \(vias.count)곳 · 최종 \(goal.name)")
        // 이미 기록된 구간에도 방금 고른 업무용/개인용을 바로 반영한다.
        syncLogbookFromRecorder()
        syncPiPRouteActive()
        return (goal, vias, groupId)
    }

    // Explicit manual map/search destination transfer. A camera SDK
    // reroute, waypoint insertion, or automatic retry never enters here.
    func sendNaviPickedDestinationToVehicle(_ place: DestinationPlace, groupId: UUID) {
        guard latestSendRecord?.groupId == groupId, !isSendingDestination,
              naviPickedVehicleTask == nil else { return }
        guard NaviPickedVehicleTransferPolicy.validCoordinate(latitude: place.latitude, longitude: place.longitude),
              isSendable(place), vin.count == 17 else {
            naviPickedVehicleState = .invalid
            appendLog("진단: 내비 목적지 차량 전송 보류 · 목적지/차량 미확인")
            return
        }
        // An explicitly picked point must never wake/reconnect later and
        // overwrite a newer navigation choice after the user has moved on.
        guard service.status == .connected else {
            naviPickedVehicleState = .unavailable
            appendLog("진단: 내비 목적지 차량 전송 보류 · BLE 미연결")
            return
        }
        let request = UUID()
        let sendVIN = vin
        let generation = routeGeneration
        naviPickedVehicleRequest = request
        naviPickedVehicleState = .sending
        isSendingDestination = true
        destinationStatus = NaviPickedVehicleTransferState.sending.message
        appendLog("진단: 내비 목적지 차량 전송 요청 · 사용자 확정")
        naviPickedVehicleTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.naviPickedVehicleRequest == request {
                    self.naviPickedVehicleTask = nil
                    self.naviPickedVehicleRequest = nil
                    self.isSendingDestination = false
                }
            }
            do {
                try Task.checkCancellation()
                guard generation == self.routeGeneration,
                      NaviPickedVehicleTransferPolicy.matchesRequest(request: request,
                          activeRequest: self.naviPickedVehicleRequest, group: groupId,
                          currentGroup: self.latestSendRecord?.groupId) else { return }
                try await self.service.sendDestination(vin: sendVIN, place: place, requireConnected: true)
                try Task.checkCancellation()
                guard generation == self.routeGeneration,
                      NaviPickedVehicleTransferPolicy.matchesRequest(request: request,
                          activeRequest: self.naviPickedVehicleRequest, group: groupId,
                          currentGroup: self.latestSendRecord?.groupId) else { return }
                // A transport response is not proof that the car selected
                // the identical route. Keep the one app-side record/guide.
                self.naviPickedVehicleState = .sent
                self.destinationStatus = NaviPickedVehicleTransferState.sent.message
                self.appendLog("진단: 내비 목적지 차량 전송 응답 수신")
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    guard let self, self.latestSendRecord?.groupId == groupId,
                          self.naviPickedVehicleState == .sent else { return }
                    self.dismissNaviPickedVehicleState()
                }
            } catch {
                guard generation == self.routeGeneration,
                      NaviPickedVehicleTransferPolicy.matchesRequest(request: request,
                          activeRequest: self.naviPickedVehicleRequest, group: groupId,
                          currentGroup: self.latestSendRecord?.groupId) else { return }
                self.naviPickedVehicleState = .failed
                self.destinationStatus = NaviPickedVehicleTransferState.failed.message
                self.appendLog("진단: 내비 목적지 차량 전송 미확인 · 앱 안내 유지")
            }
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.destinationSendTimeoutSeconds * 1_000_000_000))
            guard let self, generation == self.routeGeneration,
                  NaviPickedVehicleTransferPolicy.matchesRequest(request: request,
                      activeRequest: self.naviPickedVehicleRequest, group: groupId,
                      currentGroup: self.latestSendRecord?.groupId) else { return }
            self.cancelNaviPickedVehicleTransfer()
            self.naviPickedVehicleState = .failed
            self.destinationStatus = NaviPickedVehicleTransferState.failed.message
            self.appendLog("진단: 내비 목적지 차량 전송 시간 초과 · 앱 안내 유지")
        }
    }

    func dismissNaviPickedVehicleState() {
        if naviPickedVehicleState != .sending { naviPickedVehicleState = nil }
    }

    private func cancelNaviPickedVehicleTransfer() {
        if let task = naviPickedVehicleTask {
            naviPickedVehicleRequest = nil
            naviPickedVehicleTask = nil
            task.cancel()
            isSendingDestination = false
        }
        naviPickedVehicleState = nil
    }

    /// 최근 전송 목록용. 집/회사는 처음부터 넣지 않는다.
    /// (차계부 자동 연결용 내부 전송 기록은 그대로 유지한다.)
    /// 0.7.191: 같은 목적지는 가장 최근 1개만 남기고 최대 20개까지 보여 준다.
    /// 0.8.4: 카카오 추천경로로 자동으로 잡은 경유지는 최근 전송에 보이지 않는다.
    /// (구버전 저장 기록은 이름이 `추천경로 경유지`로 시작하는 경유지도 함께 거른다.)
    var recentSendRecords: [SendRecord] {
        if let cached = cachedRecentSendRecords { return cached }
        let places = sendRecordsDescending.filter {
            $0.kind == .place
                && $0.isCarAuto != true
                && $0.isAutoRouteWaypoint != true
                && !($0.isWaypoint && $0.placeName.hasPrefix("추천경로 경유지"))
        }
        var seen = Set<String>()
        var result: [SendRecord] = []
        for record in places {
            let key = Self.sendRecordDedupeKey(record)
            guard seen.insert(key).inserted else { continue }
            result.append(record)
            if result.count >= 20 { break }
        }
        cachedRecentSendRecords = result
        return result
    }

    /// 최근 전송 목록에서 같은 목적지를 판별하는 키(0.7.191).
    /// 이름은 trim·공백 축약·소문자로 정규화하고, 주소는 trim한 도로명(없으면 지번)을 쓴다.
    /// 주소가 비어 있으면 좌표를 소수 4자리(약 10m)로 반올림해 대신한다.
    private static func sendRecordDedupeKey(_ record: SendRecord) -> String {
        let name = record.placeName
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
        let road = record.roadAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let lot = record.lotAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = road.isEmpty ? lot : road
        let place = address.isEmpty
            ? String(format: "%.4f,%.4f", record.latitude, record.longitude)
            : address
        return "\(name)|\(place)"
    }

    /// 최근 전송 목록에서 지운다. 화면의 중복 제거는 표시용이라 내부 `sendRecords`(차계부 자동 연결용)는
    /// 그대로 두고 해당 id만 지운다.
    func deleteSendRecord(id: UUID) {
        // 지울 기록이 없으면 재대입(@Published 전파)과 재저장을 모두 생략한다.
        guard sendRecords.contains(where: { $0.id == id }) else { return }
        sendRecords.removeAll { $0.id == id }
        Self.saveSendRecords(sendRecords)
    }

    private static let sendRecordsKey = "sendRecords"

    private static func loadSendRecords() -> [SendRecord] {
        guard let data = UserDefaults.standard.data(forKey: sendRecordsKey),
              let records = try? JSONDecoder().decode([SendRecord].self, from: data)
        else { return [] }
        return records
    }

    private static func saveSendRecords(_ records: [SendRecord]) {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: sendRecordsKey)
        }
    }

    func clearLog() {
        logStore.clear()
        logText = ""
        if hasLogs { hasLogs = false }
    }

    /// 설정 화면 등에서 실제로 진단 로그를 볼 때 최신 내용으로 채운다(0.7.139).
    func refreshLogText() {
        logText = logStore.text
        let hasAny = !logText.isEmpty
        if hasLogs != hasAny { hasLogs = hasAny }
    }

    func makeLogFile() -> URL? {
        refreshLogText()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tesla-logger-log.txt")
        do { try logText.write(to: url, atomically: true, encoding: .utf8); return url }
        catch { return nil }
    }

    func resetKey() {
        guard !isLogging else { statusText = "기록을 먼저 중지하세요"; return }
        service.resetKey()
        statusText = "키를 지웠습니다. 차량에서도 키를 삭제하고 다시 페어링하세요"
    }

    func deleteLegs(at offsets: IndexSet) {
        recorder.deleteLegs(at: offsets, sortedDescending: legsDescending)
        legs = recorder.legs
        backupAfterEdit(dateKey: nil)
    }

    var legsDescending: [TripLeg] {
        if let cached = cachedLegsDescending { return cached }
        let sorted = legs.sorted { $0.startAt > $1.startAt }
        cachedLegsDescending = sorted
        return sorted
    }

    // MARK: - 구글 드라이브 자동 백업

    /// 주행 구간이 새로 확정되면 로그북에 반영하고,
    /// 구글 드라이브 연결 + 자동 백업 설정이 켜져 있으면 해당 월의 두 CSV를 백그라운드로 병합 업로드한다.
    private func handleFinalizedLeg(_ leg: TripLeg) {
        logbook.sync(appLegs: [leg], sends: userSendRecords,
                     home: homePlace, company: companyPlace)
        appendLog("주행 구간 확정: \(String(format: "%.2f", leg.distanceKm))km")
        let ym = Self.yearMonth(for: leg.startAt)
        enqueueBackup(year: ym.year, month: ym.month, reason: "주행 확정")
    }

    /// 기록기(recorder)에 쌓인 앱 주행 구간 중 아직 로그북에 없는 구간을 모두 반영한다.
    func syncLogbookFromRecorder() {
        logbook.sync(appLegs: legs, sends: userSendRecords,
                     home: homePlace, company: companyPlace)
    }

    /// 사용자가 직접 보낸 전송 기록만. 차에서 자동 수신한 목적지(isCarAuto)는
    /// 차계부·주행기록 이름 연결에 사용자가 보낸 것처럼 섞지 않는다(0.8.9).
    var userSendRecords: [SendRecord] {
        sendRecords.filter { $0.isCarAuto != true }
    }

    /// 앱 시작·포그라운드 복귀 시 백업. 데이터 있는 모든 월을 대상으로 한다.
    func backupOnLaunch() {
        if let last = lastLaunchBackupAt, Date().timeIntervalSince(last) < 600 { return }
        lastLaunchBackupAt = Date()
        syncLogbookFromRecorder()
        // 백업 전에 외근 기록 병합을 한 번 더 보장한다(수동 초안 + 집 복귀 구간 등).
        logbook.autoRegisterAll()
        for ym in backupMonths() {
            enqueueBackup(year: ym.year, month: ym.month, reason: "앱 시작")
        }
    }

    /// 분류·수정·확정·삭제 직후 해당 월 백업.
    private func backupAfterEdit(dateKey: String?) {
        if let dateKey, dateKey.count >= 7,
           let year = Int(dateKey.prefix(4)),
           let month = Int(dateKey.dropFirst(5).prefix(2)) {
            enqueueBackup(year: year, month: month, reason: "분류·수정")
        } else {
            let ym = Self.yearMonth(for: Date())
            enqueueBackup(year: ym.year, month: ym.month, reason: "분류·수정")
        }
    }

    /// 구글 드라이브 연결 직후 드라이브로그/주행기록·차계부 폴더를 만들고
    /// 현재 월과 데이터가 있는 월의 CSV 두 개를 바로 만들어 올린다.
    func connectGoogleDrive() async {
        await driveSync.connect()
        guard driveSync.isConnected else { return }
        appendLog("구글 드라이브 연결 성공 - 백업 폴더/CSV 준비")
        syncLogbookFromRecorder()
        do {
            _ = try await driveSync.ensureBackupFolders()
        } catch {
            driveSync.statusText = "백업 폴더 준비 실패: \(error.localizedDescription)"
            appendLog("드라이브 폴더 준비 실패: \(error.localizedDescription)")
            return
        }
        for ym in backupMonths() {
            await uploadBackupMonth(year: ym.year, month: ym.month, reason: "연결 직후")
        }
    }

    /// 자동 백업 Task를 순서대로 실행해 같은 파일을 동시에 쓰지 않게 한다.
    private func enqueueBackup(year: Int, month: Int, reason: String) {
        guard DriveSettings.googleDriveAutoBackup else {
            let text = "백업 꺼짐: 설정에서 구글 드라이브 백업을 켜 주세요"
            if driveSync.statusText != text { driveSync.statusText = text }
            appendLog("드라이브 백업 건너뜀(\(reason)): 자동 백업 설정 꺼짐")
            return
        }
        guard driveSync.isConnected else {
            let text = "백업 대기: 구글 드라이브 연결이 필요해요 (주행기록 탭에서 연결)"
            if driveSync.statusText != text { driveSync.statusText = text }
            appendLog("드라이브 백업 건너뜀(\(reason)): 구글 드라이브 미연결")
            return
        }
        let previous = backupQueue
        backupQueue = Task { @MainActor [weak self] in
            _ = await previous?.value
            guard let self else { return }
            await self.uploadBackupMonth(year: year, month: month, reason: reason)
        }
    }

    /// 해당 연/월의 주행기록 CSV(기존 행 보존 + 새 행 병합)와
    /// 차계부 엑셀(기존 파일/셀 값 보존 + 빈 날짜만 채움)을 드라이브에 저장한다.
    /// 실패해도 주행 기록/앱 동작은 막지 않고 statusText와 로그에만 남긴다.
    func uploadBackupMonth(year: Int, month: Int, reason: String) async {
        let csvName = logbook.monthlyCSVFileName(year: year, month: month)
        let xlsxName = logbook.monthlyLogbookFileName(year: year, month: month)
        do {
            let tripsResult = try await driveSync.mergeMonthlyCSV(
                fileName: csvName,
                data: Self.csvData(logbook.monthlyCSV(year: year, month: month)),
                folderName: GoogleDriveSync.tripsFolderName,
                keyColumns: ["시작 일시"]
            )
            let xlsxResult = try await uploadLogbookWorkbook(year: year, month: month, fileName: xlsxName)
            let time = Self.etaClockFormatter
            driveSync.statusText = "백업 완료 \(time.string(from: Date())) · \(csvName) \(tripsResult.summary), \(xlsxName) \(xlsxResult)"
            appendLog("드라이브 백업(\(reason)) \(csvName)/\(xlsxName): "
                + "주행기록 \(tripsResult.summary), 차계부 \(xlsxResult)")
        } catch {
            driveSync.statusText = "드라이브 백업 실패: \(error.localizedDescription)"
            appendLog("드라이브 백업 실패(\(reason)) \(csvName)/\(xlsxName): \(error.localizedDescription)")
        }
    }

    /// 차계부 엑셀을 만든다.
    /// ① 드라이브에 같은 달 파일(`차계부_YYYY-MM.xlsx`)이 있으면 그 파일을 양식으로 써서
    ///    기존 시트/셀 값을 보존한 채 비어 있는 날짜 행만 채운다.
    /// ② 없으면 설정에서 등록한 차계부 양식(.xlsx)으로 새로 만든다.
    /// ③ 등록 양식도 없으면 드라이브 차계부 폴더에서 직전 달 파일(1~6개월 전까지 역순)을
    ///    내려받아 양식으로 이어 쓰고, 이전 달의 일자별 주행 내용은 모두 비운 뒤 새 달 내용만
    ///    채운다(`clearExistingRows: true`).
    /// ④ 직전 달 파일까지 없으면 만들지 않고 안내 문구를 돌려준다(주행기록 CSV 백업은 계속 진행).
    private func uploadLogbookWorkbook(year: Int, month: Int, fileName: String) async throws -> String {
        let existing = try await driveSync.downloadBackupFile(
            fileName: fileName, folderName: GoogleDriveSync.logbookFolderName)
        let templateData: Data
        let clearExistingRows: Bool
        var reusedMonth: (year: Int, month: Int)? = nil
        if let existing {
            templateData = existing
            clearExistingRows = false
        } else if let registered = logbookTemplate.templateData() {
            templateData = registered
            clearExistingRows = false
        } else {
            var previousMonthData: Data? = nil
            for candidate in Self.previousMonths(year: year, month: month, count: 6) {
                let candidateName = logbook.monthlyLogbookFileName(year: candidate.year,
                                                                   month: candidate.month)
                if let data = try await driveSync.downloadBackupFile(
                    fileName: candidateName, folderName: GoogleDriveSync.logbookFolderName) {
                    previousMonthData = data
                    reusedMonth = candidate
                    break
                }
            }
            guard let previousMonthData else {
                return "양식 미등록 · 직전 달 차계부 파일도 없어 만들지 못했어요 (설정 > 주소·백업에서 양식 등록 가능)"
            }
            templateData = previousMonthData
            clearExistingRows = true
        }
        let rows = logbook.dayLogs(year: year, month: month).map { dayLog -> WorkbookDayRow in
            let day = Int(dayLog.dateKey.split(separator: "-").last ?? "") ?? 1
            return WorkbookDayRow(day: day, departure: dayLog.departure,
                                  clients: dayLog.clients, clientKm: dayLog.clientKm,
                                  destName: dayLog.destName, destKm: dayLog.destKm)
        }
        // xlsx 압축 해제·재조립은 무거우므로 메인 스레드를 막지 않도록 백그라운드에서 만든다.
        let workbook = try await Task.detached(priority: .utility) {
            try LogbookWorkbook.makeWorkbook(template: templateData,
                                             year: year, month: month, rows: rows,
                                             clearExistingRows: clearExistingRows)
        }.value
        if let existing, existing == workbook {
            driveSync.statusText = "\(GoogleDriveSync.rootFolderName)/\(GoogleDriveSync.logbookFolderName)/\(fileName) 변경 없음"
            return "변경 없음"
        }
        try await driveSync.uploadBackupFile(fileName: fileName, data: workbook,
                                             folderName: GoogleDriveSync.logbookFolderName,
                                             mimeType: GoogleDriveSync.xlsxMimeType)
        if existing != nil { return "기존 값 보존 후 업데이트" }
        if let reusedMonth {
            return String(format: "직전 달(%04d-%02d) 양식 자동 복사 · 새로 저장",
                          reusedMonth.year, reusedMonth.month)
        }
        return "새로 저장"
    }

    /// 해당 연/월보다 이전 달 목록(1개월 전부터 차례대로 `count`개).
    /// 2027-01 → 2026-12, 2026-11, …
    private static func previousMonths(year: Int, month: Int,
                                       count: Int) -> [(year: Int, month: Int)] {
        guard count > 0 else { return [] }
        return (1...count).map { offset in
            let total = year * 12 + (month - 1) - offset
            return (total / 12, total % 12 + 1)
        }
    }

    /// 현재 월과 로그북에 데이터가 있는 월 목록(오름차순).
    private func backupMonths() -> [(year: Int, month: Int)] {
        var keys = Set<String>()
        for leg in logbook.legs { keys.insert(String(leg.dateKey.prefix(7))) }
        for dayLog in logbook.dayLogs { keys.insert(String(dayLog.dateKey.prefix(7))) }
        keys.insert(Self.monthKey(for: Date()))
        return keys.compactMap { key -> (year: Int, month: Int)? in
            let parts = key.split(separator: "-")
            guard parts.count == 2,
                  let year = Int(parts[0]), let month = Int(parts[1]) else { return nil }
            return (year, month)
        }.sorted { ($0.year, $0.month) < ($1.year, $1.month) }
    }

    private static func yearMonth(for date: Date) -> (year: Int, month: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        let components = calendar.dateComponents([.year, .month], from: date)
        return (components.year ?? 2000, components.month ?? 1)
    }

    private static func monthKey(for date: Date) -> String {
        let ym = yearMonth(for: date)
        return String(format: "%04d-%02d", ym.year, ym.month)
    }

    private static func csvData(_ csv: String) -> Data {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(csv.utf8))
        return data
    }

    /// 다른 화면(추천경로 등)에서도 진단 로그 한 줄을 남길 수 있게 공개한다.
    func appendLog(_ message: String) {
        logStore.add(message)
        if !hasLogs { hasLogs = true }
    }

    /// 0.7.183: 같은 문구를 반복 대입해 @Published가 불필요하게 재방출되지 않게 한다.
    private func setStatusText(_ text: String) {
        if statusText != text { statusText = text }
    }

}


