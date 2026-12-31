import Foundation
import SwiftUI

// MARK: - 경로상 휴게소와 충전기
//
// 휴게소는 한국도로공사 고속도로 공공데이터(data.ex.co.kr)의 휴게소 코드·노선·방면
// 정보(locationinfoRest + hiwaySvarInfoList)로만 식별한다. 카카오 장소 검색 후보나
// 방향 미상 후보는 표시하지 않는다. 앱 카카오 경로의 도로명(노선)·진행 방향 오른쪽·
// 안내 문구·카카오 경유지 진입 경로가 서로 맞을 때만 정방향으로 보고, 방면을
// 확정하지 못하면 숨긴다. 앱 경로는 차량 내비 경로와 다를 수 있음을 안내에 밝힌다.
//
// 충전기는 공공데이터포털 한국환경공단 정보(kind=C0, kindDetail=C001)에서 받되,
// 이름·거리만으로 붙이지 않는다. 방면별 휴게소 코드(stdRestCd) ↔ 충전소 ID(statId)
// 대응표에 검증돼 들어간 충전소만 표시하고, 대응이 불확실하면 기수를 숨긴다.
// 조회는 경로상 휴게소가 속한 시도(zcode)만 지역별로 받고, 전체 페이지를 다
// 수집했을 때만 성공으로 본다. 지역별 성공/실패와 조회 시각을 따로 기억해,
// 실패한 지역은 옛 데이터를 새것처럼 보여 주지 않고 상태 미확인으로 표시한다.
// 표시 순서는 항상 NACS → DC콤보.

// MARK: 충전기 요약

/// 커넥터 하나의 기수. available이 nil이면 상태를 못 받았다는 뜻.
struct ChargerCount: Equatable {
    var available: Int?
    var total: Int

    /// "3/5" (사용가능/전체) 또는 상태를 모르면 "5기"
    var text: String {
        if let available { return "\(available)/\(total)" }
        return "\(total)기"
    }
}

/// 휴게소 한 곳 안의 운영사(브랜드) 하나가 가진 충전기 기수.
/// 한 줄에 브랜드명과 NACS·DC콤보 타일을 나란히 그린다. 표시 순서는 NACS → DC콤보 고정.
struct RestAreaBrandChargers: Equatable, Identifiable {
    var brand: String
    var nacs: ChargerCount?
    var combo: ChargerCount?

    var id: String { brand }

    /// 이 브랜드가 가진 충전기 총 기수 (NACS + DC콤보).
    var total: Int { (nacs?.total ?? 0) + (combo?.total ?? 0) }
    var hasNACS: Bool { nacs != nil }
    var hasAnyConnector: Bool { nacs != nil || combo != nil }
}

/// 휴게소 한 곳의 충전기 요약.
struct RestAreaChargers: Equatable {
    var nacs: ChargerCount?
    var combo: ChargerCount?
    /// 운영사별 기수. 브랜드를 못 받았거나 예전 캐시면 비어 있다.
    var brands: [RestAreaBrandChargers] = []
    /// 공공데이터 충전기 목록을 받아 이 휴게소와 매칭까지 끝냈는지.
    var dataAvailable = false
    /// 앱이 공공데이터를 마지막으로 조회한 시각.
    var updatedAt: Date?
    /// 충전기 상태가 마지막으로 바뀐 시각(statUpdDt 중 최신).
    var statusChangedAt: Date?
    /// 최신 조회가 실패해 옛 값이라 상태 미확인인지.
    var isStale = false
    /// 일부 커넥터/지역은 상태 확인이 끝나지 않았다.
    var hasPartialStatus = false

    /// 0.7.183: 카드 줄마다 DateFormatter를 새로 만들지 않고 재사용한다.
    private static let todayClockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    private static let dayClockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M/d HH:mm"
        return formatter
    }()

    /// 카드 아래 한 줄: 조회 시각과 상태 변경 시각을 따로 보여 준다.
    var statusNote: String {
        func time(_ date: Date) -> String {
            let formatter = Calendar.current.isDateInToday(date)
                ? Self.todayClockFormatter : Self.dayClockFormatter
            return formatter.string(from: date)
        }
        if isStale {
            if let updatedAt { return "상태 미확인 · 마지막 조회 \(time(updatedAt))" }
            return "상태 미확인"
        }
        if !dataAvailable || hasPartialStatus {
            let label = hasAnyConnector ? "일부 정보 미확인" : "충전기 정보 미확인"
            if let updatedAt { return "\(label) · 조회 \(time(updatedAt))" }
            return "상태 미확인"
        }
        guard let updatedAt else { return dataAvailable ? "" : "상태 미확인" }
        if let statusChangedAt {
            return "조회 \(time(updatedAt)) · 상태변경 \(time(statusChangedAt))"
        }
        return "조회 \(time(updatedAt))"
    }

    static let unknown = RestAreaChargers()

    var hasAnyConnector: Bool { nacs != nil || combo != nil }
}

/// 경로 시작부터의 거리(alongM)를 가진 내부 휴게소 값.
struct RestAreaSeed: Identifiable, Equatable {
    /// 도로공사 휴게소 코드(stdRestCd). 이름이 아니라 코드로 식별한다.
    var id: String
    var name: String
    var latitude: Double
    var longitude: Double
    var alongM: Double
    /// 노선명(예: 서해안선)과 방면(예: 서울). 카드 부제에 쓴다.
    var routeName: String = ""
    var directionName: String = ""
    var serviceCode: String = ""
    /// 안내 문구 좌표는 시설 출입구가 아닐 수 있다.
    var hasVerifiedEntry = true
    var chargers: RestAreaChargers = .unknown
    /// 졸음쉼터인지(0.7.130). 휴게소와 달리 충전기가 매칭되지 않으면 충전기 표시·범례를 하지 않는다.
    var isSleepRestArea: Bool { name.contains("졸음쉼터") }

    var subtitle: String {
        let direction = directionName.isEmpty ? "" : "\(directionName)방향"
        let composed = [routeName, direction].filter { !$0.isEmpty }.joined(separator: " · ")
        if composed.isEmpty, isSleepRestArea { return "졸음쉼터" }
        return composed
    }
}

/// 화면에 그릴 휴게소. distanceM은 지금 위치에서 남은 거리.
struct RouteRestArea: Identifiable, Equatable {
    var id: String
    var name: String
    var latitude: Double
    var longitude: Double
    var distanceM: Double
    var subtitle: String = ""
    var chargers: RestAreaChargers = .unknown
    var hasVerifiedEntry = true
    /// 졸음쉼터인지(0.7.130).
    var isSleepRestArea: Bool { name.contains("졸음쉼터") }
}

/// 파란 박스를 펼쳤을 때 한 줄로 보여 줄 항목 (분기점 또는 휴게소).
struct RouteTimelineItem: Identifiable {
    enum Kind: Equatable { case junction, restArea }
    var id: String
    var kind: Kind
    var title: String
    var subtitle: String
    var distanceM: Double
    var restArea: RouteRestArea?
    /// 분기점 카드 화살표에 쓸 카카오 길찾기 guides[].type 코드. 휴게소 카드는 nil.
    var guideType: Int? = nil
    /// 카카오내비 SDK(KNRGCode) 분기점 카드의 화살표(0.7.117). 있으면 guideType보다 우선한다.
    var symbol: String? = nil
}

// MARK: 커넥터 타입 코드 (한국환경공단 안내 기준)
// 01 DC차데모 02 AC완속 03 차데모+AC3상 04 DC콤보 05 차데모+DC콤보
// 06 차데모+AC3상+DC콤보 07 AC3상 08 DC콤보(완속) 09 NACS 10 DC콤보+NACS

private let comboChargerTypes: Set<Int> = [4, 5, 6, 8, 10]
private let nacsChargerTypes: Set<Int> = [9, 10]

// MARK: - 내부 값

private struct ChargerUnit: Codable, Sendable {
    var chgerId: String
    var chgerType: Int
    var stat: Int
    /// 정리된 운영사 표시명("워터", "한전", "SK일렉링크" …). 모르면 빈 문자열.
    /// 예전 캐시에는 이 값이 없어 nil로 읽힌다 — 그런 캐시는 버리고 새로 조회한다.
    var brand: String? = nil
    /// 상태갱신일시 원문(yyyyMMddHHmmss). 예전 캐시에는 없다.
    var statUpdDt: String? = nil
}

private struct ChargerStation: Codable, Sendable {
    var statId: String
    var name: String
    var lat: Double
    var lon: Double
    var chargers: [ChargerUnit]
    /// 시도 코드(zcode, 행정구역코드 앞 2자리). 지역별 조회·부분 실패 병합에 쓴다.
    /// 예전 캐시에는 없어 nil로 읽힌다.
    var zcode: String? = nil
}

private struct CachedStations: Codable {
    var savedAt: Date
    var stations: [ChargerStation]
    /// 시도별 마지막 성공 조회 시각. 지역별 신선도를 따로 판단한다.
    var regionFetchedAt: [String: Date] = [:]
}

/// 도로공사 휴게소 한 곳. 코드·노선·방면이 모두 있어야 후보가 된다.
private struct ExRestArea: Codable, Sendable {
    var stdRestCd: String
    var serviceAreaCode: String
    var name: String
    var routeNo: String
    var routeName: String
    var latitude: Double
    var longitude: Double
    /// 상행/하행/양방향 (hiwaySvarInfoList gudClssNm). 모르면 빈 문자열.
    var upDown: String
    /// 이름 괄호 안 방면 지명(예: 서울). 양방향 통합형은 비어 있을 수 있다.
    var directionName: String
}

private struct CachedCatalog: Codable {
    var savedAt: Date
    var areas: [ExRestArea]
}

/// JSON을 못 받았을 때(기본 XML 응답) item 태그만 뽑아 쓰는 대비책.
private final class ItemXMLParser: NSObject, XMLParserDelegate {
    var rows: [[String: String]] = []
    var totalCount: Int?
    private var current: [String: String] = [:]
    private var text = ""
    private var inItem = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "item" {
            inItem = true
            current = [:]
        }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        if elementName == "item" {
            inItem = false
            if !current.isEmpty { rows.append(current) }
            current = [:]
            text = ""
            return
        }
        guard inItem else {
            if elementName == "totalCount" {
                totalCount = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            text = ""
            return
        }
        current[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
    }
}

private struct StationFetchOutcome: Sendable {
    var stations: [ChargerStation]?
    var diagnostic: String
    /// 조회에 성공한 시도 코드. 전국 조회 성공이면 ["*"].
    var succeededZcodes: [String] = []
    /// 조회에 실패한 시도 코드. 이 지역은 옛 캐시를 유지한다.
    var failedZcodes: [String] = []
}

/// 안내 문구에 이름으로 들어 있는 휴게소 지점 중, 도로공사 목록에 없는 민자고속도로 휴게소를
/// 보충할 때 쓰는 후보(0.7.130).
private struct GuideRestSupplement {
    var id: String
    var point: RouteRestPoint
    var base: String
    var directionName: String
    var alongM: Double
    var side: Double
}

private enum EntryCheck: Sendable, Equatable { case ok, bad, inconclusive }
private struct EntryCheckObservation: Sendable {
    var check: EntryCheck
    var diagnostic: String? = nil
}
private struct RegionCodeObservation: Sendable {
    var code: String?
    var diagnostic: String? = nil
}

// MARK: - 서비스

@MainActor
final class HighwayRestService {
    /// (휴게소 목록, 안내 한 줄)을 돌려준다.
    var onUpdate: (@MainActor (_ seeds: [RestAreaSeed], _ note: String) -> Void)?
    /// 진단 로그 (키·좌표는 남기지 않는다).
    var onLog: ((String) -> Void)?

    private(set) var seeds: [RestAreaSeed] = []
    private(set) var note = ""

    private var routeKey = ""
    private var generation = 0
    private var cacheLoaded = false
    private var stations: [ChargerStation] = []
    private var stationsFetchedAt: Date = .distantPast
    private var lastStatusAttempt: Date = .distantPast
    private var statusRefreshing = false
    private var rebuilding = false
    /// 공공데이터 키가 들어 있는지. 안내 문구가 실제 상태와 어긋나지 않게 따로 기억한다.
    private var hasDataKey = false
    /// 키는 있는데 충전기 조회가 실패한 상태인지.
    private var stationsFetchFailed = false
    private var lastDataKey = ""
    private var lastKakaoKey = ""
    /// 휴게소 id → 시도 코드(zcode). 경로상 휴게소가 속한 지역만 조회하기 위한 것.
    private var seedZcodes: [String: String] = [:]
    /// 공식 시설 코드별 시도는 경로가 바뀌어도 재사용할 수 있다. guide 좌표는 재사용 금지.
    private var officialRegionCache: [String: String] = [:]
    /// 시도 경계 휴게소의 충전소가 옆 시도에 있을 때 함께 조회할 시도 코드.
    private var extraZcodes: Set<String> = []
    /// 지금 stations가 어느 시도까지 조회된 값인지. ["*"]면 전국 조회분이다.
    private var stationsCoveredZcodes: Set<String> = []
    private var statusRetryTask: Task<Void, Never>?
    private var statusRetryCount = 0
    /// 시도별 마지막 성공 조회 시각과 최신 시도에서 실패한 시도.
    private var regionFetchedAt: [String: Date] = [:]
    private var failedZcodes: Set<String> = []
    /// stdRestCd → 검증된 충전소 ID 목록. 파일로 보관해 다음 주행에도 쓴다.
    private var chargerMapping: [String: [String]] = [:]
    private var mappingLoaded = false
    private var catalogNote = ""
    private var lastExKey = ""
    private var catalogRetry = ProviderRetryGate()
    /// 도로공사 목록 없이 카카오 안내 문구의 휴게소만으로 표시 중인지.
    private var guideFallback = false
    /// 지금 경로의 경로선. 민자고속도로 휴게소 충전소의 진행 방향 좌우(side)를 볼 때 쓴다(0.7.130).
    private var currentPolyline: RoutePolyline?
    private var currentRoadSegments: [RouteRoadSegment] = []
    private var restSearchComplete = false
    private var lastRestAttempt: Date = .distantPast
    private var restAttempts = 0
    // RAM-only candidate cache for the next step of the same automatic journey.
    // Never publish this until the new provider geometry proves an ordered suffix.
    private struct WarmRoute {
        let key: String
        let polyline: RoutePolyline
        let roads: [RouteRoadSegment]
        let seeds: [RestAreaSeed]
        let regions: [String: String]
        let at: Date
        let guideFallback: Bool
    }
    private var warmRoute: WarmRoute?
    private func sameJourney(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.split(separator: "#"), b = rhs.split(separator: "#")
        return a.count >= 7 && b.count == a.count && a.first == b.first &&
            Array(a.suffix(3)) == Array(b.suffix(3))
    }

    // MARK: 바깥에서 부르는 입구

    func load(routeKey: String, polyline: RoutePolyline, roadSegments: [RouteRoadSegment],
              guideRestPoints: [RouteRestPoint],
              kakaoKey: String, dataGoKrKey: String, exDataKey: String) {
        let trimmedDataKey = dataGoKrKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let dataKeyChanged = trimmedDataKey != lastDataKey
        if dataKeyChanged {
            lastStatusAttempt = .distantPast
            stationsFetchFailed = false
            statusRetryCount = 0
            statusRetryTask?.cancel()
        }
        hasDataKey = !trimmedDataKey.isEmpty
        lastDataKey = trimmedDataKey
        let trimmedKakaoKey = kakaoKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let kakaoKeyChanged = trimmedKakaoKey != lastKakaoKey
        lastKakaoKey = trimmedKakaoKey
        var previous = currentPolyline
        let exKey = exDataKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let exKeyChanged = exKey != lastExKey
        lastExKey = exKey
        var reusedWarm = false
        if let warm = warmRoute {
            warmRoute = nil
            if previous == nil, !exKeyChanged, !kakaoKeyChanged, !dataKeyChanged,
               Date().timeIntervalSince(warm.at) < 600, sameJourney(warm.key, routeKey),
               Self.reusesSuffix(old: warm.polyline, new: polyline, oldRoads: warm.roads, newRoads: roadSegments) {
                reusedWarm = true
                previous = warm.polyline
                currentRoadSegments = warm.roads
                seeds = warm.seeds
                seedZcodes = warm.regions
                guideFallback = warm.guideFallback
                restSearchComplete = true
                self.routeKey = routeKey
            }
        }
        let samePlan = routeKey == self.routeKey && !exKeyChanged && !kakaoKeyChanged
        let suffix = samePlan && previous.map {
            Self.reusesSuffix(old: $0, new: polyline, oldRoads: currentRoadSegments, newRoads: roadSegments)
        } == true
        currentPolyline = polyline
        currentRoadSegments = roadSegments
        if suffix {
            let start = previous.flatMap { old in polyline.points.first.map { old.project(lat: $0.lat, lon: $0.lon).alongM } }
            if !seeds.isEmpty { reprojectSeeds(onto: polyline, previousStart: start) }
            if !rebuilding {
                let remainingIDs = Set(seeds.map(\.id))
                seedZcodes = seedZcodes.filter { remainingIDs.contains($0.key) }
                note = noteText()
                if reusedWarm || dataKeyChanged { applyChargers() } else { publish() }
            }
            // 성공적으로 빈 목록을 확인했으면 반복 검색하지 않는다. 실패/미확인은
            // 같은 경로에서 최대 세 번만, 2분 이상 간격을 두고 재검색한다.
            let retryReady = !restSearchComplete && RestAreaSupport.mayRetry(attempts: restAttempts)
                && Date().timeIntervalSince(lastRestAttempt) >= 120
            if rebuilding || !retryReady {
                refreshStatusesIfNeeded(dataGoKrKey: dataGoKrKey)
                return
            }
        } else {
            restAttempts = 0
        }
        self.routeKey = routeKey
        restSearchComplete = false
        lastRestAttempt = Date()
        restAttempts += 1
        statusRetryTask?.cancel()
        statusRetryCount = 0
        statusRefreshing = false
        seedZcodes = [:]
        extraZcodes = []
        guideFallback = false
        generation += 1
        let generation = self.generation
        rebuilding = true
        seeds = []
        note = "휴게소를 찾는 중"
        publish()
        Task {
            await self.rebuild(polyline: polyline, roadSegments: roadSegments,
                               guideRestPoints: guideRestPoints,
                               kakaoKey: kakaoKey, dataGoKrKey: dataGoKrKey,
                               exDataKey: exDataKey, generation: generation)
        }
    }

    /// 펼쳐 볼 때마다 충전 상태를 새로 받아 온다 (1분에 한 번).
    func refreshStatusesIfNeeded(dataGoKrKey: String, force: Bool = false) {
        let key = dataGoKrKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyChanged = lastDataKey != key
        lastDataKey = key
        let keyAppeared = !key.isEmpty && (!hasDataKey || keyChanged)
        hasDataKey = !key.isEmpty
        if keyAppeared {
            // 키를 새로 넣은 경우 1분 제한에 걸리지 않게 바로 다시 조회한다.
            lastStatusAttempt = .distantPast
            stationsFetchFailed = false
            statusRetryCount = 0
            statusRetryTask?.cancel()
            if !seeds.isEmpty { note = noteText(); publish() }
        }
        guard !key.isEmpty, !statusRefreshing, !rebuilding, !seeds.isEmpty else { return }
        guard force || Date().timeIntervalSince(lastStatusAttempt) > 60 else { return }
        lastStatusAttempt = Date()
        statusRefreshing = true
        let generation = self.generation
        Task {
            await self.resolveSeedZcodes()
            guard generation == self.generation else { return }
            let outcome = await Self.fetchStations(serviceKey: key, zcodes: self.neededZcodes())
            guard generation == self.generation else { return }
            self.statusRefreshing = false
            guard key == self.lastDataKey else { return }
            self.onLog?("진단: 충전기 조회(갱신) · \(outcome.diagnostic)")
            self.applyFetchOutcome(outcome)
        }
    }

    func clear() {
        if restSearchComplete, !rebuilding, let previous = currentPolyline, !routeKey.isEmpty {
            warmRoute = WarmRoute(key: routeKey, polyline: previous, roads: currentRoadSegments,
                                  seeds: seeds, regions: seedZcodes, at: Date(), guideFallback: guideFallback)
        }
        statusRetryTask?.cancel()
        statusRetryCount = 0
        generation += 1
        rebuilding = false
        statusRefreshing = false
        restSearchComplete = false
        lastRestAttempt = .distantPast
        restAttempts = 0
        currentRoadSegments = []
        seedZcodes = [:]
        extraZcodes = []
        routeKey = ""
        guideFallback = false
        currentPolyline = nil
        seeds = []
        note = ""
        publish()
    }

    // MARK: 경로 주변 휴게소 찾기

    private func rebuild(polyline: RoutePolyline, roadSegments: [RouteRoadSegment],
                         guideRestPoints: [RouteRestPoint],
                         kakaoKey: String, dataGoKrKey: String, exDataKey: String,
                         generation: Int) async {
        guard generation == self.generation else { return }
        rebuilding = true
        defer {
            if generation == self.generation { rebuilding = false }
        }
        loadStationCacheIfNeeded()
        loadChargerMappingIfNeeded()
        await searchRestAreas(polyline: polyline, roadSegments: roadSegments,
                              guideRestPoints: guideRestPoints,
                              kakaoKey: kakaoKey, exDataKey: exDataKey, generation: generation)
        guard generation == self.generation else { return }
        await resolveSeedZcodes()
        guard generation == self.generation else { return }
        await fetchStationsIfNeeded(dataGoKrKey: lastDataKey, generation: generation)
        guard generation == self.generation else { return }
        applyChargers()
    }

    /// 경로선이 바뀌었을 때(재탐색) 씨앗의 경로상 거리(alongM)를 새 경로선 기준으로 다시 투영한다(0.7.130).
    /// 경로선에서 700m 넘게 벗어난 휴게소는 버리고 alongM 순으로 정렬한다.
    private func reprojectSeeds(onto polyline: RoutePolyline, previousStart: Double? = nil) {
        seeds = seeds.compactMap { seed in
            if let previousStart, seed.alongM < previousStart - 50 { return nil }
            let projection = polyline.project(lat: seed.latitude, lon: seed.longitude)
            guard projection.offsetM < 700 else { return nil }
            var updated = seed
            updated.alongM = projection.alongM
            return updated
        }.sorted { $0.alongM < $1.alongM }
    }

    /// 같은 경로의 출발점만 전진한 경우를 보존한다. 경로 변형·역주행·노선 변경은 재검증.
    nonisolated private static func reusesSuffix(old: RoutePolyline, new: RoutePolyline,
                                                 oldRoads: [RouteRoadSegment], newRoads: [RouteRoadSegment]) -> Bool {
        guard !old.isEmpty, !new.isEmpty, let first = new.points.first else { return false }
        let start = old.project(lat: first.lat, lon: first.lon)
        guard start.offsetM <= 45 else { return false }
        func samples(_ route: RoutePolyline, from begin: Double) -> [RoutePoint] {
            let distance = max(0, route.totalM - begin)
            let count = min(128, max(2, Int(ceil(distance / 1500)) + 1))
            return (0..<count).map { route.point(at: begin + distance * Double($0) / Double(count - 1)) }
        }
        let forward = samples(new, from: 0).map { old.project(lat: $0.lat, lon: $0.lon) }
        let backward = samples(old, from: start.alongM).map { new.project(lat: $0.lat, lon: $0.lon) }
        guard RestAreaSupport.isOrderedSuffix(oldLength: old.totalM, newLength: new.totalM,
                                               forward: forward, backward: backward) else { return false }
        // 노선/도로 이름까지 달라지면 좌표가 가까워도 새 경로로 간주한다.
        func sequence(_ roads: [RouteRoadSegment], from begin: Double) -> [String] {
            var result: [String] = []
            for road in roads where road.endAlongM > begin + 30 {
                let name = RestAreaSupport.normalizedRoad(road.name)
                if !name.isEmpty && name != result.last { result.append(name) }
            }
            return result
        }
        let oldSequence = sequence(oldRoads, from: start.alongM)
        let newSequence = sequence(newRoads, from: 0)
        return oldSequence == newSequence
    }

    private func searchRestAreas(polyline: RoutePolyline, roadSegments: [RouteRoadSegment],
                                 guideRestPoints: [RouteRestPoint],
                                 kakaoKey: String, exDataKey: String, generation: Int) async {
        // 도로공사 목록을 못 받으면 코드·노선·방면 검증은 못 하더라도, 카카오 안내
        // 문구에 들어 있는 정방향 휴게소를 살려 표시한다. 그마저 없을 때만 비운다.
        guard let catalog = await loadCatalog(exDataKey: exDataKey, generation: generation) else {
            guard generation == self.generation else { return }
            restSearchComplete = false
            seeds = Self.guideRestAreaSeeds(from: guideRestPoints, polyline: polyline)
            reprojectResult(from: polyline)
            guideFallback = !seeds.isEmpty
            if seeds.isEmpty {
                note = catalogNote.isEmpty ? "휴게소 방면 확인 정보가 없어요" : catalogNote
            } else {
                refreshChargerMapping()
                for index in seeds.indices {
                    seeds[index].chargers = matchChargers(for: seeds[index])
                }
                note = noteText()
                onLog?("진단: 도로공사 목록 없음 · 카카오 안내 문구 휴게소 \(seeds.count)곳 표시")
            }
            publish()
            return
        }
        guideFallback = false
        guard generation == self.generation else { return }

        var candidates: [(area: ExRestArea, alongM: Double, side: Double, guide: Bool)] = []
        for area in catalog {
            let projection = polyline.project(lat: area.latitude, lon: area.longitude)
            guard projection.offsetM < 700 else { continue }
            // 앱 경로의 도로명과 휴게소 노선이 맞아야 한다. 노선을 못 맞추면 숨긴다.
            guard Self.routeMatches(segments: roadSegments, alongM: projection.alongM,
                                    routeName: area.routeName) else { continue }
            let side = Self.signedOffsetM(polyline: polyline, lat: area.latitude, lon: area.longitude)
            let guide = guideRestPoints.contains { point in
                Self.guideIncludes(point: point, area: area, alongM: projection.alongM,
                                   side: side, polyline: polyline)
            }
            let bothWays = area.upDown.contains("양") || area.directionName == "양방향"
            if bothWays {
                // 양방향 통합형은 안내 문구나 경유지 진입 확인이 있어야 보여 준다.
                candidates.append((area, projection.alongM, side, guide))
            } else if !area.directionName.isEmpty, !area.upDown.isEmpty {
                // 방면 지명과 상하행 구분이 모두 있어야 한다. 진행 방향 왼쪽(반대 방면)은
                // 안내 문구가 정방향이라고 말할 때만 예외로 둔다.
                if side > 20, !guide { continue }
                candidates.append((area, projection.alongM, side, guide))
            }
            // 방면 미상 후보는 통과시키지 않는다.
        }
        // 공식 코드가 다르거나 안내 별칭이 달라도 같은 실제 시설이면 한 번만 대조한다.
        // 명시된 방면/노선이 다르면 인접해도 합치지 않는다.
        candidates.sort {
            if $0.guide != $1.guide { return $0.guide }
            return $0.alongM < $1.alongM
        }
        var unique: [(area: ExRestArea, alongM: Double, side: Double, guide: Bool)] = []
        for candidate in candidates {
            let area = candidate.area
            let site = Self.site(area)
            if unique.contains(where: { other in
                // 같은 공식 코드는 별도 카드 ID가 될 수 없다. 검증 단서가 있는 후보 우선.
                other.area.stdRestCd == area.stdRestCd || RestAreaSupport.equivalent(site, Self.site(other.area),
                    spatialM: GeoMath.distanceM(lat1: area.latitude, lon1: area.longitude,
                                                lat2: other.area.latitude, lon2: other.area.longitude),
                    alongM: abs(candidate.alongM - other.alongM))
            }) { continue }
            unique.append(candidate)
        }
        candidates = Array(unique.sorted { $0.alongM < $1.alongM }.prefix(30))

        // 카카오 경유지 경로로 진입을 대조한다. 노선·방면·우측통행만으로 정방향이
        // 확실한 후보는 대조를 생략하고, 양방향이거나 좌우 판정이 애매한 후보,
        // 안내 문구와 좌우가 어긋나는 예외만 경유지 API로 확인한다.
        var checkIndices: [Int] = []
        for (index, candidate) in candidates.enumerated() {
            let bothWays = candidate.area.upDown.contains("양")
                || candidate.area.directionName == "양방향"
            if Self.needsEntryCheck(side: candidate.side, guide: candidate.guide, bothWays: bothWays) {
                checkIndices.append(index)
            }
        }
        var checkResults: [Int: EntryCheck] = [:]
        var entryDiagnostics: [String: Int] = [:]
        var start = 0
        while start < checkIndices.count {
            guard generation == self.generation else { return }
            let batch = Array(checkIndices[start..<min(start + 4, checkIndices.count)])
            let checks = await withTaskGroup(of: (Int, EntryCheckObservation).self) { group -> [(Int, EntryCheckObservation)] in
                for index in batch {
                    let candidate = candidates[index]
                    group.addTask {
                        (index, await Self.entryCheck(polyline: polyline, alongM: candidate.alongM,
                                                       lat: candidate.area.latitude,
                                                       lon: candidate.area.longitude,
                                                       kakaoKey: kakaoKey))
                    }
                }
                var collected: [(Int, EntryCheckObservation)] = []
                for await item in group { collected.append(item) }
                return collected
            }
            for (index, result) in checks {
                checkResults[index] = result.check
                if let diagnostic = result.diagnostic { entryDiagnostics[diagnostic, default: 0] += 1 }
            }
            start += batch.count
        }
        guard generation == self.generation else { return }
        var verified: [RestAreaSeed] = []
        for (index, candidate) in candidates.enumerated() {
            // 대조를 생략한 후보는 확실한 정방향이므로 .ok로 통과시킨다.
            let check = checkResults[index] ?? .ok
            let bothWays = candidate.area.upDown.contains("양")
                || candidate.area.directionName == "양방향"
            let sideClear = candidate.side < -20
            let keep: Bool
            switch check {
            case .ok:
                // 경유지 경로로 정방향 진입이 확인됐거나(또는 확실해서 대조를 생략했거나) 통과.
                keep = true
            case .bad:
                // 도심 인접 휴게소는 대표 좌표가 일반도로와 가까워 경유지 대조가 우회로
                // 오판할 수 있다. 카카오 안내 문구가 이 휴게소를 정방향 통과 지점으로
                // 포함하고, 진행 방향 오른쪽에 있는 단방향 휴게소는 유지한다.
                // 반대편(side > 20) 후보와 양방향 통합형은 기존대로 엄격히 거른다.
                keep = candidate.guide && candidate.side < -10 && !bothWays
            case .inconclusive:
                keep = candidate.guide || (sideClear && !bothWays)
            }
            guard keep else { continue }
            let seed = RestAreaSeed(id: candidate.area.stdRestCd, name: candidate.area.name,
                                    latitude: candidate.area.latitude,
                                    longitude: candidate.area.longitude,
                                    alongM: candidate.alongM,
                                    routeName: candidate.area.routeName,
                                    directionName: candidate.area.directionName,
                                    serviceCode: candidate.area.serviceAreaCode,
                                    hasVerifiedEntry: check == .ok)
            verified.append(seed)
        }
        guard generation == self.generation else { return }

        // 민자고속도로 휴게소 보충(0.7.130): 정안알밤휴게소처럼 도로공사 목록에 없는 휴게소는
        // 카카오 길찾기 안내 지점(guideRestPoints)에 이름이 남아 있다. 도로공사 목록에서
        // 검증된 휴게소에 본체명이 아직 없으면 진행 방향 오른쪽·중앙(side <= 20)일 때만
        // "guide:" 씨앗으로 보충한다. 왼쪽(side > 20)에 찍힌 지점은 경유지 진입 대조에서
        // 정방향(.ok)으로 확인될 때만 쓴다.
        var supplementCandidates: [GuideRestSupplement] = []
        for point in guideRestPoints {
            guard Self.isFacilityLabel(point.name) else { continue }
            let base = Self.baseName(point.name)
            let directionName = Self.normalizeDirection(Self.direction(point.name))
            let projection = polyline.project(lat: point.latitude, lon: point.longitude)
            guard projection.offsetM <= 200 else { continue }
            let site = RestAreaSupport.Site(name: point.name, direction: directionName)
            // 도로공사 시설이 이미 확인됐거나 거부된 경우, 안내 문구로 다시 생성하지 않는다.
            // 동일 이름이 다른 위치에 있으면 거리/경로 길이 검사를 통해 별개 시설로 유지한다.
            let hasCatalogueSite = catalog.contains { area in
                guard Self.baseName(area.name) == base else { return false }
                let distance = GeoMath.distanceM(lat1: point.latitude, lon1: point.longitude,
                                                 lat2: area.latitude, lon2: area.longitude)
                guard distance <= 250 else { return false }
                let otherAlong = polyline.project(lat: area.latitude, lon: area.longitude).alongM
                // 반대 방면 공식 시설이더라도 단순 guide 폴백으로 되살리지 않는다.
                return abs(projection.alongM - otherAlong) <= 300
            }
            guard !hasCatalogueSite, !verified.contains(where: { seed in
                RestAreaSupport.equivalent(site, Self.site(seed),
                    spatialM: GeoMath.distanceM(lat1: point.latitude, lon1: point.longitude,
                                                lat2: seed.latitude, lon2: seed.longitude),
                    alongM: abs(projection.alongM - seed.alongM))
            }) else { continue }
            if supplementCandidates.contains(where: { other in
                RestAreaSupport.equivalent(site,
                    .init(name: other.point.name, direction: other.directionName),
                    spatialM: GeoMath.distanceM(lat1: point.latitude, lon1: point.longitude,
                                                lat2: other.point.latitude, lon2: other.point.longitude),
                    alongM: abs(projection.alongM - other.alongM))
            }) { continue }
            let id = "guide:\(base)|\(directionName)|\(supplementCandidates.count)"
            let side = Self.signedOffsetM(polyline: polyline, lat: point.latitude, lon: point.longitude)
            supplementCandidates.append(GuideRestSupplement(id: id, point: point, base: base,
                                                            directionName: directionName,
                                                            alongM: projection.alongM, side: side))
        }
        supplementCandidates = Array(supplementCandidates.sorted { $0.alongM < $1.alongM }.prefix(30))
        let supplementChecksNeeded = Array(supplementCandidates.filter { $0.side > 20 }.prefix(4))
        var supplementChecks: [String: EntryCheck] = [:]
        if !supplementChecksNeeded.isEmpty {
            let checks = await withTaskGroup(of: (String, EntryCheckObservation).self) { group -> [(String, EntryCheckObservation)] in
                for item in supplementChecksNeeded {
                    let id = item.id
                    let alongM = item.alongM
                    let lat = item.point.latitude
                    let lon = item.point.longitude
                    group.addTask {
                        (id, await Self.entryCheck(polyline: polyline, alongM: alongM,
                                                   lat: lat, lon: lon, kakaoKey: kakaoKey))
                    }
                }
                var collected: [(String, EntryCheckObservation)] = []
                for await item in group { collected.append(item) }
                return collected
            }
            for (id, result) in checks {
                supplementChecks[id] = result.check
                if let diagnostic = result.diagnostic { entryDiagnostics[diagnostic, default: 0] += 1 }
            }
        }
        guard generation == self.generation else { return }
        var supplemented = 0
        for item in supplementCandidates {
            let id = item.id
            if item.side > 20, supplementChecks[id] != .ok { continue }
            // 명칭·근접·진행 방향을 함께 대조한 별도 후보이며 진입 지점은 미확인이다.
            let seed = RestAreaSeed(id: id, name: item.point.name,
                                    latitude: item.point.latitude, longitude: item.point.longitude,
                                    alongM: item.alongM, routeName: "",
                                    directionName: item.directionName, hasVerifiedEntry: false)
            verified.append(seed)
            supplemented += 1
        }
        verified.sort { $0.alongM < $1.alongM }
        guard generation == self.generation else { return }
        seeds = verified
        reprojectResult(from: polyline)
        refreshChargerMapping()
        for index in seeds.indices { seeds[index].chargers = matchChargers(for: seeds[index]) }
        restSearchComplete = catalogNote.isEmpty && !checkResults.values.contains(.inconclusive)
            && !supplementChecks.values.contains(.inconclusive)
        note = noteText()
        if !entryDiagnostics.isEmpty {
            let summary = entryDiagnostics.keys.sorted().map { key in "\(key) ×\(entryDiagnostics[key] ?? 0)" }.joined(separator: " · ")
            onLog?("진단: 카카오 REST 휴게소 진입 대조 · " + summary)
        }
        onLog?("진단: 휴게소 방면 검증 · 후보 \(candidates.count)곳 · 경유지 대조 \(checkIndices.count)곳 · 민자 보충 \(supplemented)곳 · 표시 \(verified.count)곳")
        publish()
    }

    /// 도로공사 목록이 없을 때 카카오 안내 문구의 휴게소 지점을 표시용 씨앗으로 바꾼다.
    /// 같은 본체명·방면은 한 번만 담는다.
    nonisolated private static func guideRestAreaSeeds(from points: [RouteRestPoint],
                                                        polyline: RoutePolyline) -> [RestAreaSeed] {
        var result: [RestAreaSeed] = []
        for point in points {
            guard isFacilityLabel(point.name) else { continue }
            let base = baseName(point.name)
            guard !base.isEmpty else { continue }
            let directionName = normalizeDirection(direction(point.name))
            let projection = polyline.project(lat: point.latitude, lon: point.longitude)
            guard projection.offsetM <= 200,
                  signedOffsetM(polyline: polyline, lat: point.latitude, lon: point.longitude) <= 20 else { continue }
            let alongM = projection.alongM
            let site = RestAreaSupport.Site(name: point.name, direction: directionName)
            if result.contains(where: { seed in
                RestAreaSupport.equivalent(site, Self.site(seed),
                    spatialM: GeoMath.distanceM(lat1: point.latitude, lon1: point.longitude,
                                                lat2: seed.latitude, lon2: seed.longitude),
                    alongM: abs(alongM - seed.alongM))
            }) { continue }
            let id = "guide:\(base)|\(directionName)|\(result.count)"
            result.append(RestAreaSeed(id: id, name: point.name,
                                       latitude: point.latitude, longitude: point.longitude,
                                       alongM: alongM, routeName: "", directionName: directionName,
                                       hasVerifiedEntry: false))
        }
        return result.sorted { $0.alongM < $1.alongM }
    }

    /// 비동기 검증 동안 같은 방향 경로의 시작점이 전진했어도 예전 길이로 표시하지 않는다.
    private func reprojectResult(from original: RoutePolyline) {
        guard let current = currentPolyline, !seeds.isEmpty else { return }
        let start = current.points.first.map { original.project(lat: $0.lat, lon: $0.lon).alongM }
        reprojectSeeds(onto: current, previousStart: start)
    }

    /// 노선·방면·우측통행 판정만으로 정방향이 확실하면 false다.
    /// 카카오 안내 문구가 정방향 통과 지점으로 포함하고 진행 방향 오른쪽·중앙(side <= 20)이면
    /// 양방향 통합형이라도 경유지 대조 없이 신뢰한다. 양방향이거나(안내 문구가 없을 때),
    /// 안내 문구가 없는데 좌우가 애매한 후보(side >= -20)이거나, 안내 문구가 정방향인데
    /// 진행 방향 왼쪽(20m 초과)인 예외만 카카오 경유지로 대조한다.
    nonisolated private static func needsEntryCheck(side: Double, guide: Bool, bothWays: Bool) -> Bool {
        if guide && side <= 20 { return false }
        if bothWays { return true }
        if guide { return side > 20 }
        return side >= -20
    }

    /// 카카오 길찾기 안내 지점에 이 휴게소가 포함되는지.
    /// 안내 지점 이름에 방면이 적혀 있으면(예: "기흥휴게소(부산방향)") 방면까지 맞아야 한다.
    /// 방면이 없는 이름(예: "기흥휴게소")은 진행 방향 오른쪽·중앙(side <= 20)에 있는
    /// 휴게소일 때만 정방향 통과 지점으로 본다(왼쪽은 반대 방면일 수 있어 제외).
    nonisolated private static func guideIncludes(point: RouteRestPoint, area: ExRestArea,
                                                  alongM: Double, side: Double, polyline: RoutePolyline) -> Bool {
        guard isFacilityLabel(point.name), baseName(point.name) == baseName(area.name),
              GeoMath.distanceM(lat1: point.latitude, lon1: point.longitude,
                                lat2: area.latitude, lon2: area.longitude) <= 350 else { return false }
        let projection = polyline.project(lat: point.latitude, lon: point.longitude)
        guard abs(projection.alongM - alongM) <= 400 else { return false }
        let directionName = direction(point.name)
        if !directionName.isEmpty { return directionName == normalizeDirection(area.directionName) }
        return side <= 20
    }

    nonisolated private static func isFacilityLabel(_ name: String) -> Bool {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains("휴게소") || text.contains("졸음쉼터") else { return false }
        // 이름 대신 회전/진출입 안내 문구가 들어온 경우는 실제 시설로 해석하지 않는다.
        return !["진입", "진출", "출구", "직진", "좌회전", "우회전", "유턴", "지나서", "에서"].contains(where: { text.contains($0) })
    }

    nonisolated private static func site(_ area: ExRestArea) -> RestAreaSupport.Site {
        .init(name: area.name, route: area.routeName,
              direction: area.upDown.contains("양") ? "양" : area.directionName,
              officialCode: area.stdRestCd, serviceCode: area.serviceAreaCode)
    }

    nonisolated private static func site(_ seed: RestAreaSeed) -> RestAreaSupport.Site {
        .init(name: seed.name, route: seed.routeName, direction: seed.directionName,
              officialCode: seed.id.hasPrefix("guide:") ? "" : seed.id, serviceCode: seed.serviceCode)
    }

    /// 경로 진행 방향 기준 부호 있는 거리. 오른쪽이면 음수, 왼쪽이면 양수.
    nonisolated private static func signedOffsetM(polyline: RoutePolyline, lat: Double, lon: Double) -> Double {
        let metersPerDegLat = 111_320.0
        let metersPerDegLon = 111_320.0 * cos(lat * .pi / 180)
        var best = Double.greatestFiniteMagnitude
        var bestSigned = 0.0
        for index in 1..<max(1, polyline.points.count) {
            let a = polyline.points[index - 1]
            let b = polyline.points[index]
            let ax = (a.lon - lon) * metersPerDegLon, ay = (a.lat - lat) * metersPerDegLat
            let bx = (b.lon - lon) * metersPerDegLon, by = (b.lat - lat) * metersPerDegLat
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            var t = 0.0
            if lengthSquared > 0 { t = max(0, min(1, -(ax * dx + ay * dy) / lengthSquared)) }
            let px = ax + dx * t, py = ay + dy * t
            let offset = (px * px + py * py).squareRoot()
            if offset < best {
                best = offset
                // 진행 벡터 × (후보→투영점 반대) 부호로 좌우를 가른다.
                let cross = dx * (-py) - dy * (-px)
                bestSigned = cross >= 0 ? offset : -offset
            }
        }
        return bestSigned
    }

    /// 후보 앞뒤 3km 지점 사이를 후보 경유로 길찾기해, 진입이 정방향인지 대조한다.
    /// 반대 방면이면 다음 나들목까지 갔다 돌아오는 우회가 경로에 드러난다.
    nonisolated private static func entryCheck(polyline: RoutePolyline, alongM: Double,
                                               lat: Double, lon: Double,
                                               kakaoKey: String) async -> EntryCheckObservation {
        let key = kakaoKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return EntryCheckObservation(check: .inconclusive, diagnostic: "REST 키 없음") }
        let originAlong = max(0, alongM - 3000)
        let destAlong = min(polyline.totalM, alongM + 3000)
        guard alongM - originAlong > 500, destAlong - alongM > 500 else { return EntryCheckObservation(check: .inconclusive) }
        let origin = polyline.point(at: originAlong)
        let destination = polyline.point(at: destAlong)
        var components = URLComponents(string: "https://apis-navi.kakaomobility.com/v1/directions")
        components?.queryItems = [
            URLQueryItem(name: "origin", value: "\(origin.lon),\(origin.lat)"),
            URLQueryItem(name: "destination", value: "\(destination.lon),\(destination.lat)"),
            URLQueryItem(name: "waypoints", value: "\(lon),\(lat)"),
            URLQueryItem(name: "priority", value: "RECOMMEND"),
            URLQueryItem(name: "summary", value: "false"),
        ]
        guard let url = components?.url else { return EntryCheckObservation(check: .inconclusive, diagnostic: "요청 주소 생성 실패") }
        var request = URLRequest(url: url)
        request.setValue("KakaoAK \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            guard status == 200 else {
                return EntryCheckObservation(check: .inconclusive,
                    diagnostic: ProviderDiagnostics.http(status, kakaoData: body))
            }
            data = body
        } catch {
            return EntryCheckObservation(check: .inconclusive, diagnostic: ProviderDiagnostics.transport(error))
        }
        let parsed = ProviderDiagnostics.kakaoRoute(data)
        guard let route = parsed.route else {
            return EntryCheckObservation(check: .inconclusive, diagnostic: parsed.diagnostic)
        }
        guard let summary = route["summary"] as? [String: Any],
              let total = (summary["distance"] as? NSNumber)?.doubleValue,
              total.isFinite, total > 0,
              let sections = route["sections"] as? [[String: Any]], sections.count >= 2 else {
            return EntryCheckObservation(check: .inconclusive, diagnostic: "경로 본문 불완전")
        }
        func alongRange(_ section: [String: Any]) -> (min: Double, max: Double)? {
            guard let roads = section["roads"] as? [[String: Any]] else { return nil }
            var low = Double.greatestFiniteMagnitude, high = -Double.greatestFiniteMagnitude
            for road in roads {
                guard let vertexes = road["vertexes"] as? [Any] else { continue }
                var index = 0
                while index + 1 < vertexes.count {
                    if let x = (vertexes[index] as? NSNumber)?.doubleValue,
                       let y = (vertexes[index + 1] as? NSNumber)?.doubleValue {
                        let along = polyline.project(lat: y, lon: x).alongM
                        low = min(low, along); high = max(high, along)
                    }
                    index += 2
                }
            }
            return high >= low ? (low, high) : nil
        }
        guard let first = alongRange(sections[0]),
              let second = alongRange(sections[sections.count - 1]) else { return EntryCheckObservation(check: .inconclusive) }
        let span = destAlong - originAlong
        if total > span * 1.8 + 2000 || first.max > alongM + 2500 || second.min < alongM - 2500 {
            return EntryCheckObservation(check: .bad)
        }
        if total <= span * 1.4 + 1200, first.max <= alongM + 1000, second.min >= alongM - 1000 {
            return EntryCheckObservation(check: .ok)
        }
        return EntryCheckObservation(check: .inconclusive)
    }

    /// 카카오 도로명(서해안고속도로)과 도로공사 노선명(서해안선)이 같은 노선인지.
    nonisolated private static func routeMatches(segments: [RouteRoadSegment], alongM: Double,
                                                 routeName: String) -> Bool {
        func normalize(_ name: String) -> String {
            var text = name.replacingOccurrences(of: " ", with: "")
            for suffix in ["고속도로", "고속국도", "자동차전용도로", "선"] where text.hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count))
                break
            }
            return text
        }
        let target = normalize(routeName)
        guard !target.isEmpty else { return false }
        // 후보 위치를 지나는 구간과 그 앞뒤 구간에서 노선명을 찾는다.
        return segments.contains { segment in
            segment.startAlongM - 1500 <= alongM && alongM <= segment.endAlongM + 1500
                && normalize(segment.name) == target
        }
    }

    // MARK: 도로공사 휴게소 목록

    private static var catalogCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ex-rest-catalog-v1.json")
    }

    /// 도로공사 휴게소 목록을 받아 온다. 7일 캐시를 쓰고, 조회가 실패하면
    /// 캐시가 있을 때만 그걸로 버틴다(안내 문구에 캐시 기준임을 밝힌다).
    private func loadCatalog(exDataKey: String, generation: Int) async -> [ExRestArea]? {
        let key = exDataKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var cached: CachedCatalog?
        if let url = Self.catalogCacheURL, let data = try? Data(contentsOf: url) {
            cached = try? JSONDecoder().decode(CachedCatalog.self, from: data)
        }
        if cached?.areas.isEmpty == true { cached = nil }
        if let cached, Date().timeIntervalSince(cached.savedAt) < 7 * 24 * 3600 {
            catalogNote = ""
            return cached.areas
        }
        guard !key.isEmpty else {
            catalogNote = "휴게소 방면 확인용 도로공사 키가 필요해요 · 설정에서 등록"
            return cached?.areas
        }
        guard catalogRetry.canAttempt(key: key, delay: 120) else {
            catalogNote = cached == nil
                ? "휴게소 방면 정보 조회 대기 중 · 상태 미확인"
                : "휴게소 방면 정보는 저장된 목록 기준이에요"
            return cached?.areas
        }
        let outcome = await Self.fetchCatalog(serviceKey: key)
        guard generation == self.generation else { return nil }
        let cacheState = cached.map { " · 저장 목록 \($0.areas.count)곳 (기존)" } ?? " · 저장 목록 없음"
        onLog?("진단: 도로공사 휴게소 목록 · \(outcome.diagnostic)" + (outcome.areas == nil ? cacheState : ""))

        if let areas = outcome.areas {
            catalogRetry.reset()
            catalogNote = ""
            if let url = Self.catalogCacheURL,
               let data = try? JSONEncoder().encode(CachedCatalog(savedAt: Date(), areas: areas)) {
                try? data.write(to: url, options: .atomic)
            }
            return areas
        }
        catalogRetry.markFailure(key: key)
        catalogNote = cached == nil
            ? "휴게소 방면 정보를 불러오지 못했어요 · 상태 미확인"
            : "휴게소 방면 정보는 저장된 목록 기준이에요"
        return cached?.areas
    }

    /// locationinfoRest(코드·노선·좌표) 전체 페이지와 hiwaySvarInfoList(상하행)를
    /// 모두 수집했을 때만 성공으로 본다. 일부만 받으면 실패로 처리한다.
    nonisolated private static func fetchCatalog(serviceKey: String)
        async -> (areas: [ExRestArea]?, diagnostic: String) {
        // 1) 위치 정보 전체 페이지
        var locationRows: [[String: String]] = []
        var totalCount: Int?
        var totalPages: Int?
        var page = 1
        while page <= 20 {
            let response = await exPayload(
                path: "locationinfo/locationinfoRest", key: serviceKey,
                query: [("numOfRows", "99"), ("pageNo", String(page))])
            guard let payload = response.payload else {
                return (nil, "위치 정보 \(page)페이지 조회 실패 · \(response.diagnostic) · 수집 \(locationRows.count)행")
            }
            if let known = totalCount, let next = payload.count, known != next {
                return (nil, "위치 정보 총행수 변경 · 부분 결과 폐기")
            }
            if let known = totalPages, let next = payload.pageSize, known != next {
                return (nil, "위치 정보 페이지 수 변경 · 부분 결과 폐기")
            }
            if totalCount == nil { totalCount = payload.count }
            if totalPages == nil { totalPages = payload.pageSize }
            locationRows.append(contentsOf: payload.list)
            if let totalPages, page >= totalPages { break }
            if payload.list.isEmpty { break }
            page += 1
        }
        guard ProviderDiagnostics.completeCatalogue(locationRows: locationRows.count,
              count: totalCount, lastPage: page, pages: totalPages) else {
            return (nil, "위치 정보 수집 불완전 · \(locationRows.count)/\(totalCount ?? -1)행")
        }
        // 2) 영업시설 정보(상하행 구분) 전체
        let response = await exPayload(path: "restinfo/hiwaySvarInfoList", key: serviceKey, query: [])
        guard let info = response.payload else {
            return (nil, "영업시설 정보 조회 실패 · \(response.diagnostic)")
        }
        guard ProviderDiagnostics.completeDirections(rows: info.list.count, count: info.count) else {
            return (nil, "영업시설 정보 수집 불완전 · \(info.list.count)/\(info.count ?? -1)행")
        }
        // 상하행은 영업부대시설코드(bsopAdtnlFcltCd)·휴게소코드(svarCd)로 연결한다.
        // 같은 코드에 서로 다른 상하행이 붙으면 방면을 확정할 수 없어 비워 둔다.
        var upDownByCode: [String: String] = [:]
        var ambiguous: Set<String> = []
        for row in info.list {
            let upDown = (row["gudClssNm"] ?? "").trimmingCharacters(in: .whitespaces)
            guard !upDown.isEmpty else { continue }
            for code in [row["bsopAdtnlFcltCd"] ?? "", row["svarCd"] ?? ""]
            where !code.isEmpty {
                if let existing = upDownByCode[code], existing != upDown {
                    ambiguous.insert(code)
                } else {
                    upDownByCode[code] = upDown
                }
            }
        }
        var areas: [ExRestArea] = []
        for row in locationRows {
            guard let stdRestCd = row["stdRestCd"], !stdRestCd.isEmpty,
                  let name = row["unitName"],
                  name.contains("휴게소") || name.contains("졸음쉼터"),
                  let lat = Double(row["yValue"] ?? ""), let lon = Double(row["xValue"] ?? ""),
                  lat != 0, lon != 0 else { continue }
            let serviceAreaCode = row["serviceAreaCode"] ?? ""
            var upDown = ""
            for code in [serviceAreaCode, stdRestCd] where !code.isEmpty {
                if ambiguous.contains(code) { upDown = ""; break }
                if let value = upDownByCode[code] { upDown = value; break }
            }
            areas.append(ExRestArea(
                stdRestCd: stdRestCd, serviceAreaCode: serviceAreaCode, name: name,
                routeNo: row["routeNo"] ?? "", routeName: row["routeName"] ?? "",
                latitude: lat, longitude: lon, upDown: upDown,
                directionName: direction(name)))
        }
        guard !areas.isEmpty else { return (nil, "휴게소 행 0개") }
        return (areas, "휴게소 \(areas.count)곳 · 위치 \(locationRows.count)행 · 영업시설 \(info.list.count)행")
    }

    /// 도로공사 OpenAPI 한 번 호출. code가 SUCCESS가 아니면 실패로 본다.
    /// 기본 User-Agent가 막히는 경우가 있어 앱 이름을 밝힌다.
    nonisolated private static func exPayload(path: String, key: String,
                                              query: [(String, String)])
        async -> (payload: ProviderDiagnostics.ExPayload?, diagnostic: String) {
        var components = URLComponents(string: "https://data.ex.co.kr/openapi/\(path)")
        components?.queryItems = [URLQueryItem(name: "key", value: key),
                                  URLQueryItem(name: "type", value: "json")]
            + query.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components?.url else { return (nil, "요청 주소 생성 실패") }
        var request = URLRequest(url: url)
        request.setValue("DriveLog", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            guard status == 200 else { return (nil, ProviderDiagnostics.http(status)) }
            return ProviderDiagnostics.ex(data)
        } catch {
            return (nil, ProviderDiagnostics.transport(error))
        }
    }

    // MARK: 공공데이터포털 충전기

    /// 04 DC콤보, 05 차데모+콤보, 06 차데모+AC3상+콤보, 08 콤보(완속), 10 콤보+NACS
    /// 09 NACS, 10 콤보+NACS
    /// (타입 번호는 한국환경공단 충전소 정보 안내 기준)

    private func fetchStationsIfNeeded(dataGoKrKey: String, generation: Int) async {
        let key = dataGoKrKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            note = noteText()
            publish()
            return
        }
        // 0.7.182: 경로에 휴게소가 없으면(seeds 비어 있음) 조회할 시도 코드도 없다.
        // '지역 코드를 못 구해 조회 보류'라는 오해 소지가 있는 진단과 불필요한 조회를 남기지 않는다.
        guard !seeds.isEmpty else { return }
        // 첫 표시는 캐시로 즉시 보여 주되, 1분이 지난 캐시는 경로를 불러올 때
        // 백그라운드에서 최신 조회로 교체한다. 오래된 캐시가 그대로 남지 않게 한다.
        // 캐시가 신선해도 이 경로의 시도가 조회 범위에 없으면 새로 받아야 한다.
        let needed = neededZcodes()
        let covered = needed.allSatisfy { stationsCoveredZcodes.contains($0) }
        let fresh = covered && !needed.isEmpty && needed.allSatisfy {
            !failedZcodes.contains($0) && (regionFetchedAt[$0].map { Date().timeIntervalSince($0) < 60 } ?? false)
        }
        guard !fresh, !statusRefreshing else {
            note = noteText()
            publish()
            return
        }
        lastStatusAttempt = Date()
        statusRefreshing = true
        let outcome = await Self.fetchStations(serviceKey: key, zcodes: needed)
        guard generation == self.generation else { return }
        statusRefreshing = false
        guard key == lastDataKey else { return }
        onLog?("진단: 충전기 조회(경로) · \(outcome.diagnostic)")
        applyFetchOutcome(outcome)
    }

    /// 조회 실패 시 펼침을 기다리지 않고 15초→30초→60초 간격으로 다시 시도한다.
    /// 성공하거나 경로가 끝나면 멈춘다. 정상 갱신 주기는 기존대로 1분이다.
    private func scheduleStatusRetry() {
        guard !lastDataKey.isEmpty, !seeds.isEmpty, RestAreaSupport.mayRetry(attempts: statusRetryCount) else { return }
        statusRetryTask?.cancel()
        let delay: UInt64 = statusRetryCount == 0 ? 15 : (statusRetryCount == 1 ? 30 : 60)
        statusRetryCount += 1
        let generation = self.generation
        onLog?("진단: 충전기 조회 재시도 예약 · \(delay)초 뒤 · \(statusRetryCount)번째")
        statusRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, let self, generation == self.generation else { return }
            self.refreshStatusesIfNeeded(dataGoKrKey: self.lastDataKey, force: true)
        }
    }

    /// 이 경로 휴게소들이 속한 시도 코드 목록. 하나도 못 구하면 조회를 보류한다.
    private func neededZcodes() -> [String] {
        Array(Set(seeds.compactMap { seedZcodes[$0.id] }).union(extraZcodes)).sorted()
    }

    /// 휴게소 좌표 → 시도 코드(zcode). 카카오 좌표→행정구역 변환을 쓰고,
    /// 캐시된 가까운 충전소의 zcode는 경계 보충용으로만 쓴다.
    private func resolveSeedZcodes() async {
        for seed in seeds where !seed.id.hasPrefix("guide:") && seedZcodes[seed.id] == nil {
            if let code = officialRegionCache[seed.id] { seedZcodes[seed.id] = code }
        }
        let missing = seeds.filter { seedZcodes[$0.id] == nil }
        for seed in seeds {
            for station in stations {
                guard let zcode = station.zcode,
                      GeoMath.distanceM(lat1: seed.latitude, lon1: seed.longitude,
                                        lat2: station.lat, lon2: station.lon) < 800 else { continue }
                extraZcodes.insert(zcode)
            }
        }
        // 캐시 충전소의 시도는 경계 보충용이지 휴게소 시도의 확정값은 아니다.
        guard !missing.isEmpty, !lastKakaoKey.isEmpty else { return }
        let apiKey = lastKakaoKey
        let requestGeneration = generation
        var resolved: [(String, RegionCodeObservation)] = []
        for start in stride(from: 0, to: missing.count, by: 4) {
            guard requestGeneration == generation, apiKey == lastKakaoKey else { return }
            let batch = Array(missing[start..<min(start + 4, missing.count)])
            let items = await withTaskGroup(of: (String, RegionCodeObservation).self) { group -> [(String, RegionCodeObservation)] in
                for seed in batch {
                    group.addTask {
                        (seed.id, await Self.regionZcode(lat: seed.latitude, lon: seed.longitude, apiKey: apiKey))
                    }
                }
                var collected: [(String, RegionCodeObservation)] = []
                for await item in group { collected.append(item) }
                return collected
            }
            resolved.append(contentsOf: items)
        }
        guard requestGeneration == generation, apiKey == lastKakaoKey else { return }
        var diagnostics: [String: Int] = [:]
        for (id, result) in resolved {
            if let zcode = result.code {
                seedZcodes[id] = zcode
                if !id.hasPrefix("guide:") { officialRegionCache[id] = zcode }
            }
            if let diagnostic = result.diagnostic { diagnostics[diagnostic, default: 0] += 1 }
        }
        onLog?("진단: 카카오 REST 휴게소 지역 코드 · 휴게소 \(seeds.count)곳 · 확인 \(seedZcodes.count)곳")
        if !diagnostics.isEmpty {
            let summary = diagnostics.keys.sorted().map { key in "\(key) ×\(diagnostics[key] ?? 0)" }.joined(separator: " · ")
            onLog?("진단: 카카오 REST 지역 코드 오류 · " + summary)
        }
    }

    /// 카카오 좌표→행정구역 변환에서 시도 코드(행정구역코드 앞 2자리)만 뽑는다.
    nonisolated private static func regionZcode(lat: Double, lon: Double, apiKey: String) async -> RegionCodeObservation {
        var components = URLComponents(string: "https://dapi.kakao.com/v2/local/geo/coord2regioncode.json")
        components?.queryItems = [
            URLQueryItem(name: "x", value: String(lon)),
            URLQueryItem(name: "y", value: String(lat)),
        ]
        guard let url = components?.url else { return RegionCodeObservation(code: nil, diagnostic: "요청 주소 생성 실패") }
        var request = URLRequest(url: url)
        request.setValue("KakaoAK \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            guard status == 200 else {
                return RegionCodeObservation(code: nil, diagnostic: ProviderDiagnostics.http(status, kakaoData: body))
            }
            data = body
        } catch {
            return RegionCodeObservation(code: nil, diagnostic: ProviderDiagnostics.transport(error))
        }
        guard let json = ProviderDiagnostics.jsonObject(data),
              let documents = json["documents"] as? [[String: Any]] else {
            return RegionCodeObservation(code: nil, diagnostic: "지역 코드 응답 형식 오류")
        }
        // 법정동(B) 코드가 공공데이터 zcode와 같은 행정구역코드 체계다.
        let document = documents.first { ($0["region_type"] as? String) == "B" } ?? documents.first
        guard let code = document?["code"] as? String, code.count >= 2 else { return RegionCodeObservation(code: nil, diagnostic: "지역 코드 없음") }
        return RegionCodeObservation(code: String(code.prefix(2)))
    }

    /// 지역별 조회 결과를 기존 stations와 합친다. 성공한 지역만 새 값으로 바꾸고
    /// 조회 시각을 갱신한다. 실패한 지역은 옛 값을 남기되 상태 미확인으로 표시해,
    /// 옛 데이터를 새로 받은 것처럼 보여 주지 않는다.
    private func applyFetchOutcome(_ outcome: StationFetchOutcome) {
        failedZcodes.subtract(outcome.succeededZcodes)
        failedZcodes.formUnion(outcome.failedZcodes)
        guard let fetched = outcome.stations else {
            stationsFetchFailed = true
            applyChargers()
            scheduleStatusRetry()
            return
        }
        let succeeded = Set(outcome.succeededZcodes)
        var merged: [String: ChargerStation] = [:]
        for station in stations where station.zcode.map({ !succeeded.contains($0) }) ?? false {
            // Only replace regions that actually returned a complete response.
            merged[station.statId] = station
        }
        var fresh: [String: ChargerStation] = [:]
        for station in fetched {
            if let previous = fresh[station.statId] {
                fresh[station.statId] = Self.mergeStation(previous, station)
            } else { fresh[station.statId] = station }
        }
        for (id, station) in fresh { merged[id] = station }
        stations = Array(merged.values)
        let now = Date()
        stationsFetchedAt = now
        for zcode in outcome.succeededZcodes { regionFetchedAt[zcode] = now }
        stationsCoveredZcodes.formUnion(succeeded)
        saveStationCache()
        if outcome.failedZcodes.isEmpty {
            stationsFetchFailed = false
            statusRetryCount = 0
            statusRetryTask?.cancel()
        } else {
            stationsFetchFailed = true
            scheduleStatusRetry()
        }
        applyChargers()
    }

    private func applyChargers() {
        guard !seeds.isEmpty else {
            note = noteText()
            publish()
            return
        }
        refreshChargerMapping()
        var updated = seeds
        for index in updated.indices {
            updated[index].chargers = matchChargers(for: updated[index])
        }
        seeds = updated
        let matched = updated.filter { $0.chargers.hasAnyConnector }.count
        onLog?("진단: 충전기 대응표 · 충전소 \(stations.count)곳 · 휴게소 \(matched)/\(updated.count)곳에 기수 표시 · 대응표 \(chargerMapping.count)건")
        note = noteText()
        publish()
    }

    private func publish() {
        onUpdate?(seeds, note)
    }

    private func noteText() -> String {
        // 앱 카카오 경로 기준임을 항상 밝힌다. 차량 내비 경로와 다를 수 있다.
        // 도로공사 목록 없이 안내 문구만으로 찾은 경우에는 그 사실도 함께 남긴다.
        let basis = guideFallback
            ? "카카오 안내 문구 기준 · 앱 카카오 경로 기준"
            : "앱 카카오 경로 기준"
        if seeds.isEmpty {
            return catalogNote.isEmpty ? "정방향으로 확인된 휴게소가 없어요 · \(basis)" : catalogNote
        }
        if !hasDataKey { return "충전 상태 미확인 · 공공데이터 키 필요 · \(basis)" }
        let fetched = seeds.compactMap { $0.chargers.updatedAt }
        let formatter = Self.chargeClockFormatter
        if !failedZcodes.isDisjoint(with: neededZcodes()) {
            if let latest = fetched.max() {
                return "일부 지역 상태 미확인 · 마지막 조회 \(formatter.string(from: latest)) · \(basis)"
            }
            return "충전 상태 미확인 · \(basis)"
        }
        if let latest = fetched.max() {
            return "충전 조회 \(formatter.string(from: latest)) · \(basis)"
        }
        if stationsFetchFailed {
            return "충전 상태 미확인 · \(basis)"
        }
        return "대응이 확인된 충전기 정보가 없어요 · \(basis)"
    }

    // MARK: 충전기 ↔ 휴게소 대응표

    private static var mappingCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("rest-charger-mapping-v2.json")
    }

    private func loadChargerMappingIfNeeded() {
        guard !mappingLoaded else { return }
        mappingLoaded = true
        guard let url = Self.mappingCacheURL, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return }
        chargerMapping = decoded
    }

    private func saveChargerMapping() {
        guard let url = Self.mappingCacheURL,
              let data = try? JSONEncoder().encode(chargerMapping) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// 대응표에 새 항목을 넣는 검증. 이름·거리만으로는 부족하므로 모두 요구한다:
    /// 본체명 정확히 일치, 방면 지명 정규화 일치(양방향은 충전소 방면도 양방향/없음),
    /// 800m 이내, 그리고 같은 충전소를 다른 표시 휴게소가 함께 주장하지 않을 것.
    /// 양방향이 아닌 단일 방면 휴게소라도 충전소 이름에 방면이 없고 400m 이내이며
    /// 같은 본체명의 반대 방면 휴게소가 경로에 함께 없으면 매칭을 허용한다.
    /// 민자고속도로 휴게소("guide:" 씨앗, 0.7.130)는 도로공사 방면 정보가 없으므로,
    /// 같은 본체명·800m 이내에 더해 방면(이름 또는 진행 방향 쪽 좌우)까지 맞을 때만 붙인다.
    /// 하나라도 어긋나면 대응을 만들지 않고 기수를 숨긴다.
    private func refreshChargerMapping() {
        var claims: [String: Set<String>] = [:]
        var verified: [String: [String]] = [:]
        for seed in seeds {
            let base = Self.baseName(seed.name)
            var ids: [String] = []
            let seedDirection = Self.normalizeDirection(seed.directionName)
            let bothWays = seedDirection.isEmpty || seedDirection == "양"
            let isGuideSeed = seed.id.hasPrefix("guide:")
            let oppositeSeedExists = Self.hasOppositeDirectionSeed(seedID: seed.id, base: base,
                                                                    direction: seedDirection, in: seeds)
            for station in stations {
                guard Self.baseName(station.name) == base, !base.isEmpty else { continue }
                let stationDirection = Self.normalizeDirection(Self.direction(station.name))
                let distance = GeoMath.distanceM(lat1: seed.latitude, lon1: seed.longitude,
                                                 lat2: station.lat, lon2: station.lon)
                if isGuideSeed {
                    // 민자고속도로 휴게소("guide:" 씨앗): 같은 본체명·800m 이내에 더해,
                    // 양쪽에 방면 이름이 있으면 일치해야 하고, 한쪽이라도 방면 표기가 없으면
                    // 반대편(side > 20)이 아닌 진행 방향 쪽 충전소만 붙인다(0.7.130).
                    guard distance < 800 else { continue }
                    let stationSide = currentPolyline.map {
                        Self.signedOffsetM(polyline: $0, lat: station.lat, lon: station.lon)
                    }
                    let forwardSide = stationSide.map { $0 <= 20 } ?? false
                    let stationHasDirection = !stationDirection.isEmpty && stationDirection != "양"
                    if stationHasDirection, !bothWays {
                        guard stationDirection == seedDirection else { continue }
                    } else {
                        guard forwardSide else { continue }
                    }
                } else if bothWays {
                    guard stationDirection.isEmpty || stationDirection == "양" else { continue }
                    guard distance < 800 else { continue }
                } else if !stationDirection.isEmpty, stationDirection == seedDirection {
                    guard distance < 800 else { continue }
                } else if stationDirection.isEmpty, distance <= 400, !oppositeSeedExists {
                    // 방향 미상의 충전소도 경로 반대편에 있으면 연결하지 않는다.
                    guard let polyline = currentPolyline,
                          Self.signedOffsetM(polyline: polyline, lat: station.lat, lon: station.lon) <= 20 else { continue }
                } else {
                    continue
                }
                ids.append(station.statId)
                claims[station.statId, default: []].insert(seed.id)
            }
            if !ids.isEmpty { verified[seed.id] = ids.sorted() }
        }
        var changed = false
        for seed in seeds {
            // 충돌하거나 더는 검증되지 않은 이전 대응도 제거한다.
            let ids = verified[seed.id]
            let accepted = ids.flatMap { list in list.allSatisfy({ claims[$0]?.count == 1 }) ? list : nil }
            if chargerMapping[seed.id] != accepted {
                chargerMapping[seed.id] = accepted
                changed = true
            }
        }
        if changed { saveChargerMapping() }
    }

    /// 같은 본체명의 반대 방면 휴게소가 이 경로의 표시 목록에 함께 있는지.
    nonisolated private static func hasOppositeDirectionSeed(seedID: String, base: String,
                                                             direction: String,
                                                             in seeds: [RestAreaSeed]) -> Bool {
        guard !base.isEmpty else { return false }
        return seeds.contains { other in
            guard other.id != seedID, baseName(other.name) == base else { return false }
            let otherDirection = normalizeDirection(other.directionName)
            guard !otherDirection.isEmpty, otherDirection != "양" else { return false }
            return otherDirection != direction
        }
    }

    /// 기수는 대응표에 들어간 충전소 ID로만 붙인다. 대응이 없으면 숨긴다.
    private func matchChargers(for seed: RestAreaSeed) -> RestAreaChargers {
        let region = seedZcodes[seed.id]
        let regionFailed = region.map { failedZcodes.contains($0) } ?? stationsFetchFailed
        let fetchedAt = region.flatMap { regionFetchedAt[$0] }
            ?? (stationsCoveredZcodes.contains("*") ? regionFetchedAt["*"] : nil)
        guard let ids = chargerMapping[seed.id], !ids.isEmpty else {
            // 지역 목록을 받았어도 해당 시설에 대한 대응을 못 찾으면 없음이 아니다.
            return RestAreaChargers(dataAvailable: false, updatedAt: fetchedAt, isStale: regionFailed)
        }
        let pool = stations.filter { ids.contains($0.statId) }
        guard pool.count == ids.count else {
            return RestAreaChargers(dataAvailable: false, updatedAt: fetchedAt, isStale: regionFailed)
        }
        let stationRegions = Set(pool.compactMap { $0.zcode })
        let siteRegions = stationRegions.union(Set(region.map { [$0] } ?? []))
        let freshRegions = !siteRegions.isEmpty && siteRegions.allSatisfy { code in
            !failedZcodes.contains(code) && (regionFetchedAt[code].map { Date().timeIntervalSince($0) <= 120 } ?? false)
        }
        let stale = regionFailed || !freshRegions || !hasDataKey
        let units = pool.flatMap { Self.uniqueUnits($0.chargers) }
        let unknownType = units.contains { !RestAreaSupport.knownConnectorType($0.chgerType) }
        let partial = unknownType || units.contains { RestAreaSupport.knownConnectorType($0.chgerType)
            && (comboChargerTypes.contains($0.chgerType) || nacsChargerTypes.contains($0.chgerType))
            && RestAreaSupport.liveAvailability([$0.stat], stale: stale) == nil }
        return RestAreaChargers(
            nacs: Self.count(units, types: nacsChargerTypes, stale: stale),
            combo: Self.count(units, types: comboChargerTypes, stale: stale),
            brands: Self.brandChargers(units, stale: stale),
            dataAvailable: !units.isEmpty && !stale && !unknownType,
            updatedAt: fetchedAt,
            statusChangedAt: units.compactMap { Self.parseStatDate($0.statUpdDt) }.max(),
            isStale: stale,
            hasPartialStatus: partial)
    }

    /// 0.7.183: 백그라운드 호출도 있어 락으로 보호해 포매터를 재사용한다.
    nonisolated private static let statDateLock = NSLock()
    nonisolated private static let statDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter
    }()
    private static let chargeClockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    nonisolated private static func parseStatDate(_ text: String?) -> Date? {
        guard let text, text.count == 14 else { return nil }
        statDateLock.lock()
        defer { statDateLock.unlock() }
        return statDateFormatter.date(from: text)
    }

    /// 충전기를 운영사별로 묶어 화면용 목록으로 만든다.
    /// 정렬: NACS가 있는 브랜드 먼저 → 총 기수 많은 순 → 이름순.
    nonisolated private static func brandChargers(_ units: [ChargerUnit], stale: Bool = false) -> [RestAreaBrandChargers] {
        var buckets: [String: [ChargerUnit]] = [:]
        var order: [String] = []
        for unit in units {
            let name = (unit.brand ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.isEmpty ? "운영사 미확인" : name
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(unit)
        }
        var result: [RestAreaBrandChargers] = []
        for key in order {
            guard let group = buckets[key] else { continue }
            let nacs = count(group, types: nacsChargerTypes, stale: stale)
            let combo = count(group, types: comboChargerTypes, stale: stale)
            guard nacs != nil || combo != nil else { continue }
            result.append(RestAreaBrandChargers(brand: key, nacs: nacs, combo: combo))
        }
        result.sort { lhs, rhs in
            if lhs.hasNACS != rhs.hasNACS { return lhs.hasNACS }
            if lhs.total != rhs.total { return lhs.total > rhs.total }
            return lhs.brand.localizedStandardCompare(rhs.brand) == .orderedAscending
        }
        return result
    }

    /// 공공데이터 응답의 운영사 필드(bnm·busiNm·busiId)를 화면에 쓰는 짧은 이름으로 정리한다.
    /// 브라이트에너지파트너스는 "워터", 기후에너지환경부는 "환경부", 한국전력공사는 "한전",
    /// 현대엔지니어링·현대자동차는 "E-pit"(0.7.130).
    nonisolated static func brandName(bnm: String?, busiNm: String?, busiId: String?) -> String {
        let name = (bnm ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let busi = (busiNm ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let id = (busiId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if id == "BE" || name.contains("브라이트에너지") || busi.contains("브라이트에너지") { return "워터" }
        if id == "ME" || name.contains("환경부") || busi.contains("환경부") { return "환경부" }
        if id == "KP" || name.contains("한국전력") || busi.contains("한국전력") { return "한전" }
        if id == "HY" || id == "HEC"
            || name.contains("현대엔지니어링") || busi.contains("현대엔지니어링")
            || name.contains("현대자동차") || busi.contains("현대자동차") { return "E-pit" }
        if !name.isEmpty { return name }
        if !busi.isEmpty { return busi }
        return ""
    }

    nonisolated private static func count(_ units: [ChargerUnit], types: Set<Int>, stale: Bool = false) -> ChargerCount? {
        let matched = units.filter { types.contains($0.chgerType) }
        guard !matched.isEmpty else { return nil }
        return ChargerCount(available: RestAreaSupport.liveAvailability(matched.map { $0.stat }, stale: stale),
                            total: matched.count)
    }

    /// "입장휴게소(서울방향)" → "입장"
    nonisolated static func baseName(_ name: String) -> String { RestAreaSupport.baseName(name) }

    /// "입장휴게소(서울방향)" → "서울"
    nonisolated private static func direction(_ name: String) -> String {
        var text = name.replacingOccurrences(of: " ", with: "")
        if let open = text.firstIndex(of: "("),
           let close = text.lastIndex(of: ")"), open < close {
            text = String(text[text.index(after: open)..<close])
        } else if let range = text.range(of: "휴게소") {
            text = String(text[range.upperBound...])
            // 괄호 없이 붙은 꼬리는 방향 표시가 있을 때만 방면으로 본다.
            // "OO휴게소 E-pit" 같은 부속 명칭을 방면으로 오인하지 않는다.
            guard text.contains("방향") || text.contains("방면") else { return "" }
        } else {
            return ""
        }
        return normalizeDirection(text)
    }

    /// 방면 문자열 비교용 정규화. "방향"·"방면"·공백·괄호를 제거한다.
    /// 예: "서울방향", "(서울 방면)" → "서울"
    nonisolated private static func normalizeDirection(_ text: String) -> String {
        RestAreaSupport.normalizeDirection(text)
    }

    // MARK: 공공데이터 조회

    /// 경로 휴게소가 속한 시도(zcode)만 조회한다. 지역마다 따로 받아 한 지역이
    /// 실패해도 다른 지역 휴게소는 기수가 뜨게 한다. zcodes가 비면(지역 코드를
    /// 못 구한 경우) 기존 전국 조회로 fallback한다.
    nonisolated private static func fetchStations(serviceKey: String, zcodes: [String]) async -> StationFetchOutcome {
        guard !zcodes.isEmpty else {
            return StationFetchOutcome(stations: nil,
                                       diagnostic: "지역 코드를 못 구해 조회 보류 · 상태 미확인")
        }
        let outcomes = await withTaskGroup(of: (String, StationFetchOutcome).self) { group -> [(String, StationFetchOutcome)] in
            for zcode in zcodes {
                group.addTask { (zcode, await fetchStationsInRegion(serviceKey: serviceKey, zcode: zcode)) }
            }
            var collected: [(String, StationFetchOutcome)] = []
            for await item in group { collected.append(item) }
            return collected.sorted { $0.0 < $1.0 }
        }
        var stations: [ChargerStation] = []
        var succeeded: [String] = []
        var failed: [String] = []
        var details: [String] = []
        for (zcode, outcome) in outcomes {
            if let fetched = outcome.stations, !fetched.isEmpty {
                stations.append(contentsOf: fetched)
                succeeded.append(zcode)
            } else if outcome.stations != nil {
                // 그 시도의 고속도로 휴게소 충전기가 0곳인 정상 응답도 성공으로 본다.
                succeeded.append(zcode)
            } else {
                failed.append(zcode)
            }
            details.append("\(zcode): \(outcome.diagnostic)")
        }
        return StationFetchOutcome(
            stations: stations.isEmpty && succeeded.isEmpty ? nil : stations,
            diagnostic: "지역 조회 시도 \(zcodes.joined(separator: ",")) · 충전소 \(stations.count)곳"
                + (failed.isEmpty ? "" : " · 실패 시도 \(failed.joined(separator: ","))")
                + " · " + details.joined(separator: " / "),
            succeededZcodes: succeeded, failedZcodes: failed)
    }

    /// 한 지역의 전체 페이지를 다 수집했을 때만 성공이다. 중간 페이지가 실패하거나
    /// totalCount만큼 못 받으면 부분 결과를 버리고 지역 실패로 처리한다.
    nonisolated private static func fetchStationsInRegion(serviceKey: String, zcode: String?) async -> StationFetchOutcome {
        let trimmed = serviceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return StationFetchOutcome(stations: nil, diagnostic: "키 없음")
        }
        // 공공데이터포털은 인코딩된 키와 디코딩된 키를 모두 준다. %가 있으면 이미 인코딩된 키다.
        let key = trimmed.contains("%") ? (trimmed.removingPercentEncoding ?? trimmed) : trimmed
        var rows: [[String: String]] = []
        var totalCount: Int?
        var page = 1
        var lastDiagnostic = "응답 없음"
        while page <= 6 {
            var components = URLComponents(string: "https://apis.data.go.kr/B552584/EvCharger/getChargerInfo")
            components?.queryItems = [
                URLQueryItem(name: "serviceKey", value: key),
                URLQueryItem(name: "pageNo", value: String(page)),
                URLQueryItem(name: "numOfRows", value: "9999"),
                URLQueryItem(name: "dataType", value: "JSON"),
                // 고속도로 휴게소 충전소만 (C0 / C001)
                URLQueryItem(name: "kind", value: "C0"),
                URLQueryItem(name: "kindDetail", value: "C001"),
            ]
            if let zcode {
                components?.queryItems?.append(URLQueryItem(name: "zcode", value: zcode))
            }
            guard let url = components?.url else {
                return StationFetchOutcome(stations: nil, diagnostic: "URL 생성 실패")
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch {
                return StationFetchOutcome(
                    stations: nil,
                    diagnostic: "\(ProviderDiagnostics.transport(error)) · \(page)페이지 · 수집 \(rows.count)/\(totalCount ?? -1)행 · 부분 결과 폐기")
            }
            let status = (response as? HTTPURLResponse)?.statusCode
            guard let status, (200...299).contains(status) else {
                return StationFetchOutcome(stations: nil,
                    diagnostic: "\(ProviderDiagnostics.http(status)) · \(page)페이지 · 수집 \(rows.count)/\(totalCount ?? -1)행 · 부분 결과 폐기")
            }
            let payload = parsePayload(data)
            lastDiagnostic = payload.diagnostic
            guard let total = payload.totalCount else {
                return StationFetchOutcome(stations: nil,
                                           diagnostic: "\(lastDiagnostic) · totalCount 없음 · 수집 불완전")
            }
            // 서버가 kind 필터를 무시하면 전국 20만 건을 받게 된다.
            guard total <= 20_000 else {
                return StationFetchOutcome(stations: nil,
                                           diagnostic: "kind 필터 무시 의심 · totalCount=\(total)")
            }
            if let known = totalCount, known != total {
                return StationFetchOutcome(stations: nil,
                                           diagnostic: "조회 중 totalCount 변경 \(known)→\(total) · 수집 불완전")
            }
            totalCount = total
            // 응답에 구분 코드가 실려 있으면 한 번 더 걸러 둔다. 걸러진 행이 있으면
            // totalCount와 어긋나므로 수집 불완전으로 본다.
            let filtered = payload.rows.filter { row in
                guard let kind = row["kind"], let detail = row["kindDetail"] else { return true }
                return kind.uppercased() == "C0" && detail.uppercased() == "C001"
            }
            guard filtered.count == payload.rows.count else {
                return StationFetchOutcome(
                    stations: nil,
                    diagnostic: "\(lastDiagnostic) · kindDetail 불일치 행 \(payload.rows.count - filtered.count)개 · 수집 불완전")
            }
            rows.append(contentsOf: filtered)
            if rows.count >= total { break }
            guard !payload.rows.isEmpty else {
                return StationFetchOutcome(
                    stations: nil,
                    diagnostic: "\(lastDiagnostic) · 빈 페이지 · 수집 \(rows.count)/\(total)행 · 부분 결과 폐기")
            }
            page += 1
        }
        guard let totalCount, rows.count >= totalCount else {
            return StationFetchOutcome(
                stations: nil,
                diagnostic: "\(lastDiagnostic) · 수집 \(rows.count)/\(totalCount ?? -1)행 · 부분 결과 폐기")
        }
        let stations = stations(from: rows, defaultZcode: zcode)
        return StationFetchOutcome(
            stations: stations,
            diagnostic: "\(lastDiagnostic) · 전체 \(page)페이지 수집 \(rows.count)/\(totalCount)행 · 충전소 \(stations.count)곳")
    }

    nonisolated private static func parsePayload(_ data: Data)
        -> (rows: [[String: String]], totalCount: Int?, diagnostic: String) {
        if let object = try? JSONSerialization.jsonObject(with: data) {
            if let json = object as? [String: Any], let parsed = jsonPayload(json) {
                return parsed
            }
            // 실제 응답은 문서 구조(response.body.items.item)와 다를 수 있다.
            // statId를 가진 행 배열을 어디에 있든 찾아 쓴다.
            if let rows = findChargerRows(object), !rows.isEmpty {
                return (rows, findTotalCount(object), "정상 응답(구조 탐색) · 행 \(rows.count)")
            }
            return ([], findTotalCount(object),
                    "JSON 파싱 결과 0행 · \(data.count)바이트")
        }
        let xml = xmlPayload(data)
        return (xml.rows, xml.totalCount,
                xml.rows.isEmpty ? "JSON/XML 파싱 결과 0행 · \(data.count)바이트" : "XML 응답 · \(xml.rows.count)행")
    }

    nonisolated private static func jsonPayload(_ json: [String: Any])
        -> (rows: [[String: String]], totalCount: Int?, diagnostic: String)? {
        guard let response = json["response"] as? [String: Any] else { return nil }
        let header = response["header"] as? [String: Any]
        let resultCode = header?["resultCode"] as? String ?? ""
        if !resultCode.isEmpty, resultCode != "00", resultCode != "0" {
            // 정해진 숫자 코드만 기록한다. 본문 메시지는 개인정보/URL을 포함할 수 있다.
            let safeCode = Int(resultCode).flatMap { (-99999...99999).contains($0) ? String($0) : nil } ?? "미확인"
            return ([], nil, "API 오류 resultCode=\(safeCode)")
        }
        let body = response["body"] as? [String: Any]
        var total = (body?["totalCount"] as? NSNumber)?.intValue
        if total == nil {
            total = ((response["header"] as? [String: Any])?["totalCount"] as? NSNumber)?.intValue
        }
        if total == nil, let text = body?["totalCount"] as? String {
            total = Int(text)
        }
        var raw: [Any] = []
        if let list = body?["items"] as? [Any] {
            raw = list
        } else if let items = body?["items"] as? [String: Any] {
            if let list = items["item"] as? [Any] {
                raw = list
            } else if let single = items["item"] as? [String: Any] {
                raw = [single]
            }
        }
        guard !raw.isEmpty || total != nil else { return nil }
        let rows = raw.compactMap { element -> [String: String]? in
            guard let dictionary = element as? [String: Any] else { return nil }
            var row: [String: String] = [:]
            for (key, value) in dictionary {
                if let string = value as? String {
                    row[key] = string
                } else if let number = value as? NSNumber {
                    row[key] = number.stringValue
                }
            }
            return row.isEmpty ? nil : row
        }
        return (rows, total, "정상 응답 · resultCode=\(resultCode.isEmpty ? "-" : resultCode) · totalCount=\(total.map(String.init) ?? "-")")
    }

    /// JSON 어디에 있든 statId를 가진 객체 배열을 행으로 바꾼다.
    nonisolated private static func findChargerRows(_ object: Any) -> [[String: String]]? {
        if let list = object as? [Any] {
            let dicts = list.compactMap { $0 as? [String: Any] }
            if dicts.count == list.count, !dicts.isEmpty,
               dicts.contains(where: { $0["statId"] != nil }) {
                return dicts.map { dictionary in
                    var row: [String: String] = [:]
                    for (key, value) in dictionary {
                        if let string = value as? String { row[key] = string }
                        else if let number = value as? NSNumber { row[key] = number.stringValue }
                    }
                    return row
                }
            }
            for element in list {
                if let rows = findChargerRows(element) { return rows }
            }
        } else if let dictionary = object as? [String: Any] {
            for value in dictionary.values {
                if let rows = findChargerRows(value) { return rows }
            }
        }
        return nil
    }

    nonisolated private static func findTotalCount(_ object: Any) -> Int? {
        if let dictionary = object as? [String: Any] {
            if let number = dictionary["totalCount"] as? NSNumber { return number.intValue }
            if let text = dictionary["totalCount"] as? String, let value = Int(text) { return value }
            for value in dictionary.values {
                if let found = findTotalCount(value) { return found }
            }
        } else if let list = object as? [Any] {
            for element in list {
                if let found = findTotalCount(element) { return found }
            }
        }
        return nil
    }

    nonisolated private static func xmlPayload(_ data: Data) -> (rows: [[String: String]], totalCount: Int?) {
        let delegate = ItemXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return (delegate.rows, delegate.totalCount)
    }

    /// 충전기 행 → 충전소 단위 묶음.
    nonisolated private static func stations(from rows: [[String: String]], defaultZcode: String?) -> [ChargerStation] {
        var byId: [String: ChargerStation] = [:]
        for row in rows {
            if (row["delYn"] ?? "N").uppercased() == "Y" { continue }
            guard let statId = row["statId"], !statId.isEmpty else { continue }
            guard let lat = Double(row["lat"] ?? ""), let lon = Double(row["lng"] ?? ""),
                  lat != 0, lon != 0 else { continue }
            let name = row["statNm"] ?? ""
            let type = Int(row["chgerType"] ?? "") ?? 0
            let stat = Int(row["stat"] ?? "") ?? 9
            let chgerId = (row["chgerId"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // 운영사: bnm(기관명) 우선, 없으면 busiNm(사업자명). busiId는 위 세 곳의 약어.
            let brand = brandName(bnm: row["bnm"], busiNm: row["busiNm"], busiId: row["busiId"])
            let rowZcode = (row["zcode"] ?? "").trimmingCharacters(in: .whitespaces)
            var station = byId[statId] ?? ChargerStation(statId: statId, name: name,
                                                         lat: lat, lon: lon, chargers: [],
                                                         zcode: rowZcode.isEmpty ? defaultZcode : rowZcode)
            station.chargers.append(ChargerUnit(chgerId: chgerId, chgerType: type, stat: stat,
                                                brand: brand, statUpdDt: row["statUpdDt"]))
            byId[statId] = station
        }
        return byId.values.map { station in
            var updated = station
            updated.chargers = uniqueUnits(station.chargers)
            return updated
        }
    }

    /// statId 안에서 chgerId는 충전기 식별자. 중복 페이지/지역에서 같은 ID를
    /// 받더라도 한 기만 세고 서로 다른 상태는 최신 시각, 동시 충돌은 미확인으로 처리한다.
    nonisolated private static func uniqueUnits(_ units: [ChargerUnit]) -> [ChargerUnit] {
        let normalized = units.map { unit -> ChargerUnit in
            var value = unit
            if value.chgerId.isEmpty { value.chgerType = 0; value.stat = 9 }
            return value
        }
        let byId = RestAreaSupport.uniqueRows(normalized, key: { $0.chgerId }) { old, unit in
            let oldDate = old.statUpdDt ?? "", newDate = unit.statUpdDt ?? ""
            var newest = newDate.count == 14 && oldDate.count == 14 && newDate > oldDate ? unit : old
            newest.stat = RestAreaSupport.coalescedStatus(lhs: old.stat, lhsDate: old.statUpdDt,
                                                         rhs: unit.stat, rhsDate: unit.statUpdDt)
            if old.chgerType != unit.chgerType { newest.chgerType = 0 }
            return newest
        }
        return byId.values.sorted { $0.chgerId < $1.chgerId }
    }

    nonisolated private static func mergeStation(_ lhs: ChargerStation, _ rhs: ChargerStation) -> ChargerStation {
        var combined = lhs
        combined.chargers = uniqueUnits(lhs.chargers + rhs.chargers)
        if combined.zcode == nil { combined.zcode = rhs.zcode }
        return combined
    }

    /// 캐시 파일 이름. 지역별 조회 시각이 붙은 0.7.92부터 v3로 올려, 예전 파일과 섞이지 않게 한다.
    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("highway-rest-chargers-v3.json")
    }

    private func saveStationCache() {
        guard let url = Self.cacheURL else { return }
        let payload = CachedStations(savedAt: stationsFetchedAt, stations: stations,
                                     regionFetchedAt: regionFetchedAt)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func loadStationCacheIfNeeded() {
        guard !cacheLoaded else { return }
        cacheLoaded = true
        guard let url = Self.cacheURL, let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(CachedStations.self, from: data) else { return }
        // 브랜드 정보가 빈 예전 캐시면 쓰지 않고, 다음 조회에서 새로 받아 채운다.
        let hasBrands = payload.stations.allSatisfy { station in
            !station.chargers.isEmpty && station.chargers.allSatisfy { $0.brand != nil }
        }
        guard hasBrands else { return }
        stations = payload.stations.map { station in
            var updated = station
            updated.chargers = Self.uniqueUnits(station.chargers)
            return updated
        }
        stationsFetchedAt = payload.savedAt
        regionFetchedAt = payload.regionFetchedAt
        stationsCoveredZcodes = Set(payload.regionFetchedAt.keys)
    }
}
