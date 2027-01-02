import Foundation

@main
struct RouteGeometrySmoke {
    typealias Point = RouteGeometrySupport.Point

    private static let metersPerLat = 111_320.0
    private static let metersPerLon = metersPerLat
    // Synthetic geometry around the equator; no personal routes.
    private static func point(_ x: Double, _ y: Double, _ along: Double) -> Point {
        (lat: y / metersPerLat, lon: x / metersPerLon, alongM: along)
    }

    private static func assert(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else { fatalError(message) }
    }

    private static func verifyPreviewSendPolicy() {
        // A -> M -> D with an excluded synthetic pin. Both preview paths
        // must preserve M and batch mode even if the merged input is stale.
        let manual = ["M"], staleMerged = ["rejected pin", "M"]
        for include in [true, false] {
            let batch = RoutePreviewSendPolicy.selection(
                manual: manual, merged: staleMerged, automaticPinCount: 0, includeAutomatic: include,
                manualAutoSwitch: false, manualSwitchKm: 3, automaticSwitchKm: 5, perStopSwitchKm: [5, 3])
            assert(batch.waypoints == manual && !batch.autoSwitch && batch.switchKm == 3 &&
                   batch.perStopSwitchKm == nil, "zero-pin preview preserves manual batch route")
        }
        let sequential = RoutePreviewSendPolicy.selection(
            manual: manual, merged: ["verified pin", "M"], automaticPinCount: 1, includeAutomatic: true,
            manualAutoSwitch: false, manualSwitchKm: 3, automaticSwitchKm: 5, perStopSwitchKm: [5, 3])
        assert(sequential.waypoints == ["verified pin", "M"] && sequential.autoSwitch &&
               sequential.perStopSwitchKm == [5, 3], "verified automatic pins require sequential send")
        let declined = RoutePreviewSendPolicy.selection(
            manual: manual, merged: ["verified pin", "M"], automaticPinCount: 1, includeAutomatic: false,
            manualAutoSwitch: true, manualSwitchKm: 3, automaticSwitchKm: 5, perStopSwitchKm: [5, 3])
        assert(declined.waypoints == manual && declined.autoSwitch && declined.switchKm == 3 &&
               declined.perStopSwitchKm == nil, "declining pins preserves manual sequential preference")
        // 0.8.59: via로만 승인돼 네이버 교차검증을 통과하지 못한 핀은 자동 전환 대신
        // 전체 경유지 일괄 전송(수동 유지)으로만 보낸다. 핀 자체는 유지된다.
        let manualOnly = RoutePreviewSendPolicy.selection(
            manual: manual, merged: ["via-approved pin", "M"], automaticPinCount: 1, includeAutomatic: true,
            manualAutoSwitch: true, manualSwitchKm: 3, automaticSwitchKm: 5, perStopSwitchKm: [5, 3],
            automaticAutoSwitchAllowed: false)
        assert(manualOnly.waypoints == ["via-approved pin", "M"] && !manualOnly.autoSwitch &&
               manualOnly.switchKm == 5 && manualOnly.perStopSwitchKm == [5, 3],
               "via-only pin keeps the pin but only batch send (manual), no auto switch")
    }

    private static func verifyEarlyHandoff() {
        let path: [Point] = stride(from: 0.0, through: 2000.0, by: 40).map { point($0, 0, $0) }
        let mask = path.map { $0.alongM >= 400 && $0.alongM <= 1500 }
        let pin = point(1800, 0, 1800)
        let raw = BranchHandoffCorridor.make(points: path, eligible: mask, pin: pin, maximumAheadM: 1700)!
        let corridor = raw.validated(after: 0, against: path)!
        assert(corridor.matchesPin(lat: pin.lat, lon: pin.lon), "proof belongs to exact pin")
        assert(!corridor.matchesPin(lat: pin.lat + 0.001, lon: pin.lon), "edited pin cannot reuse approach")
        let changed: [Point] = stride(from: 0.0, through: 2000.0, by: 40).map { point($0, 30, $0) }
        assert(raw.validated(after: 0, against: changed) == nil, "requery must corroborate stored approach")
        assert(raw.validated(after: 1490, against: path) == nil, "previous stop trims too-short corridor")
        assert(BranchHandoffCorridor.make(points: path, eligible: path.map { _ in false }, pin: pin, maximumAheadM: 1700) == nil, "unconfirmed corridor has no early handoff")
        let loop = path + stride(from: 1960.0, through: 0.0, by: -40).map { point($0, 0, 4000 - $0) }
        assert(BranchHandoffCorridor.make(points: loop, eligible: loop.map { $0.alongM >= 400 && $0.alongM <= 1500 },
            pin: pin, maximumAheadM: 1700) == nil, "parallel return/loop traversal is ambiguous")

        let start = Date(timeIntervalSince1970: 1000)
        func fix(_ x: Double, _ y: Double = 0, _ t: Double = 0,
                 accuracy: Double = 5, course: Double? = 90) -> BranchHandoffCorridor.Fix {
            let p = point(x, y, x)
            return .init(lat: p.lat, lon: p.lon, accuracyM: accuracy,
                         timestamp: start.addingTimeInterval(t), course: course)
        }
        func check(_ tracker: inout BranchHandoffCorridor.Tracker, _ f: BranchHandoffCorridor.Fix,
                   route: BranchHandoffCorridor? = nil, now: Date? = nil,
                   max: Double = 1700, road: Bool = true) -> Bool {
            tracker.observe(f, corridor: route ?? corridor, now: now ?? f.timestamp, maximumAheadM: max, roadMatches: road)
        }
        var tracker = BranchHandoffCorridor.Tracker()
        assert(!check(&tracker, fix(500)), "one location is not branch proof")
        assert(!check(&tracker, fix(530)), "same timestamp cannot count as two locations even if coordinates differ")
        assert(check(&tracker, fix(530, 0, 3)), "distinct forward raw observations allow earlier handoff")
        tracker.reset()
        assert(!check(&tracker, fix(500, course: nil)), "unknown course alone is not proof")
        assert(check(&tracker, fix(530, 0, 3, course: nil)), "forward progress derives direction with unknown course")
        tracker.reset()
        assert(!check(&tracker, fix(530, course: nil)), "single sample")
        assert(!check(&tracker, fix(500, 0, 3, course: nil)), "reverse travel rejected")
        tracker.reset()
        assert(!check(&tracker, fix(500, 35)), "parallel road outside confidence")
        assert(!check(&tracker, fix(530, 35, 3)), "parallel road rejected for both observations")
        tracker.reset()
        assert(!check(&tracker, fix(500, accuracy: 30)), "poor accuracy rejected")
        assert(!check(&tracker, fix(530, 0, 3, accuracy: 30)), "GPS accuracy required")
        tracker.reset()
        assert(!check(&tracker, fix(500, course: 270)), "opposite heading rejected")
        assert(!check(&tracker, fix(530, 0, 3, course: 270)), "opposite direction rejected")
        tracker.reset()
        assert(!check(&tracker, fix(500), now: start.addingTimeInterval(5)), "stale raw fix rejected")
        assert(!check(&tracker, fix(530, 0, 3)), "stale fix did not count")
        tracker.reset()
        assert(!check(&tracker, fix(500), max: 1000), "outside configured handoff range")
        assert(!check(&tracker, fix(530, 0, 3), max: 1000), "configured distance not bypassed")
        let road = BranchHandoffCorridor.make(points: path, eligible: mask, pin: pin, maximumAheadM: 1700,
            requiredRoadName: "Synthetic motorway")!
        tracker.reset()
        assert(!check(&tracker, fix(500), route: road, road: false), "named highway requires fresh road match")
        assert(!check(&tracker, fix(530, 0, 3), route: road, road: true), "unmatched previous fix cannot qualify")
        assert(check(&tracker, fix(560, 0, 6), route: road, road: true), "corroborated same-way progress")
    }

    private static func verifyDuplicateTimerRoadMismatch() {
        let path: [Point] = stride(from: 0.0, through: 6000.0, by: 40).map { point($0, 0, $0) }
        let pin = point(5600, 0, 5600)
        let corridor = BranchHandoffCorridor.make(points: path, eligible: path.map { _ in true },
            pin: pin, maximumAheadM: 5000, requiredRoadName: "Synthetic motorway", minimumAheadM: 2000)!
        let start = Date(timeIntervalSince1970: 2000)
        func fix(_ x: Double, _ t: Double) -> BranchHandoffCorridor.Fix {
            let p = point(x, 0, x)
            return .init(lat: p.lat, lon: p.lon, accuracyM: 7,
                         timestamp: start.addingTimeInterval(t), course: 90)
        }
        let first = fix(2000, 0)
        let next = fix(2055.6, 2)
        // All hard caller conditions true. SDK snapshot moved 29.2m during a
        // duplicate timer callback; the exact road distance check reports false.
        var tracker = BranchHandoffCorridor.Tracker()
        assert(!tracker.observe(first, corridor: corridor, now: start, maximumAheadM: 5000, roadMatches: true),
               "first fresh fix is only evidence")
        assert(!tracker.observe(first, corridor: corridor, now: start.addingTimeInterval(1.05), maximumAheadM: 5000,
                                roadMatches: 29.2 <= 25), "duplicate mismatch cannot itself send")
        assert(tracker.decision == "중복/과거 GPS · 무시", "duplicate is ignored before road mismatch invalidation")
        assert(tracker.observe(next, corridor: corridor, now: next.timestamp, maximumAheadM: 5000, roadMatches: true),
               "second distinct aligned fix confirms despite duplicate timer")
        tracker.reset()
        _ = tracker.observe(first, corridor: corridor, now: start, maximumAheadM: 5000, roadMatches: true)
        let off = fix(2029.2, 1.05)
        assert(!tracker.observe(off, corridor: corridor, now: off.timestamp, maximumAheadM: 5000, roadMatches: false),
               "new unmatched fix invalidates evidence")
        assert(!tracker.observe(next, corridor: corridor, now: next.timestamp, maximumAheadM: 5000, roadMatches: true),
               "unmatched distinct fix cannot bridge evidence")
        tracker.reset()
        _ = tracker.observe(first, corridor: corridor, now: start, maximumAheadM: 5000, roadMatches: true)
        assert(!tracker.observe(first, corridor: corridor, now: start.addingTimeInterval(4), maximumAheadM: 5000, roadMatches: true),
               "stale duplicate must invalidate")
        let later = fix(2111.2, 4)
        assert(!tracker.observe(later, corridor: corridor, now: later.timestamp, maximumAheadM: 5000, roadMatches: true),
               "no confirmation from expired first evidence")
        tracker.reset()
        _ = tracker.observe(first, corridor: corridor, now: start, maximumAheadM: 5000, roadMatches: true)
        tracker.invalidate(fixTimestamp: first.timestamp, now: start) // within-stop safety invalidation
        assert(!tracker.observe(first, corridor: corridor, now: start.addingTimeInterval(1.05),
            maximumAheadM: 5000, roadMatches: true), "hard invalidation never promotes an old GPS to fresh evidence")
        assert(tracker.decision == "중복/과거 GPS · 무시", "same-stop watermark retained")
        assert(!tracker.observe(next, corridor: corridor, now: next.timestamp, maximumAheadM: 5000, roadMatches: true),
               "hard gate reset still clears previously accepted evidence")
        let adherence = RouteGeometrySupport.PreviewAdherence(path)!
        assert(adherence.observation(lat: 0, lon: point(2000,0,0).lon, accuracy: 7).contains("근접"), "near preview is diagnostic only")
        assert(adherence.observation(lat: point(2000,100,0).lat, lon: point(2000,0,0).lon, accuracy: 7).contains("이탈 가능"), "far from preview is possible deviation")
        assert(adherence.observation(lat: 0, lon: point(2000,0,0).lon, accuracy: 30) == "미확인", "poor GPS never claims adherence")
    }

    private static func verifyMinimumLeadPolicy() {
        let path: [Point] = stride(from: 0.0, through: 6000.0, by: 40).map { point($0, 0, $0) }
        let pin = point(5600, 0, 5600)
        let all = path.map { _ in true }
        let motorway = BranchHandoffCorridor.make(points: path, eligible: all, pin: pin,
            maximumAheadM: 5000, requiredRoadName: "Synthetic motorway", minimumAheadM: 2000)!
        assert(motorway.hasVerifiedMinimumLead, "new motorway minimum verified")
        assert(motorway.runs.flatMap { $0 }.allSatisfy { pin.alongM - $0.alongM >= 2000 }, "no late motorway corridor")
        assert(motorway.runs.flatMap { $0 }.contains { pin.alongM - $0.alongM >= 3000 }, "long motorway approach remains")
        let urban = BranchHandoffCorridor.make(points: path, eligible: all, pin: pin,
            maximumAheadM: 2000, minimumAheadM: 1000)!
        assert(urban.hasVerifiedMinimumLead, "urban >=1km corridor")
        let short = path.map { $0.alongM >= 4900 }
        assert(BranchHandoffCorridor.make(points: path, eligible: short, pin: pin,
            maximumAheadM: 5000, minimumAheadM: 1000) == nil, "short approach cannot fall through to 50m")
        assert(motorway.validated(after: 4200, against: path) == nil, "previous stop can eliminate entire qualifying approach")
        let reversed = path.reversed().map { point($0.alongM, 0, 6000 - $0.alongM) }
        assert(motorway.validated(after: 0, against: reversed) == nil, "same road in reverse is not a verified approach")
        assert(motorway.validated(after: 0, against: path)?.hasVerifiedMinimumLead == true, "forward matching road retains long approach")
        assert(!BranchHandoffCorridor.distanceAllowsHandoff(500, accuracyM: 7, minimumM: 1000, maximumM: 5000),
            "500m not eligible")
        assert(!BranchHandoffCorridor.distanceAllowsHandoff(1500, accuracyM: 7, minimumM: 2000, maximumM: 5000),
            "1.5km motorway not eligible")
        assert(!BranchHandoffCorridor.distanceAllowsHandoff(2000, accuracyM: 7, minimumM: 2000, maximumM: 5000),
            "minimum includes uncertainty margin")
        assert(BranchHandoffCorridor.distanceAllowsHandoff(3500, accuracyM: 7, minimumM: 2000, maximumM: 5000),
            "verified motorway window may be 3.5km")
        assert(!BranchHandoffCorridor.distanceAllowsHandoff(5001, accuracyM: 7, minimumM: 2000, maximumM: 5000),
            "configured upper bound unchanged")
        assert(BranchHandoffCorridor.distanceAllowsHandoff(1100, accuracyM: 7, minimumM: 1000, maximumM: 2000),
            "ordinary road min 1km")
        let encoded = try! JSONEncoder().encode(motorway)
        let decoded = try! JSONDecoder().decode(BranchHandoffCorridor.self, from: encoded)
        assert(decoded == motorway && decoded.hasVerifiedMinimumLead, "new metadata roundtrip")
        var old = try! JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        old.removeValue(forKey: "minimumAheadM")
        let legacy = try! JSONDecoder().decode(BranchHandoffCorridor.self, from: JSONSerialization.data(withJSONObject: old))
        assert(!legacy.hasVerifiedMinimumLead, "saved 274 pins require replan/manual, no close fallback")
    }

    private static func verifyFixedRangeAndStandalonePolicy() {
        assert(BranchHandoffCorridor.minimumLead(highway: false) == 1000 &&
               BranchHandoffCorridor.maximumLead(highway: false) == 2000, "ordinary automatic range")
        assert(BranchHandoffCorridor.minimumLead(highway: true) == 2000 &&
               BranchHandoffCorridor.maximumLead(highway: true) == 5000, "highway automatic range")
        let line: [Point] = stride(from: 0.0, through: 6000.0, by: 40).map { point($0, 0, $0) }
        let pin = point(5600, 0, 5600)
        var corridor = BranchHandoffCorridor.make(points: line, eligible: line.map { _ in true }, pin: pin,
            maximumAheadM: 5000, minimumAheadM: 2000)!
        assert(!corridor.isReadyForAutomaticHandoff, "275 metadata without independent legs is not eligible")
        corridor.standaloneValidated = true
        assert(corridor.isReadyForAutomaticHandoff, "verified range and independent legs required")
        let decoded = try! JSONDecoder().decode(BranchHandoffCorridor.self, from: JSONEncoder().encode(corridor))
        assert(decoded.isReadyForAutomaticHandoff, "current standalone proof roundtrip")
        assert(corridor.validated(after: 0, against: line)?.isReadyForAutomaticHandoff == false,
               "requery after a changed stop set invalidates previous independent proof")
        let reversed = line.reversed().map { point($0.alongM, 0, 6000 - $0.alongM) }
        assert(RouteGeometrySupport.standaloneLegMatches(line, line), "same standalone path accepted")
        assert(!RouteGeometrySupport.standaloneLegMatches(line, reversed), "opposite direction not accepted")
        let loop = line + stride(from: 5960.0, through: 0.0, by: -40).map { point($0, 0, 12000 - $0) }
        assert(!RouteGeometrySupport.standaloneLegMatches(line, loop), "standalone via requiring U-turn rejected")
        let wrongEnd = Array(line.dropLast()) + [point(6000, 45, 6000)]
        assert(!RouteGeometrySupport.standaloneLegMatches(line, Array(wrongEnd)), "different endpoint rejected")

        // Synthetic winding highway: direct distance begins at 1.6km, although
        // the pin is 7.6km away along the road. That observation must not latch.
        let winding: [Point] = RouteGeometrySupport.sampled([
            point(0, 0, 0), point(0, 3000, 3000), point(1600, 3000, 4600), point(1600, 0, 7600)
        ], step: 40)
        let windingPin = point(1600, 0, 7600)
        var windingCorridor = BranchHandoffCorridor.make(points: winding, eligible: winding.map { _ in true },
            pin: windingPin, maximumAheadM: 5000, minimumAheadM: 2000)!
        windingCorridor.standaloneValidated = true
        assert(windingCorridor.isReadyForAutomaticHandoff, "winding route retains qualifying later window")
        assert(BranchHandoffCorridor.isDirectlyTooClose(1600, accuracyM: 7, minimumM: 2000),
               "initial nearby fix is a transient direct-distance state")
        assert(!BranchHandoffCorridor.distanceAllowsHandoff(1600, accuracyM: 7, minimumM: 2000, maximumM: 5000),
               "initial direct distance never sends")
        let now = Date(timeIntervalSince1970: 5000)
        var tracker = BranchHandoffCorridor.Tracker()
        func check(_ y: Double, _ time: Double) -> Bool {
            let p = point(0, y, y)
            let direct = BranchHandoffCorridor.distanceFromPin(p, pin: windingPin)
            guard BranchHandoffCorridor.distanceAllowsHandoff(direct, accuracyM: 7, minimumM: 2000, maximumM: 5000) else {
                tracker.reset()
                return false
            }
            let fix = BranchHandoffCorridor.Fix(lat: p.lat, lon: p.lon, accuracyM: 7, timestamp: now.addingTimeInterval(time), course: 0)
            return tracker.observe(fix, corridor: windingCorridor, now: fix.timestamp, maximumAheadM: 5000, roadMatches: true)
        }
        assert(!check(0, 0), "no early confirmation while direct range too small")
        assert(!check(2800, 100), "first eligible forward fix")
        assert(check(2840, 103), "later eligible window is not blocked by the earlier near fix")
        assert(!BranchHandoffCorridor.distanceAllowsHandoff(1500, accuracyM: 7, minimumM: 2000, maximumM: 5000),
               "genuinely late highway fix never sends")
    }

    /// 0.8.58: Kakao destination-snap endpoint measurement and `via` supplemental
    /// confirmation. Synthetic equator geometry only (no personal routes).
    private static func verifyEndpointSnapAndViaConfirmation() {
        let stepX = 40.0
        func cumulative(_ points: [(x: Double, y: Double)]) -> [Point] {
            var running = 0.0
            var last: (x: Double, y: Double)?
            var result: [Point] = []
            for p in points {
                if let last { running += hypot(p.x - last.x, p.y - last.y) }
                result.append(point(p.x, p.y, running))
                last = p
            }
            return result
        }
        let base = cumulative(stride(from: 0.0, through: 9920.0, by: stepX).map { (x: $0, y: 0.0) })
        // 서울역→인천공항 유형: 끝점이 측방 25.1m·길이방향 −3.2m(도착점차 25.3m)로 스냅.
        var snappedInput = Array(stride(from: 0.0, through: 9880.0, by: stepX).map { (x: $0, y: 0.0) })
        snappedInput.append((x: 9916.8, y: 25.1))
        let snapped = cumulative(snappedInput)
        let snap = RouteGeometrySupport.endpointSnap(expected: base, actual: snapped)
        assert(snap != nil, "endpoint snap measured")
        assert(abs(snap!.totalGapM - 25.3) < 0.2, "total endpoint gap 25.3m")
        assert(abs(snap!.lateralM - 25.1) < 0.2, "lateral snap 25.1m")
        assert(abs(snap!.longitudinalM + 3.2) < 0.2, "longitudinal -3.2m")
        assert((snap!.directionDeltaDegrees ?? 99) <= 15, "same direction within 45°")
        assert(snap!.bodyMaxDeviationM <= 1, "mainline body stays on base")
        assert(!RouteGeometrySupport.standaloneLegMatches(base, snapped),
               "25m strict endpoint check still rejects 25.3m without boundary policy")

        // 길이방향으로 다른 노드(파주 9160 유형: along −47m)로 스냅된 경우.
        var otherNodeInput = Array(stride(from: 0.0, through: 9880.0, by: stepX).map { (x: $0, y: 0.0) })
        otherNodeInput.append((x: 9873.0, y: 5.1))
        let otherNode = RouteGeometrySupport.endpointSnap(expected: base, actual: cumulative(otherNodeInput))
        assert(otherNode != nil && abs(otherNode!.longitudinalM + 47) < 1, "different node along-track")

        // 반대 방향(137°/161° 유형): 끝점 꼬리가 반대로 향하면 directionDelta > 45.
        var reverseInput = Array(stride(from: 0.0, through: 9600.0, by: stepX).map { (x: $0, y: 0.0) })
        reverseInput.append((x: 9900.0, y: 0.0))
        reverseInput.append((x: 9800.0, y: 12.0))
        let reverseSnap = RouteGeometrySupport.endpointSnap(expected: base, actual: cumulative(reverseInput))
        assert((reverseSnap?.directionDeltaDegrees ?? 0) > 90, "opposite carriageway direction detected")

        // 나란한 다른 도로: 끝점 전 본선이 계속 20m 옆 도로로 달린 경우.
        var parallelInput = Array(stride(from: 0.0, through: 9880.0, by: stepX).map { (x: $0, y: 20.0) })
        parallelInput.append((x: 9916.8, y: 25.1))
        let parallelSnap = RouteGeometrySupport.endpointSnap(expected: base, actual: cumulative(parallelInput))
        assert(parallelSnap != nil && parallelSnap!.bodyMaxDeviationM > 15
               && parallelSnap!.bodyMaxDeviationM < 30, "parallel road body deviation detected")

        // via 보조 확인: 핀을 waypoint로 넣은 출발→핀→너머 응답이 기준선과 같은 본선·방향.
        let viaRoute = cumulative(stride(from: 0.0, through: 14000.0, by: stepX).map { (x: $0, y: 0.0) })
        assert(RouteGeometrySupport.viaApproachConfirms(expected: base, viaRoute: viaRoute, pinToleranceM: 40),
               "via route through pin confirms same mainline")
        // via 경로가 핀 가까이 오지 않으면 확인하지 않는다.
        let farVia = cumulative(stride(from: 0.0, through: 14000.0, by: stepX).map { (x: $0, y: 120.0) })
        assert(!RouteGeometrySupport.viaApproachConfirms(expected: base, viaRoute: farVia, pinToleranceM: 40),
               "via route far from pin does not confirm")
        // via 경로가 다른 도로로 우회했다가 핀 근처로 돌아오면 본선 연속 불일치로 제외.
        let detourVia = cumulative(stride(from: 0.0, through: 14000.0, by: stepX).map { x in
            (x: x, y: (x > 1500 && x < 9500) ? 220.0 : 0.0)
        })
        assert(!RouteGeometrySupport.viaApproachConfirms(expected: base, viaRoute: detourVia, pinToleranceM: 40),
               "via route on another road is not mainline continuity")
        // 같은 선이라도 핀까지 앞부분이 아니라 반대 방향으로 만나는 via는 불일치.
        let reversedVia = cumulative(stride(from: 14000.0, through: 0.0, by: -stepX).map { (x: $0, y: 0.0) })
        assert(!RouteGeometrySupport.viaApproachConfirms(expected: base, viaRoute: reversedVia, pinToleranceM: 40),
               "reversed via route rejected")
        assert(RouteGeometrySupport.directionDifferenceDegrees(5, 4) == 1, "direction difference")
        assert(RouteGeometrySupport.directionDifferenceDegrees(355, 5) == 10, "wrap-around difference")
    }

    /// 0.8.59: Kakao destination 실패(113m·1,071m / 32.8m·168.3°) ↔ via 통과(0.4m·0.2m),
    /// 반대 방향·경로 밖 핀 거부, 네이버 단독 destination 교차검증. Synthetic values only.
    private static func verifyViaDirectAndCrossProviderConfirmation() {
        func cumulative(_ xy: [(x: Double, y: Double)]) -> [Point] {
            var running = 0.0
            var last: (x: Double, y: Double)?
            var result: [Point] = []
            for p in xy {
                if let last { running += hypot(p.x - last.x, p.y - last.y) }
                result.append(point(p.x, p.y, running))
                last = p
            }
            return result
        }
        func resample(_ vertices: [(x: Double, y: Double)], step: Double) -> [(x: Double, y: Double)] {
            var out: [(x: Double, y: Double)] = []
            for (a, b) in zip(vertices, vertices.dropFirst()) {
                let d = hypot(b.x - a.x, b.y - a.y)
                let n = max(1, Int(d / step))
                for i in 0..<n {
                    let t = Double(i) / Double(n)
                    out.append((x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                }
            }
            if let last = vertices.last { out.append(last) }
            return out
        }
        func straight(to endX: Double, y: Double = 0) -> [Point] {
            var xy: [(x: Double, y: Double)] = []
            var x = 0.0
            while x < endX { xy.append((x, y)); x += 40 }
            xy.append((endX, y))
            return cumulative(xy)
        }

        // ① 0 → 5,840m 핀 간선: 카카오 destination 실패(113.2m·최대이탈 1,071m·방향 4.2°).
        let expA = straight(to: 5840)
        let destA = cumulative(resample([
            (x: 0, y: 0), (x: 2500, y: 0), (x: 2700, y: 1071), (x: 5000, y: 1071), (x: 5600, y: 150),
            (x: 5690.4, y: 102.2), (x: 5840, y: 113.2)
        ], step: 40))
        let snapA = RouteGeometrySupport.endpointSnap(expected: expA, actual: destA)
        assert(snapA != nil, "destination snap measured")
        assert(abs(snapA!.totalGapM - 113.2) < 0.5 && abs(snapA!.lateralM - 113.2) < 0.5
               && abs(snapA!.longitudinalM) < 0.5, "113m lateral snap")
        assert(abs((snapA!.directionDeltaDegrees ?? 99) - 4.2) < 1.0, "same direction ~4°")
        assert(snapA!.bodyMaxDeviationM > 1000 && snapA!.bodyMaxDeviationM < 1100,
               "max deviation ~1,071m")
        let startGapA = RouteGeometrySupport.distances(from: [expA[0]], to: [destA[0]]).first ?? .infinity
        assert(startGapA <= 1, "same origin")
        assert(!RouteGeometrySupport.orderedTollGeometryMatches(expA, destA)
               && !RouteGeometrySupport.standaloneLegMatches(expA, destA),
               "strict destination fails for 113m snap")
        // 같은 핀을 via(waypoint)로 호출: prefix가 0.4m로 일치 → 직접 승인 가능.
        let viaA = straight(to: 9840, y: 0.4)
        assert(RouteGeometrySupport.viaApproachConfirms(expected: expA, viaRoute: viaA, pinToleranceM: 40),
               "via approach confirms the 0.4m mainline")

        // ② 5,920 → 14,640m 핀 간선(기대 8,720m): destination 실패(32.8m·방향 168.3°·최대이탈 487m).
        let expB = straight(to: 8720)
        let destB = cumulative(resample([
            (x: 0, y: 0), (x: 4000, y: 0), (x: 4200, y: 487), (x: 6500, y: 487), (x: 8200, y: 60),
            (x: 8865.5, y: 2.4), (x: 8718.6, y: 32.7)
        ], step: 25))
        let snapB = RouteGeometrySupport.endpointSnap(expected: expB, actual: destB)
        assert(snapB != nil, "destination snap measured")
        assert(abs(snapB!.totalGapM - 32.73) < 0.5 && abs(snapB!.lateralM - 32.7) < 0.5
               && abs(snapB!.longitudinalM + 1.4) < 0.5, "32.8m endpoint gap")
        assert(abs((snapB!.directionDeltaDegrees ?? 0) - 168.35) < 1.0, "opposite direction ~168°")
        assert(snapB!.bodyMaxDeviationM > 400 && snapB!.bodyMaxDeviationM < 500,
               "max deviation ~487m")
        assert(!RouteGeometrySupport.orderedTollGeometryMatches(expB, destB)
               && !RouteGeometrySupport.standaloneLegMatches(expB, destB),
               "strict destination fails for 32.8m/168.3° snap")
        let viaB = straight(to: 15000, y: 0.2)
        assert(RouteGeometrySupport.viaApproachConfirms(expected: expB, viaRoute: viaB, pinToleranceM: 40),
               "via approach confirms the 0.2m mainline")

        // 반대 방향 접근(핀을 180° 되돌아 들어옴)·경로 밖 핀은 via도 거부한다.
        let oppositeApproach = cumulative(resample([
            (x: 0, y: 0), (x: 5700, y: 0), (x: 5700, y: 200), (x: 5840, y: 200), (x: 5840, y: 0), (x: 6000, y: 0)
        ], step: 20))
        assert(!RouteGeometrySupport.viaApproachConfirms(expected: expA, viaRoute: oppositeApproach,
                                                          pinToleranceM: 40),
               "opposite-direction approach cannot pass via")
        let farVia = straight(to: 9840, y: 60)
        assert(!RouteGeometrySupport.viaApproachConfirms(expected: expA, viaRoute: farVia, pinToleranceM: 40),
               "off-route pin 60m away cannot pass via (tolerance 40m)")
        let reversedViaB = cumulative(stride(from: 8720.0, through: 0.0, by: -40).map { (x: $0, y: 0.0) })
        assert(!RouteGeometrySupport.viaApproachConfirms(expected: expB, viaRoute: reversedViaB, pinToleranceM: 40),
               "reversed via route rejected")

        // 네이버 단독 destination 교차검증: 같은 본선(0.2m) 통과, 다른 길·반대 방향·끝점 초과는 거부.
        let naverOk = straight(to: 8720, y: 0.2)
        assert(RouteGeometrySupport.crossProviderDestinationConfirms(expected: expB, destinationRoute: naverOk,
                                                                      pinToleranceM: 40),
               "Naver standalone destination on the same mainline confirms")
        assert(!RouteGeometrySupport.crossProviderDestinationConfirms(expected: expB, destinationRoute: destB,
                                                                       pinToleranceM: 40),
               "destination route on another road does not confirm")
        let naverReversed = cumulative(resample([
            (x: 0, y: 0), (x: 8720, y: 40), (x: 8800, y: 20), (x: 8720, y: 0)
        ], step: 20))
        assert(!RouteGeometrySupport.crossProviderDestinationConfirms(expected: expB, destinationRoute: naverReversed,
                                                                       pinToleranceM: 40),
               "opposite-direction destination approach does not confirm")
        var endOffVertices: [(x: Double, y: Double)] = []
        for x in stride(from: 0.0, through: 8720.0, by: 40.0) { endOffVertices.append((x, 0)) }
        endOffVertices.append((8720, 45))
        let naverEndOff = cumulative(resample(endOffVertices, step: 20))
        assert(!RouteGeometrySupport.crossProviderDestinationConfirms(expected: expB, destinationRoute: naverEndOff,
                                                                       pinToleranceM: 40),
               "45m endpoint (>40m tolerance) does not confirm")
        // 핀 반경이 좁으면 허용 거리도 좁아진다(35m). 마지막 120m만 38m 옆으로 기어드는 응답.
        var edgeVertices: [(x: Double, y: Double)] = []
        for x in stride(from: 0.0, through: 8600.0, by: 40.0) { edgeVertices.append((x, 0)) }
        edgeVertices.append((8720, 38))
        let naver38 = cumulative(resample(edgeVertices, step: 20))
        assert(RouteGeometrySupport.crossProviderDestinationConfirms(expected: expB, destinationRoute: naver38,
                                                                      pinToleranceM: 40),
               "38m endpoint within 40m tolerance")
        assert(!RouteGeometrySupport.crossProviderDestinationConfirms(expected: expB, destinationRoute: naver38,
                                                                       pinToleranceM: 35),
               "38m endpoint exceeds 35m tolerance")
    }

    static func main() {
        verifyPreviewSendPolicy()
        verifyEarlyHandoff()
        verifyDuplicateTimerRoadMismatch()
        verifyMinimumLeadPolicy()
        verifyFixedRangeAndStandalonePolicy()
        verifyEndpointSnapAndViaConfirmation()
        verifyViaDirectAndCrossProviderConfirmation()
        let roads: [RouteGeometrySupport.RoadSpan] = [
            .init(name: "일반", startM: 0, endM: 1000, highway: false),
            .init(name: "간선 A", startM: 1000, endM: 7000, highway: true),
            .init(name: "간선 A", startM: 7000, endM: 23000, highway: true),
            .init(name: "일반", startM: 23000, endM: 24000, highway: false),
            .init(name: "짧은 간선", startM: 24000, endM: 28000, highway: true),
            .init(name: "일반", startM: 28000, endM: 33000, highway: false)
        ]
        let windows = RouteGeometrySupport.highwayAnchorWindows(roads: roads, routeLength: 33000, manualStops: [])
        assert(windows.count == 2 && windows.first?.range == (1500...5000) && windows.last?.range == (19500...22500) && windows.first?.preferLate == false && windows.last?.preferLate == true, "Early and exit-side anchors for one long continuous motorway, not repeated sections")
        assert(RouteGeometrySupport.highwayAnchorWindows(roads: roads, routeLength: 33000, manualStops: [3000]).count == 1,
            "Early manual stop already protects motorway; exit anchor retained")
        assert(RouteGeometrySupport.highwayAnchorWindows(roads: roads, routeLength: 33000, manualStops: [22000]).first?.range == (1500...5000),
            "Late manual stop does not protect early corridor")
        let iso = ISO8601DateFormatter()
        let t2027 = iso.date(from: "2026-12-31T15:00:00Z")!
        let t2026 = iso.date(from: "2026-12-31T14:59:59Z")!
        assert(NationalEVTollPolicy.is2027(t2027) && !NationalEVTollPolicy.is2027(t2026), "KST tariff boundary")
        let a = NationalEVTollPolicy.Gate(standardWon: 4_400, sdkEVWon: 3_080, verifiedNational: true)
        let b = NationalEVTollPolicy.Gate(standardWon: 4_700, sdkEVWon: 3_290, verifiedNational: true)
        let c = NationalEVTollPolicy.Gate(standardWon: 2_500, sdkEVWon: 1_750, verifiedNational: true)
        let result = NationalEVTollPolicy.evaluate(standard: 11_600, electric: 8_120, gates: [a,b,c], at: t2027)
        assert(result.currentWon == 9_280 && result.suspectedOldRate, "verified old-rate charges, 2027 estimate")
        assert(NationalEVTollPolicy.gateEstimate(a, at: t2027) == 3_520, "eligible gate rate")
        assert(NationalEVTollPolicy.gateEstimate(a, at: t2026) == nil, "don't apply 2027 retroactively")
        let unknown = NationalEVTollPolicy.Gate(standardWon: 2_500, sdkEVWon: 1_750, verifiedNational: false)
        assert(NationalEVTollPolicy.evaluate(standard: 11_600, electric: 8_120, gates: [a,b,unknown], at: t2027).currentWon == nil, "unknown toll blocks route total")
        assert(NationalEVTollPolicy.evaluate(standard: 11_600, electric: 8_120, gates: [a,b], at: t2027).currentWon == nil, "unreconciled gate list blocks route total")
        assert(NationalEVTollPolicy.evaluate(standard: 11_600, electric: 8_120, gates: [a,a,b,c], at: t2027).currentWon == nil, "duplicate charge")
        let recent = NationalEVTollPolicy.Gate(standardWon: 4_400, sdkEVWon: 3_520, verifiedNational: true)
        let correct = NationalEVTollPolicy.evaluate(standard: 4_400, electric: 3_520, gates: [recent], at: t2027)
        assert(correct.currentWon == 3_520 && !correct.suspectedOldRate, "current SDK not discounted twice")
        let ineligible = NationalEVTollPolicy.Gate(standardWon: 4_400, sdkEVWon: 4_400, verifiedNational: true)
        assert(NationalEVTollPolicy.gateEstimate(ineligible, at: t2027) == nil, "no inferred discount")
        let tinyUnchanged = NationalEVTollPolicy.Gate(standardWon: 50, sdkEVWon: 50, verifiedNational: true)
        let tinyZero = NationalEVTollPolicy.Gate(standardWon: 10, sdkEVWon: 0, verifiedNational: true)
        assert(NationalEVTollPolicy.gateEstimate(tinyUnchanged, at: t2027) == nil, "tolerance does not prove unchanged discount")
        assert(NationalEVTollPolicy.gateEstimate(tinyZero, at: t2027) == nil, "zero SDK charge is not positive discount corroboration")
        assert(NationalEVTollPolicy.gateEstimate(.init(standardWon: 1800, sdkEVWon: 1260, verifiedNational: true), at: t2027) == 1440, "2027 verified national example: Yangju mainline")
        assert(!TollPreviewRouteBasis.requiresSDKQuote(displayedFare: 0), "Explicit map zero skips unrelated SDK route comparison")
        assert(TollPreviewRouteBasis.requiresSDKQuote(displayedFare: nil), "Unknown fare must not be treated as zero")
        assert(TollPreviewRouteBasis.requiresSDKQuote(displayedFare: 1200), "Paid route still requires SDK comparison")
        assert(TollPreviewRouteBasis.validated.fare(original: 0, validated: nil) == nil, "Do not import original free fare into re-routed unknown quote")
        assert(TollPreviewRouteBasis.validated.fare(original: 0, validated: 1200) == 1200, "Paid re-route overrides original free quote")
        assert(TollPreviewRouteBasis.original.fare(original: 0, validated: 1200) == 0, "Display original route quote, not unverified auto-pin re-route")
        assert(TollPreviewRouteBasis.original.fare(original: -1, validated: nil) == nil, "Negative provider sentinel is unknown")
        assert(TollPreviewRouteBasis.original.waypoints(original: ["manual A", "manual B"], merged: ["manual A", "auto P", "manual B"]) == ["manual A", "manual B"], "unverified pins never change displayed original route's quote")
        assert(TollPreviewRouteBasis.validated.waypoints(original: ["manual A", "manual B"], merged: ["manual A", "auto P", "manual B"]) == ["manual A", "auto P", "manual B"], "validated display keeps its exact waypoint sequence")
        assert(TollPreviewRouteBasis.original.waypoints(original: [String](), merged: ["auto P"]).isEmpty, "original route with no manual stops ignores unverified automatic stops")
        struct ShippedCatalog: Decodable { let gates: [NationalEVTollPolicy.CatalogGate] }
        let catalog = try! JSONDecoder().decode(ShippedCatalog.self, from: Data(contentsOf: URL(fileURLWithPath: "TeslaBLELogger/NationalTollGates.json"))).gates
        for name in ["고양", "통일로", "양주", "송추", "별내", "불암산"] {
            let row = catalog.first { $0.name == name && $0.routeNo == "100" }!
            assert(NationalEVTollPolicy.verifiedNationalGate(name: name, roadName: "수도권제1순환고속도로", lat: row.lat, lon: row.lon, catalog: catalog), "correct north ring station: " + name)
            assert(!NationalEVTollPolicy.verifiedNationalGate(name: name, roadName: "무안광주고속도로", lat: row.lat, lon: row.lon, catalog: catalog), "wrong old road must not match: " + name)
        }
        let southwest = catalog.first { $0.name == "동함평" && $0.routeNo == "600" }!
        assert(NationalEVTollPolicy.verifiedNationalGate(name: southwest.name, roadName: "무안광주고속도로", lat: southwest.lat, lon: southwest.lon, catalog: catalog), "actual route 600 remains intact")
        assert(!NationalEVTollPolicy.verifiedNationalGate(name: southwest.name, roadName: "수도권제1순환고속도로", lat: southwest.lat, lon: southwest.lon, catalog: catalog), "no blanket 600 alias")
        let fixture = NationalEVTollPolicy.CatalogGate(name: "합성 A", routeNo: "001", routeName: "합성선A", lat: 37.0, lon:127.0)
        assert(NationalEVTollPolicy.verifiedNationalGate(name: "합성 A TG", roadName: "합성고속도로", lat: 37.0004, lon:127.0, catalog:[fixture]), "gate and road identity")
        assert(!NationalEVTollPolicy.verifiedNationalGate(name:"합성 B TG", roadName:"합성고속도로",lat:37.0004,lon:127.0,catalog:[fixture]), "different gate")
        assert(!NationalEVTollPolicy.verifiedNationalGate(name:"합성 A TG", roadName:"지방도로",lat:37.0004,lon:127.0,catalog:[fixture]), "different road")
        assert(!NationalEVTollPolicy.verifiedNationalGate(name:"합성 A TG", roadName:"합성고속도로",lat:37.01,lon:127.0,catalog:[fixture]), "coordinate mismatch")
        assert(!NationalEVTollPolicy.verifiedNationalGate(name:"합성 A TG", roadName:"합성고속도로",lat:37.0004,lon:127.0,catalog:[fixture,fixture]), "ambiguity")

        let sparse = [point(0, 0, 0), point(1000, 0, 1000)]
        let dense = (0...10).map { point(Double($0 * 100), 0, Double($0 * 100)) }
        let query = [point(500, 30, 0), point(-20, 0, 20)]
        let ds = RouteGeometrySupport.distances(from: query, to: sparse)
        assert(abs(ds[0] - 30) < 0.01, "distance to middle of segment, not vertex")
        assert(abs(ds[1] - 20) < 0.01, "projection clamps to segment endpoint")
        assert(RouteGeometrySupport.isFaithful(sparse, dense), "same geometry with different sampling")
        assert(RouteGeometrySupport.isFaithful(dense, sparse), "same geometry both directions")

        assert(RouteGeometrySupport.orderedTollGeometryMatches(sparse, dense),
               "same ordered route can reuse configured toll estimate")
        let reversed = [point(1000, 0, 0), point(0, 0, 1000)]
        assert(!RouteGeometrySupport.orderedTollGeometryMatches(sparse, reversed),
               "reverse route must not inherit toll estimate")
        assert(!RouteGeometrySupport.corroboratedTollGeometryMatches(sparse, reversed),
               "reverse route never inherits corroborated quote")
        let longBase = [point(0, 0, 0), point(236000, 0, 236000)]
        let longDrift = [point(0, 0, 0), point(236000, 0, 236500)]
        assert(RouteGeometrySupport.corroboratedTollGeometryMatches(longBase, longDrift),
               "long-route arclength drift only, requires independent standard toll and gate evidence")
        let longFork = [point(0,0,0), point(118000,300,118000), point(236000,0,236500)]
        assert(!RouteGeometrySupport.corroboratedTollGeometryMatches(longBase,longFork),
               "different geometry must not inherit toll quote")
        let doubled = [point(0, 0, 0), point(1000, 0, 1000), point(0, 0, 2000), point(1000, 0, 3000)]
        assert(!RouteGeometrySupport.orderedTollGeometryMatches(sparse, doubled),
               "extra traversal on same line is not the selected toll route")

        let interpolated = RouteGeometrySupport.sampled(sparse, step: 60)
        assert(interpolated.first?.alongM == 0 && interpolated.last?.alongM == 1000, "sample endpoints")
        assert(interpolated.contains { $0.alongM == 480 }, "interpolate sparse route")
        let alternate = [point(0, 0, 0), point(100, 100, 141.42), point(500, 100, 541.42),
                         point(900, 0, 953.73), point(1000, 0, 1053.73)]
        let candidates = RouteGeometrySupport.sampled(alternate, step: 40)
        let separated = RouteGeometrySupport.distances(from: candidates, to: sparse)
        let runs = RouteGeometrySupport.runs(points: candidates, distances: separated)
        assert(!runs.isEmpty && runs[0].lowerBound > 0, "short departing and rejoining branch found")
        assert(candidates[runs[0].upperBound].alongM < candidates.last!.alongM, "pin before merge")
        assert(!RouteGeometrySupport.isFaithful(sparse, alternate), "same-length reroute on different road rejected")
        // Third route overlapping the alternate must not erase its difference from sparse:
        // caller checks pairs independently rather than reducing distances over a union.
        let shared = RouteGeometrySupport.distances(from: candidates, to: alternate)
        assert(RouteGeometrySupport.runs(points: candidates, distances: shared).isEmpty,
               "same-route comparison gives no divergent branch")
        assert(!runs.isEmpty, "other pair still differs")

        let oneWobble = [point(0, 0, 0), point(40, 0, 40), point(80, 100, 80),
                         point(120, 0, 120), point(160, 0, 160)]
        let wobbleDist = [0.0, 0, 100, 0, 0]
        assert(RouteGeometrySupport.runs(points: oneWobble, distances: wobbleDist).isEmpty,
               "isolated sample is not a branch")
        assert(RouteGeometrySupport.runs(points: candidates, distances: []).isEmpty, "mismatch fails closed")
        assert(!RouteGeometrySupport.isFaithful(sparse, []), "empty geometry is not verified")
        assert(RouteGeometrySupport.distances(from: query, to: []).allSatisfy { !$0.isFinite }, "empty target fails closed")
        assert(RouteGeometrySupport.sampled(sparse, step: 0).isEmpty, "invalid step rejected")

        // Exercise branches of the spatial index against analytic on-line distances.
        let many = (0...1000).map { point(Double($0 * 10), 0, Double($0 * 10)) }
        let manyQueries = [point(3, 17, 0), point(4999, -12, 0), point(10005, 0, 0)]
        let indexed = RouteGeometrySupport.distances(from: manyQueries, to: many)
        for (actual, expected) in zip(indexed, [17.0, 12.0, 5.0]) {
            assert(abs(actual - expected) < 0.01, "indexed nearest segment")
        }

        typealias Branch = RouteGeometrySupport.BranchCandidate
        let choices = [
            Branch(alongM: 400, score: -100, radiusM: 45, requirements: [0]),
            Branch(alongM: 480, score: -120, radiusM: 45, requirements: [0, 2]),
            Branch(alongM: 8000, score: -900, radiusM: 200, requirements: [1]),
            Branch(alongM: 510, score: -200, radiusM: 45, requirements: [3])
        ]
        assert(RouteGeometrySupport.selectBranchIndices(choices, orderedRequirements: [0, 1, 2, 3], cap: 1, early: true) == [1],
               "earliest short branch gets limited pin before stronger late branch")
        assert(RouteGeometrySupport.selectBranchIndices(choices, orderedRequirements: [0, 1, 2, 3], cap: 4, early: false) == [1, 2],
               "shared requirements covered once; overlapping switch radii blocked")
        assert(RouteGeometrySupport.selectBranchIndices(choices, orderedRequirements: [0, 1], cap: 0, early: false).isEmpty,
               "no slots means no pins")

        let redundant = [
            Branch(alongM: 1000, score: 0, radiusM: 45, requirements: [0]),
            Branch(alongM: 2000, score: 0, radiusM: 45, requirements: [0, 1]),
            Branch(alongM: 3000, score: 0, radiusM: 45, requirements: [])
        ]
        assert(RouteGeometrySupport.removableBranchIndices(redundant) == [2, 0],
               "only remove auto pins that preserve known branch coverage")
        assert(RouteGeometrySupport.removableBranchIndices([redundant[1]]).isEmpty,
               "retain sole pin differentiating a known branch")
        assert(RouteGeometrySupport.removableBranchIndices([redundant[2]]) == [0],
               "detour-only pin may be removed if a fresh route check passes")
        assert(RouteGeometrySupport.removableBranchIndices([]).isEmpty, "zero-pin baseline")
        let longBranch = (1...8).map {
            Branch(alongM: Double($0 * 15000), score: Double($0), radiusM: 45, requirements: [0])
        }
        assert(RouteGeometrySupport.selectBranchIndices(longBranch, orderedRequirements: [0],
                                                        cap: 10, early: false).count == 1,
               "a long single divergence starts with one pin, not distance-based fill")
        let closeRadius = RouteGeometrySupport.branchSwitchRadius(separationM: 90)
        assert(closeRadius != nil && closeRadius! < 45,
               "a 90m deviation can use the same safe radius rule below former 120m gate")

        let interpolatedPoint = RouteGeometrySupport.point(at: 425, in: sparse)!
        assert(abs(interpolatedPoint.lon * metersPerLon - 425) < 0.01,
               "turn/anchor lookup interpolates rather than snapping to a sparse vertex")
        assert(RouteGeometrySupport.point(at: -1, in: sparse) == nil, "out-of-range lookup fails")
        let partial = RouteGeometrySupport.partialBranchIndices(choices, requeryDistances: [10, 85, 20, 60])
        assert(partial == [0, 2], "failed full reroute retains only branch pins actually passed")
        assert(RouteGeometrySupport.partialBranchIndices(choices, requeryDistances: nil) == [0, 1, 2, 3],
               "no response permits geometry-only fallback, not verification")
        let noBranch = Branch(alongM: 1200, score: 0, radiusM: 0, requirements: [])
        assert(RouteGeometrySupport.partialBranchIndices([noBranch], requeryDistances: nil).isEmpty,
               "ordinary gap-fill pins must not become an unverified divergent fallback")
        assert(RouteGeometrySupport.partialBranchIndices(choices, requeryDistances: [10]).isEmpty,
               "bad requery alignment fails closed")
        let checked = RouteGeometrySupport.PartialSummary(requirements: 1, count: 1, proximityChecked: true)
        let unchecked = RouteGeometrySupport.PartialSummary(requirements: 3, count: 3, proximityChecked: false)
        assert(RouteGeometrySupport.prefersPartial(checked, to: unchecked),
               "a checked branch pin is preferred to geometry-only guesses")
        assert(RouteGeometrySupport.branchSwitchRadius(separationM: 1000, maximumM: 600,
                                                       previousAnchorDistanceM: 100) == 45,
               "pin radius cannot include a nearby prior manual anchor or origin")
        assert(RouteGeometrySupport.branchSwitchRadius(separationM: 1000, previousAnchorDistanceM: 25) == nil,
               "loop-back pin too close to previous anchor rejected")

        let radius = RouteGeometrySupport.branchSwitchRadius(separationM: 100)!
        assert(radius == 45, "branch radius stays within exclusive corridor")
        assert(!RouteGeometrySupport.branchSwitchReached(distanceM: 70, accuracyM: 5, radiusM: radius), "premature transition blocked")
        assert(!RouteGeometrySupport.branchSwitchReached(distanceM: 30, accuracyM: 20, radiusM: radius), "uncertain position blocked")
        assert(RouteGeometrySupport.branchSwitchReached(distanceM: 20, accuracyM: 5, radiusM: radius), "confirmed proximity allows transition")
        assert(RouteGeometrySupport.branchSwitchRadius(separationM: 30) == nil, "too-close parallel lanes are not enforceable")
        assert(RouteGeometrySupport.branchSwitchRadius(separationM: 300, maximumM: 3000, minimumM: 200) == nil,
               "highway minimum ensures early highway branch pin is not used")
        assert(RouteGeometrySupport.branchSwitchRadius(separationM: 1000, maximumM: 3000, minimumM: 200) == 450,
               "well-separated highway branches can switch earlier")
        assert(RouteGeometrySupport.branchSwitchRadius(separationM: 1000, maximumM: 150, minimumM: 200) == nil,
               "invalid bound rejected")
        assert(!RouteGeometrySupport.branchSwitchReached(distanceM: 5, accuracyM: 26, radiusM: 450),
               "poor accuracy is never allowed even for large branch radii")
        assert(!RouteGeometrySupport.branchSwitchReached(distanceM: 5, accuracyM: -1, radiusM: radius), "invalid accuracy blocked")
        // 0.8.27 screenshot-case type: two branch pins, reroute still deviates on a
        // short close parallel road (elevated vs surface). The close branch must be
        // detected and the reroute rejected; a pin-forced reroute matching the base
        // geometry verifies. Synthetic only, no personal route.
        let baseRoute = (0...100).map { point(Double($0 * 100), 0, Double($0 * 100)) }
        var deviated = baseRoute
        for i in 40...42 { deviated[i] = point(Double(i * 100), 50, Double(i * 100)) }
        let deviatedSamples = RouteGeometrySupport.sampled(deviated, step: 40)
        let deviatedDistances = RouteGeometrySupport.distances(from: deviatedSamples, to: baseRoute)
        assert(!RouteGeometrySupport.runs(points: deviatedSamples, distances: deviatedDistances,
                                          minSeparation: 35, minLength: 60).isEmpty,
               "short close parallel branch detected")
        assert(!RouteGeometrySupport.isFaithful(baseRoute, deviated),
               "reroute on close parallel road is not verified")
        assert(RouteGeometrySupport.isFaithful(baseRoute, baseRoute),
               "pin-forced reroute matching base geometry verifies")
        // Safety cap: more branches than the cap selects at most the cap.
        let manyBranches = (0..<15).map {
            Branch(alongM: Double($0 * 1000), score: 0, radiusM: 45, requirements: [$0])
        }
        assert(RouteGeometrySupport.selectBranchIndices(
            manyBranches, orderedRequirements: Array(0..<15), cap: 10, early: false).count == 10,
               "branch selection respects the 10-pin safety cap")
        print("RouteGeometrySmoke passed")
    }
}
