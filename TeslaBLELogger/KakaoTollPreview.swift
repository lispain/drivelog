import Foundation
import CoreLocation
#if canImport(KNSDK)
import KNSDK
#endif

/// A read-only preview of the exact selected candidate, not the active guidance trip.
struct KakaoTollEstimate {
    struct Gate {
        let name: String
        let electricWon: Int
        let standardWon: Int?
    }
    let electricWon: Int
    let standardWon: Int?
    let gates: [Gate]
    /// A lower configured result is an SDK estimate, not proof of actual payment.
    var configuredDifference: Int? {
        guard let standardWon, standardWon > electricWon else { return nil }
        return standardWon - electricWon
    }
}

@MainActor
final class KakaoTollPreview {
    static let shared = KakaoTollPreview()
    private init() {}
    private var activeRequest: UUID?
    private var cancelledRequest: UUID?

    private struct Quote {
        let total: Int
        let geometry: [RouteGeometrySupport.Point]
        let gates: [(name: String, amount: Int, x: Double, y: Double)]
    }

    /// Bounded to two independent SDK queries. No initialization, guidance start,
    /// sharedGuidance access, routeConfig mutation on an active trip or vehicle API.
    func estimate(origin: CLLocationCoordinate2D, destination: DestinationPlace,
                  stops: [StopDraft], selected: [CLLocationCoordinate2D], free: Bool) async -> KakaoTollEstimate? {
        #if canImport(KNSDK)
        guard !Task.isCancelled, let geometry = Self.geometry(selected), stops.count <= 15,
              CLLocationCoordinate2DIsValid(origin) else { return nil }
        // The existing map/active navigation may initialize the SDK; do not initialize it here.
        for _ in 0..<20 {
            if Task.isCancelled { return nil }
            if let sdk = KNSDK.sharedInstance(), KNMapIsInitialized(sdk), activeRequest == nil { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        guard !Task.isCancelled, let sdk = KNSDK.sharedInstance(),
              KNMapIsInitialized(sdk), activeRequest == nil,
              let fuel = KNCarFuel(rawValue: 4),
              let electric = await request(sdk: sdk, origin: origin, destination: destination,
                    stops: stops, selected: geometry, free: free, fuel: fuel),
              !Task.isCancelled else { return nil }
        // Standard estimate only when same exact path is reproduced. Never derive
        // actual discounts from generic REST tolls or a universal percentage.
        var normal: Quote?
        if let standardFuel = KNCarFuel(rawValue: 0), activeRequest == nil {
            let quote = await request(sdk: sdk, origin: origin, destination: destination,
                stops: stops, selected: geometry, free: free, fuel: standardFuel)
            if let quote, RouteGeometrySupport.orderedTollGeometryMatches(electric.geometry, quote.geometry) {
                normal = quote
            }
        }
        guard !Task.isCancelled else { return nil }
        let sameGateOrder = normal.map { candidate in
            candidate.gates.count == electric.gates.count &&
            zip(candidate.gates, electric.gates).allSatisfy { pair in
                !pair.0.name.isEmpty && pair.0.name == pair.1.name &&
                pair.0.x.isFinite && pair.0.y.isFinite && pair.1.x.isFinite && pair.1.y.isFinite &&
                hypot(pair.0.x - pair.1.x, pair.0.y - pair.1.y) <= 25
            }
        } ?? false
        let gates = electric.gates.enumerated().map { index, item in
            KakaoTollEstimate.Gate(name: item.name, electricWon: item.amount,
                                   standardWon: sameGateOrder ? normal?.gates[index].amount : nil)
        }
        return KakaoTollEstimate(electricWon: electric.total, standardWon: normal?.total, gates: gates)
        #else
        return nil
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
    private func request(sdk: KNSDK, origin: CLLocationCoordinate2D, destination: DestinationPlace,
                         stops: [StopDraft], selected: [RouteGeometrySupport.Point],
                         free: Bool, fuel: KNCarFuel) async -> Quote? {
        guard activeRequest == nil, !Task.isCancelled, let carType = KNCarType(rawValue: 0) else { return nil }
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
          await withCheckedContinuation { (continuation: CheckedContinuation<Quote?, Never>) in
            // The SDK callback has no documented cancel method. Time out the display,
            // but keep the request gate occupied until the SDK callback actually returns.
            var resumed = false
            func finish(_ value: Quote?) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: value)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                finish(nil)
            }
            sdk.makeTrip(withStart: start, goal: goal, vias: vias.isEmpty ? nil : vias) { error, trip in
                Task { @MainActor in
                    guard self.activeRequest == token else { finish(nil); return }
                    guard !resumed, self.cancelledRequest != token, error == nil, let trip else {
                        self.activeRequest = nil; finish(nil); return
                    }
                    // Independent preview trip; never set KNGuidance's trip.
                    trip.routeConfig = KNRouteConfiguration(carType: carType, fuel: fuel, useHipass: true)
                    trip.useMultiRoute = true
                    KNPreviewRoute(trip, free ? 4 : 0) { error, routes in
                        Task { @MainActor in
                            // Retain the temporary trip through the request lifetime.
                            _ = trip
                            guard self.activeRequest == token else { finish(nil); return }
                            self.activeRequest = nil
                            guard !resumed, self.cancelledRequest != token,
                                  error == nil, let routes else { finish(nil); return }
                            let matches = routes.compactMap { Self.quote($0, selected: selected) }
                            // If multiple equally matching alternatives disagree on price, don't guess.
                            guard let first = matches.first,
                                  matches.allSatisfy({ $0.total == first.total }) else { finish(nil); return }
                            finish(first)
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

    private static func quote(_ route: KNRoute, selected: [RouteGeometrySupport.Point]) -> Quote? {
        // KNSDK 1.12.22 KNRoute.h: routePolylineWGS84 returns untyped NSArray of
        // boxed DoublePoint. Fail closed if a different encoding/shape is returned.
        var coordinates: [CLLocationCoordinate2D] = []
        for item in route.routePolylineWGS84() {
            // The SDK may bridge the documented points as dictionaries or NSValue.
            if let dictionary = item as? [String: NSNumber],
               let lon = dictionary["x"]?.doubleValue, let lat = dictionary["y"]?.doubleValue {
                coordinates.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
                continue
            }
            guard let value = item as? NSValue else { return nil }
            let type = String(cString: value.objCType)
            guard type == "{_DoublePoint=dd}" || type == "{DoublePoint=dd}" ||
                  type == "{_DoublePoint=\"x\"d\"y\"d}" else { return nil }
            var point = DoublePointMake(0, 0)
            value.getValue(&point, size: MemoryLayout<DoublePoint>.size)
            coordinates.append(CLLocationCoordinate2D(latitude: point.y, longitude: point.x))
        }
        guard let geometry = geometry(coordinates),
              RouteGeometrySupport.orderedTollGeometryMatches(selected, geometry) else { return nil }
        let total = Int(route.totalCost)
        guard total >= 0, !route.containsFerryRoute else { return nil }
        // A route total is authoritative; highway tollgate list is optional
        // supplementary data and need not sum to the SDK total.
        var gates: [(name: String, amount: Int, x: Double, y: Double)] = []
        for group in route.highwayRGList() ?? [] {
            for entry in group {
                guard let toll = entry as? KNHighwayRG_TG else { continue }
                let amount = Int(toll.tollFare)
                guard amount >= 0 else { continue }
                let name = toll.nodeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let location = toll.location.pos
                gates.append((name: name, amount: amount, x: location.x, y: location.y))
            }
        }
        // Prevent a zero total from contradicting known positive gates.
        guard total != 0 || !gates.contains(where: { $0.amount > 0 }) else { return nil }
        return Quote(total: total, geometry: geometry, gates: gates)
    }
    #endif
}
