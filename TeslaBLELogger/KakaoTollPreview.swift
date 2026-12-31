import Foundation
import CoreLocation
#if canImport(KNSDK)
import KNSDK
#endif

/// Quote on independently verified path. Never a payment record.
struct KakaoTollEstimate {
    struct Gate {
        let name: String
        let electricWon: Int
        let standardWon: Int?
        let verifiedNational: Bool

        func currentPolicyWon(at date: Date) -> Int? {
            guard let standardWon else { return nil }
            return NationalEVTollPolicy.gateEstimate(.init(standardWon: standardWon,
                sdkEVWon: electricWon, verifiedNational: verifiedNational), at: date)
        }
    }
    let electricWon: Int
    let standardWon: Int?
    let gates: [Gate]
    let standardIssue: String?
    let baselineMatches: Bool

    func policy(at date: Date) -> NationalEVTollPolicy.Estimate {
        let values = gates.compactMap { gate -> NationalEVTollPolicy.Gate? in
            guard let standard = gate.standardWon else { return nil }
            return .init(standardWon: standard, sdkEVWon: gate.electricWon, verifiedNational: gate.verifiedNational)
        }
        // Unmatched gate lists cannot masquerade as a complete set.
        let complete = values.count == gates.count
        let result = NationalEVTollPolicy.evaluate(standard: complete ? standardWon : nil,
            electric: electricWon, gates: values, at: date)
        let oldTotal = standardWon.map { NationalEVTollPolicy.resembles2026(standard: $0, ev: electricWon, at: date) } == true
        return .init(currentWon: baselineMatches ? result.currentWon : nil, confirmedGateCount: result.confirmedGateCount,
                     chargeCount: gates.filter { $0.electricWon > 0 || ($0.standardWon ?? 0) > 0 }.count,
                     suspectedOldRate: result.suspectedOldRate || oldTotal)
    }
}

/// Deliberately sanitized failure reason, no raw routes, coordinates or credentials.
enum TollPreviewFailure: Error, Equatable {
    case missingKey, sdkNotReady, sdkBusy, initError(Int), invalidRoute, tooManyStops
    case tripError(Int), routeError(Int), timeout, emptyRoutes, coordinatesUnsupported
    case routeMismatch, waypointMismatch, tollConflict, priceUnavailable, comparisonUnverified, cancelled

    var message: String {
        switch self {
        case .missingKey: return "카카오 네이티브 키 없음"
        case .sdkNotReady: return "SDK 초기화 대기 초과"
        case .sdkBusy: return "이전 SDK 조회 처리 중"
        case .initError(let code): return "SDK 초기화 오류(\(code))"
        case .invalidRoute: return "원래 선택 경로 정보 부족"
        case .tooManyStops: return "SDK 경유지 개수 초과"
        case .tripError(let code): return "SDK 여정 생성 오류(\(code))"
        case .routeError(let code): return "SDK 경로 조회 오류(\(code))"
        case .timeout: return "SDK 응답 시간 초과"
        case .emptyRoutes: return "SDK 경로 응답 없음"
        case .coordinatesUnsupported: return "SDK 경로 좌표 형식 미확인"
        case .routeMismatch: return "선택 경로와 SDK 경로 불일치"
        case .waypointMismatch: return "SDK 경유지 순서 미확인"
        case .tollConflict: return "복수 SDK 경로 요금 불일치"
        case .priceUnavailable: return "SDK 요금 확인 불가"
        case .comparisonUnverified: return "동일 경로 일반차·요금소 대조 미완료"
        case .cancelled: return "조회 취소"
        }
    }

    var transient: Bool {
        switch self { case .sdkNotReady, .sdkBusy, .timeout, .cancelled: return true; default: return false }
    }
}

@MainActor
final class KakaoTollPreview {
    static let shared = KakaoTollPreview()
    private init() {}
    private var activeRequest: UUID?
    private var cancelledRequest: UUID?
    private var initializationToken: UUID?
    private var lastInitializationError: Int?
    private var lastInitializationAttempt = Date.distantPast

    private struct Catalog: Decodable { let gates: [NationalEVTollPolicy.CatalogGate] }
    private lazy var nationalCatalog: [NationalEVTollPolicy.CatalogGate] = {
        guard let url = Bundle.main.url(forResource: "NationalTollGates", withExtension: "json"),
              let data = try? Data(contentsOf: url), let catalog = try? JSONDecoder().decode(Catalog.self, from: data)
        else { return [] }
        return catalog.gates
    }()

    private struct QuoteGate {
        let name: String
        let amount: Int
        let x: Double
        let y: Double
        let geo: RouteGeometrySupport.Point
        let verifiedNational: Bool
    }
    private struct Quote {
        let total: Int
        let geometry: [RouteGeometrySupport.Point]
        let gates: [QuoteGate]
        let strict: Bool
    }

    /// At most 3 calls for a candidate: one alternative priority only after
    /// a geometry mismatch and only if a distinct exact route is verified.
    /// No sharedGuidance access, no vehicle or active-route mutation.
    func estimate(nativeKey: String, origin: CLLocationCoordinate2D, destination: DestinationPlace,
                  stops: [StopDraft], selected: [CLLocationCoordinate2D], free: Bool,
                  allowAlternative: Bool, baselineWon: Int?) async -> Result<KakaoTollEstimate, TollPreviewFailure> {
        #if canImport(KNSDK)
        guard !Task.isCancelled else { return .failure(.cancelled) }
        guard let geometry = Self.geometry(selected), CLLocationCoordinate2DIsValid(origin) else { return .failure(.invalidRoute) }
        guard stops.count <= 15 else { return .failure(.tooManyStops) }
        if let error = await ensureSDK(key: nativeKey) { return .failure(error) }
        guard !Task.isCancelled else { return .failure(.cancelled) }
        guard let sdk = KNSDK.sharedInstance(), KNMapIsInitialized(sdk), let fuel = KNCarFuel(rawValue: 4)
        else { return .failure(.sdkNotReady) }
        guard activeRequest == nil else { return .failure(.sdkBusy) }
        var priority: Int32 = 0
        var ev = await request(sdk: sdk, origin: origin, destination: destination,
            stops: stops, selected: geometry, free: free, priority: priority, fuel: fuel)
        let mayRetryAlternative: Bool
        switch ev {
        case .failure(.routeMismatch), .failure(.waypointMismatch): mayRetryAlternative = true
        default: mayRetryAlternative = false
        }
        if mayRetryAlternative, allowAlternative, !free, activeRequest == nil, !Task.isCancelled {
            priority = 1 // Time-priority alternative; exact selected geometry must still match.
            ev = await request(sdk: sdk, origin: origin, destination: destination,
                stops: stops, selected: geometry, free: free, priority: priority, fuel: fuel)
        }
        guard !Task.isCancelled else { return .failure(.cancelled) }
        guard case .success(let electric) = ev else {
            if case .failure(let error) = ev { return .failure(error) }
            return .failure(.priceUnavailable)
        }
        var normal: Quote?
        var standardIssue: String?
        if let standardFuel = KNCarFuel(rawValue: 0), activeRequest == nil {
            switch await request(sdk: sdk, origin: origin, destination: destination,
                     stops: stops, selected: geometry, free: free, priority: priority, fuel: standardFuel) {
            case .success(let quote):
                if RouteGeometrySupport.orderedTollGeometryMatches(electric.geometry, quote.geometry) {
                    normal = quote
                } else { standardIssue = TollPreviewFailure.comparisonUnverified.message }
            case .failure(let error): standardIssue = error.message
            }
        } else { standardIssue = TollPreviewFailure.sdkBusy.message }
        guard !Task.isCancelled else { return .failure(.cancelled) }
        let sameGateOrder = normal.map { candidate in
            !candidate.gates.isEmpty && candidate.gates.count == electric.gates.count &&
            zip(candidate.gates, electric.gates).allSatisfy { pair in
                !pair.0.name.isEmpty && NationalEVTollPolicy.normalizedGateName(pair.0.name) == NationalEVTollPolicy.normalizedGateName(pair.1.name) &&
                hypot(pair.0.x - pair.1.x, pair.0.y - pair.1.y) <= 25
            }
        } ?? false

        // Lenient cartographic sampling is NOT accepted alone. Require standard
        // aggregate equality, complete fuel gate identity, and all paid gate
        // positions on the selected line. Keep unknown if any evidence is missing.
        if !electric.strict || normal?.strict == false {
            guard let normal, baselineWon == normal.total, sameGateOrder,
                  !electric.gates.filter({ $0.amount > 0 }).isEmpty,
                  RouteGeometrySupport.distances(from: electric.gates.map(\.geo), to: geometry)
                      .allSatisfy({ $0 <= 50 }) else { return .failure(.comparisonUnverified) }
        }
        // SDK total exposed separately, but comparing discount requires matched
        // gate order where the route has positive charges.
        let comparisonSafe = electric.total == 0 && normal?.total == 0 || sameGateOrder
        // An exact whole-route standard quote remains useful to identify the
        // provider's old tariff, but is not a verified gate breakdown.
        let normalTotal = normal?.total
        // A raw SDK zero alone is ambiguous, not a free-route assertion.
        if electric.total == 0 && (baselineWon != 0 || normalTotal != 0) {
            return .failure(.priceUnavailable)
        }
        if !comparisonSafe && standardIssue == nil { standardIssue = TollPreviewFailure.comparisonUnverified.message }
        let gates = electric.gates.enumerated().map { index, item in
            KakaoTollEstimate.Gate(name: item.name, electricWon: item.amount,
                standardWon: sameGateOrder ? normal?.gates[index].amount : nil,
                verifiedNational: sameGateOrder && item.verifiedNational && normal?.gates[index].verifiedNational == true)
        }
        let baselineMatches = baselineWon != nil && baselineWon == normalTotal && sameGateOrder
        return .success(.init(electricWon: electric.total, standardWon: normalTotal, gates: gates,
                              standardIssue: standardIssue, baselineMatches: baselineMatches))
        #else
        return .failure(.sdkNotReady)
        #endif
    }

    private static func geometry(_ coordinates: [CLLocationCoordinate2D]) -> [RouteGeometrySupport.Point]? {
        guard coordinates.count >= 2, coordinates.allSatisfy({ CLLocationCoordinate2DIsValid($0) }) else { return nil }
        var along = 0.0
        return coordinates.enumerated().map { index, point in
            if index > 0 {
                let previous = coordinates[index - 1]
                along += CLLocation(latitude: previous.latitude, longitude: previous.longitude)
                    .distance(from: CLLocation(latitude: point.latitude, longitude: point.longitude))
            }
            return (lat: point.latitude, lon: point.longitude, alongM: along)
        }
    }

    #if canImport(KNSDK)
    private func ensureSDK(key rawKey: String) async -> TollPreviewFailure? {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sdk = KNSDK.sharedInstance() else { return .sdkNotReady }
        if KNMapIsInitialized(sdk) { return nil }
        guard !key.isEmpty else { return .missingKey }

        // Same initialization protocol as the Kakao map. Never start guidance.
        // Share the SDK init-state guard; do not reinitialize just because Naver
        // is displayed or the selected candidate changed.
        if !KNMapIsInitializing(sdk), initializationToken == nil,
           !KakaoSafetyService.shared.isRunning,
           Date().timeIntervalSince(lastInitializationAttempt) >= 30 {
            let token = UUID()
            initializationToken = token
            lastInitializationAttempt = Date()
            lastInitializationError = nil
            sdk.initialize(withAppKey: key,
                clientVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.8.39") { error in
                Task { @MainActor in
                    guard self.initializationToken == token else { return }
                    self.initializationToken = nil
                    if let error { self.lastInitializationError = Int(error.code) ?? -1 }
                    else { KakaoSafetyService.shared.noteInitializedExternally(key: key) }
                }
            }
        }
        for _ in 0..<48 {
            if Task.isCancelled { return .cancelled }
            if KNMapIsInitialized(sdk) { return nil }
            if let code = lastInitializationError, !KNMapIsInitializing(sdk) { return .initError(code) }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return .sdkNotReady
    }

    private func request(sdk: KNSDK, origin: CLLocationCoordinate2D, destination: DestinationPlace,
                         stops: [StopDraft], selected: [RouteGeometrySupport.Point],
                         free: Bool, priority: Int32, fuel: KNCarFuel) async -> Result<Quote, TollPreviewFailure> {
        guard !Task.isCancelled else { return .failure(.cancelled) }
        guard activeRequest == nil else { return .failure(.sdkBusy) }
        guard let carType = KNCarType(rawValue: 0) else { return .failure(.sdkNotReady) }
        let originKatec = sdk.convertWGS84ToKATEC(withLongitude: origin.longitude, latitude: origin.latitude)
        let start = KNPOI(name: "출발지", x: originKatec.x, y: originKatec.y)
        func poi(_ place: DestinationPlace) -> KNPOI {
            let pos = sdk.convertWGS84ToKATEC(withLongitude: place.longitude, latitude: place.latitude)
            return KNPOI(name: place.name, x: pos.x, y: pos.y, address: place.address)
        }
        let goal = poi(destination)
        let vias = stops.map { poi($0.place) }
        let token = UUID()
        activeRequest = token
        cancelledRequest = nil
        return await withTaskCancellationHandler(operation: {
          await withCheckedContinuation { (continuation: CheckedContinuation<Result<Quote, TollPreviewFailure>, Never>) in
            var resumed = false
            func finish(_ value: Result<Quote, TollPreviewFailure>) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: value)
            }
            // Deadline only concludes the UI request. Do not start a second SDK
            // request while the first is still in flight.
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                finish(.failure(.timeout))
            }
            sdk.makeTrip(withStart: start, goal: goal, vias: vias.isEmpty ? nil : vias) { error, trip in
                Task { @MainActor in
                    guard self.activeRequest == token else { finish(.failure(.cancelled)); return }
                    guard !resumed, self.cancelledRequest != token else {
                        self.activeRequest = nil; finish(.failure(.cancelled)); return
                    }
                    guard error == nil, let trip else {
                        self.activeRequest = nil; finish(.failure(.tripError(error.flatMap { Int($0.code) } ?? -1))); return
                    }
                    trip.routeConfig = KNRouteConfiguration(carType: carType, fuel: fuel, useHipass: true)
                    trip.useMultiRoute = true
                    KNPreviewRoute(trip, priority, free ? 4 : 0) { error, routes in
                        Task { @MainActor in
                            _ = trip
                            guard self.activeRequest == token else { finish(.failure(.cancelled)); return }
                            self.activeRequest = nil
                            guard !resumed, self.cancelledRequest != token else { finish(.failure(.cancelled)); return }
                            if let error { finish(.failure(.routeError(Int(error.code) ?? -1))); return }
                            guard let routes, !routes.isEmpty else { finish(.failure(.emptyRoutes)); return }
                            var matches: [Quote] = []
                            var failures: [TollPreviewFailure] = []
                            // SDK callback yields whole alternative routes, not portions to sum.
                            for route in routes {
                                let viaStatus = KNPreviewViaStatus(route, vias)
                                guard viaStatus >= 0 else { failures.append(.waypointMismatch); continue }
                                switch self.quote(route, selected: selected, sdk: sdk) {
                                case .success(let quote):
                                    // A missing SDK via lookup can still be accepted only
                                    // when the full ordered shape is strict and every
                                    // requested via lies on it. Never use this fallback
                                    // for lenient/cartographically corroborated paths.
                                    if viaStatus == 0 {
                                        let points: [RouteGeometrySupport.Point] = stops.map {
                                            (lat: $0.place.latitude, lon: $0.place.longitude, alongM: 0)
                                        }
                                        guard quote.strict, RouteGeometrySupport.distances(from: points, to: quote.geometry)
                                            .allSatisfy({ $0 <= 55 }) else {
                                            failures.append(.waypointMismatch); continue
                                        }
                                    }
                                    matches.append(quote)
                                case .failure(let reason): failures.append(reason)
                                }
                            }
                            let strict = matches.filter(\.strict)
                            let eligible = strict.isEmpty ? matches : strict
                            guard let first = eligible.first else {
                                finish(.failure(failures.contains(.routeMismatch) ? .routeMismatch :
                                    failures.first ?? .emptyRoutes)); return
                            }
                            guard eligible.allSatisfy({ $0.total == first.total }) else { finish(.failure(.tollConflict)); return }
                            finish(.success(first))
                        }
                    }
                }
            }
          }
        }, onCancel: {
            Task { @MainActor in
                if self.activeRequest == token { self.cancelledRequest = token }
            }
        })
    }

    private func quote(_ route: KNRoute, selected: [RouteGeometrySupport.Point], sdk: KNSDK) -> Result<Quote, TollPreviewFailure> {
        var coordinates: [CLLocationCoordinate2D] = []
        for item in route.routePolylineWGS84() {
            if let dictionary = item as? [String: Any],
               let lon = (dictionary["x"] as? NSNumber)?.doubleValue,
               let lat = (dictionary["y"] as? NSNumber)?.doubleValue {
                coordinates.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
                continue
            }
            guard let value = item as? NSValue else { return .failure(.coordinatesUnsupported) }
            var point = DoublePointMake(0, 0)
            guard KNPreviewDecodeWGS84(value, &point) else { return .failure(.coordinatesUnsupported) }
            coordinates.append(CLLocationCoordinate2D(latitude: point.y, longitude: point.x))
        }
        guard let geometry = Self.geometry(coordinates) else { return .failure(.coordinatesUnsupported) }
        let strict = RouteGeometrySupport.orderedTollGeometryMatches(selected, geometry)
        guard strict || RouteGeometrySupport.corroboratedTollGeometryMatches(selected, geometry) else { return .failure(.routeMismatch) }
        let total = Int(route.totalCost)
        guard total >= 0, total <= 10_000_000, !route.containsFerryRoute else { return .failure(.priceUnavailable) }
        let roadSections = (route.mainRoadList() ?? []).compactMap { road -> (String, Double, Double)? in
            guard road.roadType.rawValue == 0, let name = road.name, !name.isEmpty else { return nil }
            let from = Double(route.remainDist(from: road.fromLocation))
            let to = Double(route.remainDist(from: road.toLocation))
            guard from.isFinite, to.isFinite, from >= to, to >= 0, from <= Double(route.totalDist) + 20 else { return nil }
            return (name, from, to)
        }
        var gates: [QuoteGate] = []
        for group in route.highwayRGList() ?? [] {
            for entry in group {
                guard let toll = entry as? KNHighwayRG_TG else { continue }
                let amount = Int(toll.tollFare)
                guard amount >= 0, amount <= 10_000_000 else { return .failure(.priceUnavailable) }
                let name = toll.nodeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let location = toll.location.pos
                let x = Double(location.x), y = Double(location.y)
                guard x.isFinite, y.isFinite, abs(x) < Double(Int32.max), abs(y) < Double(Int32.max) else { return .failure(.priceUnavailable) }
                let wgs = KNConvertKATECToWGS84(sdk, Int32(x.rounded()), Int32(y.rounded()))
                let g: RouteGeometrySupport.Point = (lat: wgs.y, lon: wgs.x, alongM: 0)
                let remaining = Double(route.remainDist(from: toll.location))
                let validRemaining = remaining.isFinite && remaining >= 0 && remaining <= Double(route.totalDist) + 20
                let sectionNames = Set(roadSections.filter { remaining <= $0.1 + 15 && remaining >= $0.2 - 15 }.map { $0.0 })
                // At a boundary with two different highway names, use the SDK
                // point's explicit road only; never guess between corridors.
                let roadName = toll.location.roadName
                let direct = NationalEVTollPolicy.verifiedNationalGate(name: name,
                    roadName: roadName, lat: g.lat, lon: g.lon, catalog: nationalCatalog)
                let section = validRemaining && sectionNames.count == 1 && NationalEVTollPolicy.verifiedNationalGate(name: name,
                    roadName: sectionNames.first, lat: g.lat, lon: g.lon, catalog: nationalCatalog)
                let confirmed = direct || section
                let gate = QuoteGate(name: name, amount: amount, x: x, y: y, geo: g, verifiedNational: confirmed)
                if let old = gates.last(where: { !$0.name.isEmpty && $0.name == name && hypot($0.x-x,$0.y-y) <= 20 }) {
                    guard old.amount == amount else { return .failure(.tollConflict) }
                    continue
                }
                gates.append(gate)
            }
        }
        guard total != 0 || !gates.contains(where: { $0.amount > 0 }) else { return .failure(.priceUnavailable) }
        return .success(.init(total: total, geometry: geometry, gates: gates, strict: strict))
    }
    #endif
}
