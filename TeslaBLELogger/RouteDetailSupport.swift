import Foundation

/// Immutable confirmation token. A route edit/advance between opening a card
/// and confirming must not silently retarget a different leg.
struct ActiveRestStopInsertion: Equatable {
    let facilityID: String
    let planID: String
    let currentStopID: UUID
    let previousStopID: UUID?
    let nextStopID: UUID
    let remainingInsertionIndex: Int
    let previousName: String?
    let nextName: String
}

/// Read-only full-route detail requests. Provider-specific waypoint limits
/// avoid serial requests for an ordinary journey. Never drop a remaining stop.
enum RouteDetailSupport {
    static func chunks<T>(_ stops: [T], maxWaypoints: Int = 5) -> [[T]] {
        let size = max(1, min(30, maxWaypoints) + 1)
        return stride(from: 0, to: stops.count, by: size).map {
            Array(stops[$0..<min($0 + size, stops.count)])
        }
    }

    // A closed panel still keeps its current trip snapshot. No additional 30s
    // network loop when hidden: share the ordinary 5-minute ETA refresh.
    static func shouldRefresh(keyChanged: Bool, inFlight: Bool, hasRoute: Bool,
                              elapsed: TimeInterval, movedM: Double, offsetM: Double?,
                              visible: Bool) -> Bool {
        if keyChanged { return true }
        guard !inFlight else { return false }
        if !hasRoute { return elapsed >= 30 }
        if elapsed >= 300 { return true }
        if let offsetM, offsetM >= (visible ? 75 : 100),
           elapsed >= (visible ? 15 : 60) { return true }
        return visible && elapsed >= 30 && movedM >= 300
    }

    static func shouldCheckDeviation(elapsed: TimeInterval, visible: Bool) -> Bool {
        elapsed >= (visible ? 15 : 60)
    }

    /// 마지막 경유지에서 최종 목적지 전송 직후에는 안내 재조회로 잠깐 비어도 펼친 상세를 유지.
    /// 도착/사용자 종료/불일치로 접힌 그룹은 되살리지 않는다.
    static func keepsFinalPanel(autoSwitch: Bool, stopIndex: Int, stopCount: Int, held: Bool) -> Bool {
        autoSwitch && stopCount > 1 && stopIndex == stopCount - 1 && !held
    }

    /// Locate a facility on one unambiguous future leg. Each provider-specific
    /// geometry projection is supplied by the caller, not straight-line stop order.
    static func insertionLeg(candidateOffsets: [(leg: Int, offsetM: Double, alongM: Double)],
                             currentAlongM: Double, legEndsM: [Double]) -> Int? {
        guard currentAlongM.isFinite, currentAlongM >= 0, !legEndsM.isEmpty,
              legEndsM.allSatisfy({ $0.isFinite && $0 > 0 }),
              zip(legEndsM, legEndsM.dropFirst()).allSatisfy({ $0.0 < $0.1 }),
              currentAlongM < (legEndsM.last ?? 0) else { return nil }
        // Include plausible projections behind the current position when testing
        // ambiguity: a loop must not quietly convert a passed facility into a future one.
        let candidates = candidateOffsets.filter { item in
            guard legEndsM.indices.contains(item.leg), item.offsetM.isFinite,
                  item.offsetM >= 0, item.offsetM <= 500, item.alongM.isFinite else { return false }
            let start = item.leg == 0 ? 0 : legEndsM[item.leg - 1]
            return item.alongM >= start && item.alongM <= legEndsM[item.leg]
        }.sorted { $0.offsetM < $1.offsetM }
        guard let best = candidates.first, best.alongM >= currentAlongM + 30,
              !legEndsM.contains(where: { abs($0 - best.alongM) <= 50 }),
              !candidates.dropFirst().contains(where: {
                  $0.leg != best.leg && $0.offsetM <= best.offsetM + 80
              }) else { return nil }
        return best.leg
    }

    static func insertionIndex(_ proposal: ActiveRestStopInsertion, currentPlanID: String,
                               stopIDs: [UUID], currentIndex: Int, registeredFacilities: [UUID: String]) -> Int? {
        guard !proposal.facilityID.isEmpty, proposal.planID == currentPlanID,
              currentIndex >= 0, currentIndex < stopIDs.count - 1,
              stopIDs[currentIndex] == proposal.currentStopID,
              proposal.remainingInsertionIndex >= 0,
              proposal.remainingInsertionIndex < stopIDs.count - currentIndex,
              !registeredFacilities.values.contains(proposal.facilityID) else { return nil }
        let index = currentIndex + proposal.remainingInsertionIndex
        guard stopIDs[index] == proposal.nextStopID,
              (index > 0 ? stopIDs[index - 1] : nil) == proposal.previousStopID else { return nil }
        return index
    }

    /// Do not use ordinary waypoint lead distance for a real rest stop. A fresh,
    /// accurate fix and actual Park telemetry are required, not mainline proximity.
    static func restVisitEvidence(distanceM: Double, accuracyM: Double, parked: Bool,
                                  speedKmh: Double?, sampleAge: TimeInterval) -> Bool {
        guard parked, sampleAge.isFinite, sampleAge >= 0, sampleAge <= 5,
              distanceM.isFinite, distanceM >= 0, accuracyM.isFinite,
              accuracyM >= 0, accuracyM <= 25, distanceM + accuracyM <= 120 else { return false }
        return speedKmh.map { $0.isFinite && abs($0) <= 2 } ?? true
    }

    /// Preserve every existing stop-specific early switch setting across insertion.
    static func insertingSwitchDistance(in existing: [Double]?, stopCount: Int,
                                        at index: Int, defaultM: Double) -> [Double]? {
        guard let existing, index >= 0, index < stopCount else { return existing }
        var aligned = (0..<stopCount).map { existing.indices.contains($0) ? existing[$0] : defaultM }
        aligned.insert(defaultM, at: index)
        return aligned
    }

    struct QueueActivity: Equatable {
        var showsRoute: Bool
        var allowsAutomation: Bool
    }

    /// A saved queue is not evidence of a live journey. Its settings/history
    /// remain available for manual cancellation while dashboard/automation wait.
    static func queueActivity(held: Bool, arrived: Bool, ended: Bool, parkedLong: Bool,
                              recentlyRequested: Bool, matchingVehicle: Bool, conflictingVehicle: Bool,
                              confirmedContinuity: Bool, restoredTravelContinuity: Bool,
                              confirmedArrivedRestStop: Bool = false) -> QueueActivity {
        if ended || parkedLong { return QueueActivity(showsRoute: false, allowsAutomation: false) }
        if held || arrived {
            // Rest stop arrival is a real waypoint, not the journey's final
            // destination. Keep the dashboard folded until its next send succeeds.
            return QueueActivity(showsRoute: false,
                allowsAutomation: arrived && confirmedArrivedRestStop && !conflictingVehicle)
        }
        if conflictingVehicle { return QueueActivity(showsRoute: false, allowsAutomation: false) }
        let active = recentlyRequested || matchingVehicle || confirmedContinuity
        return QueueActivity(showsRoute: active || restoredTravelContinuity,
                             allowsAutomation: active)
    }

    static func requestOptions(priority: String) -> (priority: String, avoid: String?) {
        switch priority {
        case "FREE": return ("RECOMMEND", "toll")
        case "TIME": return ("TIME", nil)
        default: return ("RECOMMEND", nil)
        }
    }
}

/// Pure policy for rest-site identity, route-suffix reuse and charger status.
/// Coordinates are never retained by this helper or logged.
enum RestAreaSupport {
    static func baseName(_ name: String) -> String {
        var text = name.replacingOccurrences(of: " ", with: "")
        if let open = text.firstIndex(of: "(") { text = String(text[..<open]) }
        if let range = text.range(of: "휴게소") { text = String(text[..<range.lowerBound]) }
        // Explicit source-name aliases, not substring/fuzzy matching.
        switch text {
        case "서울만남의광장", "서울만남": return "서울만남"
        default: return text
        }
    }

    static func normalizeDirection(_ text: String) -> String {
        var value = text
        for token in ["방향", "방면", "(", ")", "[", "]", "{", "}", "（", "）", "【", "】"] {
            value = value.replacingOccurrences(of: token, with: "")
        }
        value = value.components(separatedBy: .whitespacesAndNewlines).joined()
        return value
    }

    static func normalizedRoad(_ name: String) -> String {
        var value = name.components(separatedBy: .whitespacesAndNewlines).joined()
        for suffix in ["고속도로", "고속국도", "자동차전용도로", "선"] where value.hasSuffix(suffix) {
            value = String(value.dropLast(suffix.count)); break
        }
        return value
    }

    struct Site {
        var name: String
        var route: String = ""
        var direction: String = ""
        var officialCode: String = ""
        var serviceCode: String = ""
    }

    /// Treat only corroborated same physical facilities as one card. Different
    /// named roads/directions stay separate even when their coordinates are close.
    static func equivalent(_ lhs: Site, _ rhs: Site,
                           spatialM: Double, alongM: Double) -> Bool {
        guard spatialM.isFinite, alongM.isFinite, spatialM >= 0, alongM >= 0 else { return false }
        let a = normalizeDirection(lhs.direction), b = normalizeDirection(rhs.direction)
        guard a.isEmpty || b.isEmpty || a == b else { return false }
        let lhsRoad = normalizedRoad(lhs.route), rhsRoad = normalizedRoad(rhs.route)
        guard lhsRoad.isEmpty || rhsRoad.isEmpty || lhsRoad == rhsRoad else { return false }
        let official = !lhs.officialCode.isEmpty && lhs.officialCode == rhs.officialCode
        let service = !lhs.serviceCode.isEmpty && lhs.serviceCode == rhs.serviceCode
        let lhsName = baseName(lhs.name), rhsName = baseName(rhs.name)
        let sameName = !lhsName.isEmpty && lhsName == rhsName
        guard official || service || sameName else { return false }
        if official || service { return spatialM <= 250 && alongM <= 300 }
        // One direction/road being unknown is not a license to merge far-away sites.
        // Both known road+direction is stronger than a guide text on carriageway.
        let corroborated = !lhsRoad.isEmpty && lhsRoad == rhsRoad && !a.isEmpty && a == b
        let limit = corroborated ? 250.0 : (lhsRoad.isEmpty && rhsRoad.isEmpty && a.isEmpty && b.isEmpty ? 80.0 : 160.0)
        return spatialM <= limit && alongM <= limit + 50
    }

    /// Reuse only a geometrically ordered suffix. Verify both original and new
    /// geometry via samples; reversed paths, loops, shortcuts and nearby roads fail.
    static func isOrderedSuffix(oldLength: Double, newLength: Double,
                                forward: [(alongM: Double, offsetM: Double)],
                                backward: [(alongM: Double, offsetM: Double)]) -> Bool {
        guard oldLength.isFinite, newLength.isFinite, oldLength > 0, newLength > 0,
              forward.count >= 2, backward.count >= 2, let first = forward.first, let last = forward.last,
              backward.first != nil, let backLast = backward.last else { return false }
        let lengthSlack = max(100, min(300, newLength * 0.004))
        guard abs(oldLength - last.alongM) <= 75, abs(newLength - backLast.alongM) <= 75,
              abs(oldLength - first.alongM - newLength) <= lengthSlack else { return false }
        for projections in [forward, backward] {
            var previous = -Double.infinity
            for match in projections {
                guard match.alongM.isFinite, match.offsetM.isFinite, match.offsetM <= 45,
                      match.alongM >= previous - 20 else { return false }
                previous = match.alongM
            }
        }
        return true
    }

    /// Complete, recognized live states only. Communication errors (1), unknown
    /// state (0/9), and unexpected values are not unavailable/zero.
    static func liveAvailability(_ statuses: [Int], stale: Bool = false) -> Int? {
        guard !stale, !statuses.isEmpty, statuses.allSatisfy({ (2...5).contains($0) }) else { return nil }
        return statuses.filter { $0 == 2 }.count
    }

    /// A repeated charger row is not another connector. Prefer the later valid
    /// observation; identical/undated contradictory statuses are unknown.
    static func coalescedStatus(lhs: Int, lhsDate: String?, rhs: Int, rhsDate: String?) -> Int {
        let a = lhsDate ?? "", b = rhsDate ?? ""
        if a.count == 14, b.count == 14, a != b { return a > b ? lhs : rhs }
        return lhs == rhs ? lhs : 9
    }

    /// Same station/charger ID is one observation, not another connector.
    static func uniqueRows<Row, Key: Hashable>(_ rows: [Row], key: (Row) -> Key,
                                               merge: (Row, Row) -> Row) -> [Key: Row] {
        var result: [Key: Row] = [:]
        for row in rows {
            let id = key(row)
            result[id] = result[id].map { merge($0, row) } ?? row
        }
        return result
    }

    static func knownConnectorType(_ type: Int) -> Bool { (1...10).contains(type) }
    static func mayRetry(attempts: Int, maximum: Int = 3) -> Bool { attempts < maximum }
}


/// Kakao SDK route estimate, not a payment record.
struct RouteTollGate: Equatable, Identifiable {
    let id: String
    let name: String
    /// Route distance remaining, or distance since the gate when isJustPassed is true.
    let distanceM: Double
    let expectedWon: Int?
    let isJustPassed: Bool
}

/// Pure, route-relative selection. Uses the SDK's remaining distance from each gate,
/// not a nearest-coordinate search that can pick a gate on another carriageway.
struct LiveTollSupport {
    struct Gate: Equatable {
        let id: String
        let name: String
        let remainM: Double
        let expectedWon: Int?
    }

    struct Snapshot: Equatable {
        var upcoming: [RouteTollGate] = []
        var nearest: RouteTollGate?
    }

    private var previousRemain: Double?
    private var previousAt: Date?
    private var passed: Set<String> = []
    private var approached: Set<String> = []
    private var lastPassed: (gate: Gate, at: Date)?

    /// The SDK header does not distinguish an unpriced/ticket-entry zero from a
    /// genuinely zero-price passage. Do not claim free passage on that basis.
    static func expectedFare(_ value: Int) -> Int? { value > 0 ? value : nil }

    static func isFresh(_ sourceAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(sourceAt)
        return age >= -2 && age <= 5
    }

    static func validRemaining(_ value: Double, total: Double) -> Bool {
        value.isFinite && total.isFinite && total > 0 && value >= 0 && value <= total + 20
    }

    /// Duplicate SDK highway listings for the same nearby route node get one
    /// record. Contradictory estimates are not added or silently overwritten.
    static func deduplicated(_ input: [Gate]) -> [Gate] {
        var result: [Gate] = []
        for gate in input.sorted(by: { $0.remainM > $1.remainM }) {
            if let matching = result.lastIndex(where: {
                $0.name == gate.name && abs($0.remainM - gate.remainM) <= 20
            }) {
                let old = result[matching]
                result[matching] = Gate(id: old.id, name: old.name, remainM: old.remainM,
                    expectedWon: old.expectedWon == gate.expectedWon ? old.expectedWon : nil)
            } else { result.append(gate) }
        }
        return result
    }

    mutating func update(gates: [Gate], hereRemainM: Double, totalM: Double,
                         observedAt: Date, now: Date) -> Snapshot {
        guard Self.validRemaining(hereRemainM, total: totalM), Self.isFresh(observedAt, now: now) else {
            resetObservation()
            return Snapshot()
        }
        // Crossing requires two consecutive recent projected positions around the
        // same gate. Starting just beyond it, a large jump or a GPS gap is not a pass.
        if let prior = previousRemain, let previousAt {
            let dt = observedAt.timeIntervalSince(previousAt)
            let advance = prior - hereRemainM
            if dt > 0, dt <= 5, advance > 0, advance <= 250 {
                for gate in gates where !passed.contains(gate.id) {
                    let before = prior - gate.remainM
                    let after = hereRemainM - gate.remainM
                    if approached.contains(gate.id), before >= -8, before <= 125, after < -8, after >= -125 {
                        passed.insert(gate.id)
                        lastPassed = (gate, observedAt)
                    }
                }
            }
        }
        if previousAt.map({ observedAt > $0 }) ?? true {
            previousRemain = hereRemainM
            previousAt = observedAt
            for gate in gates where !passed.contains(gate.id) {
                let distance = hereRemainM - gate.remainM
                if distance >= 0, distance <= 125 { approached.insert(gate.id) }
            }
        }
        var upcoming: [RouteTollGate] = []
        for gate in gates where !passed.contains(gate.id) {
            let distance = hereRemainM - gate.remainM
            guard distance >= 0 else { continue }
            upcoming.append(RouteTollGate(id: gate.id, name: gate.name, distanceM: distance,
                expectedWon: gate.expectedWon, isJustPassed: false))
        }
        let recent = lastPassed.flatMap { item -> RouteTollGate? in
            let distance = item.gate.remainM - hereRemainM
            let elapsed = now.timeIntervalSince(item.at)
            guard elapsed >= 0, elapsed <= 5, distance >= -8, distance <= 150 else { return nil }
            return RouteTollGate(id: item.gate.id, name: item.gate.name, distanceM: max(0, distance),
                expectedWon: item.gate.expectedWon, isJustPassed: true)
        }
        if recent == nil { lastPassed = nil }
        return Snapshot(upcoming: upcoming, nearest: recent ?? upcoming.first)
    }

    mutating func resetObservation() {
        previousRemain = nil
        previousAt = nil
        lastPassed = nil
        approached = []
        // Retain crossed IDs for this route so jitter/stale GPS cannot replay a gate.
        // A new route receives a fresh LiveTollSupport instance.
    }
}

/// ETA readings are based only on reported distances/times; never confuse a
/// provider's complete route with the remaining part after the current stop.
enum FinalETASupport {
    struct Amount: Equatable {
        let seconds: Double
        let meters: Double
        var valid: Bool { seconds.isFinite && seconds >= 0 && meters.isFinite && meters >= 0 }
        static let zero = Amount(seconds: 0, meters: 0)
        func adding(_ other: Amount) -> Amount {
            Amount(seconds: seconds + other.seconds, meters: meters + other.meters)
        }
    }

    enum Source: Equatable {
        case vehicle, vehicleAndMap, map, estimate
        var label: String {
            switch self {
            case .vehicle: return "차량"
            case .vehicleAndMap: return "차량+지도"
            case .map: return "지도"
            case .estimate: return "약"
            }
        }
    }
    struct Result: Equatable {
        let amount: Amount
        let source: Source
        var seconds: Double { amount.seconds }
        var meters: Double { amount.meters }
    }

    static func freshVehicle(minutes: Double?, km: Double?, age: TimeInterval,
                             fresh: Bool, targetMatches: Bool, sent: Bool) -> Amount? {
        guard fresh, targetMatches, sent, age >= 0, age <= 12,
              let minutes, let km else { return nil }
        let result = Amount(seconds: minutes * 60, meters: km * 1000)
        return result.valid ? result : nil
    }

    static func agrees(_ sum: Amount, with total: Amount) -> Bool {
        sum.valid && total.valid
            && abs(sum.seconds - total.seconds) <= max(3, total.seconds * 0.01)
            && abs(sum.meters - total.meters) <= max(10, total.meters * 0.01)
    }

    static func tail(sections: [Amount], expectedCount: Int, total: Amount) -> Amount? {
        guard expectedCount >= 1, sections.count == expectedCount,
              sections.allSatisfy({ $0.valid }),
              agrees(sections.reduce(.zero) { $0.adding($1) }, with: total) else { return nil }
        return sections.dropFirst().reduce(.zero) { $0.adding($1) }
    }

    /// NAVER guide metrics are per previous guide point, in ms and meters.
    /// Only split at a uniquely identified waypoint on that same geometry.
    /// If it lies between guides, apportion just the containing segment.
    static func guideTail(guides: [(alongM: Double, amount: Amount)],
                          boundaryM: Double, routeEndM: Double, total: Amount) -> Amount? {
        guard boundaryM.isFinite, routeEndM.isFinite, boundaryM >= 0,
              boundaryM <= routeEndM, !guides.isEmpty,
              guides.allSatisfy({ $0.alongM.isFinite && $0.alongM >= 0 && $0.amount.valid }),
              zip(guides, guides.dropFirst()).allSatisfy({ $0.0.alongM <= $0.1.alongM }),
              let last = guides.last, abs(last.alongM - routeEndM) <= 2,
              agrees(guides.reduce(.zero) { $0.adding($1.amount) }, with: total) else { return nil }
        var prior = 0.0
        var result = Amount.zero
        for guide in guides {
            let end = guide.alongM
            let fraction: Double
            if end <= boundaryM { fraction = 0 }
            else if prior >= boundaryM { fraction = 1 }
            else if end > prior { fraction = (end - boundaryM) / (end - prior) }
            else { return nil }
            result = result.adding(Amount(seconds: guide.amount.seconds * fraction,
                                          meters: guide.amount.meters * fraction))
            prior = end
        }
        return result.valid ? result : nil
    }

    static func select(vehicle: Amount?, tail: Amount?, isFinal: Bool,
                       provider: Amount?, fallback: Amount?) -> Result? {
        if let vehicle, vehicle.valid {
            if isFinal { return Result(amount: vehicle, source: .vehicle) }
            if let tail, tail.valid {
                let combined = vehicle.adding(tail)
                if combined.valid { return Result(amount: combined, source: .vehicleAndMap) }
            }
        }
        if let provider, provider.valid { return Result(amount: provider, source: .map) }
        if let fallback, fallback.valid { return Result(amount: fallback, source: .estimate) }
        return nil
    }
}

/// Status caption on the active route-plan card (0.8.51).
/// Normal cruising with an automatic pin shows `자동 전환 대기`; only an actual
/// hold/failure warning shows the safe-stop caption with its reason.
enum AutoRouteStatusText {
    static let waiting = "자동 전환 대기"
    static let autoSwitchLabel = "자동 전환"
    static let batchSendLabel = "일괄 전송"
    static let safeStopLabel = "안전하게 정차 후 전환"

    static func label(handoffWarning: String?, activeAutoRoutingPin: Bool, autoSwitch: Bool) -> String {
        if let handoffWarning, !handoffWarning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return safeStopLabel
        }
        if activeAutoRoutingPin { return waiting }
        return autoSwitch ? autoSwitchLabel : batchSendLabel
    }
}

/// User-facing copy for the route confirmation popup (0.8.51). Redundant
/// warnings about unverified branches collapse into one concise line; detailed
/// counts stay in diagnostics (`RouteCandidateDiagnostics`).
enum RouteConfirmationCopy {
    static let partialBranchWarning = "일부 분기 미검증 · 차량 경로가 다를 수 있음"

    /// Automatic-switch hint after the pin count. Distance criteria only; the
    /// partial-branch coverage state is shown once as `partialBranchWarning`.
    static func switchHint(verifiedCount: Int) -> String {
        "일반 1~2km·고속도로 2~5km 진입 검증 \(verifiedCount)곳"
    }

    /// Note attached to an option when not every branch could be verified.
    /// `extras` carries other caveats (e.g. free-route toll unconfirmed).
    static func note(incomplete: Bool, extras: [String] = []) -> String? {
        var parts: [String] = []
        if incomplete { parts.append(partialBranchWarning) }
        for extra in extras where !extra.isEmpty && !parts.contains(extra) { parts.append(extra) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func containsPartialWarning(_ note: String?) -> Bool {
        note?.contains(partialBranchWarning) ?? false
    }

    /// Orange pin row text. When the option carries the unified partial-branch
    /// warning it is not repeated inside the pin facts; it is the single detail
    /// line below instead.
    static func pinLine(autoWaypointCount: Int, switchHint: String, note: String?,
                        manualWaypointsEmpty: Bool) -> String {
        if autoWaypointCount == 0 {
            let remaining = manualWaypointsEmpty ? "목적지만 전송" : "수동 경유지만 전송"
            return "주황 핀: 자동 경유지 없음 · \(note ?? "지도 경로 대조 통과") · \(remaining)"
        }
        let hint = switchHint.isEmpty ? "" : " · \(switchHint)"
        let visibleNote = containsPartialWarning(note) ? nil : note
        let suffix = visibleNote.map { " · " + $0 } ?? ""
        return "주황 핀: 자동 경유지 \(autoWaypointCount)곳\(hint)\(suffix)"
    }

    /// Secondary line under the pin row. For a partially verified option this
    /// is the single user-facing warning line; the old duplicate sentences are
    /// no longer shown.
    static func pinDetail(autoWaypointsEmpty: Bool, note: String?) -> String? {
        if autoWaypointsEmpty {
            return note == nil
                ? "지도 경로가 자동 경유지 없이도 일치했어요. 차량의 실제 경로는 다를 수 있어요."
                : "자동 경유지 없이 전송해요. 차량이 선택 경로를 따를지는 확인되지 않았어요."
        }
        return note == nil ? "경유지 지정이 잘못됐을 수 있으니 지도에서 경로를 확인한 뒤 전송해 주세요." : note
    }

    /// Warning banner above the send button. nil when the pin detail line
    /// already carries the single partial-branch warning.
    static func warningBanner(autoWaypointsEmpty: Bool, note: String?) -> String? {
        if autoWaypointsEmpty {
            return note == nil
                ? "지도 경로는 일치했지만 차량의 경로는 보장하지 않아요."
                : "⚠️ 자동 경유지 없이 전송하며 차량이 다른 경로를 선택할 수 있어요."
        }
        if containsPartialWarning(note) { return nil }
        return note != nil
            ? "⚠️ 미검증 지점은 자동 경유지로 추가하지 않았어요. 차량이 다른 경로를 선택할 수 있습니다."
            : "자동 전환은 실제 주행 중 위치·진입 방향·차량 목적지가 확인될 때만 이루어져요. 차량 경로와 자동 전환을 보장하지는 않아요."
    }
}

/// Diagnostic counters for automatic waypoint planning (0.8.51). Candidate
/// generation is kept separate from verification exclusions, and standalone
/// leg mismatch is kept separate from unverified/untested legs.
struct RouteCandidateDiagnostics: Equatable {
    // Candidate generation (before any route re-verification).
    var divergenceWindows = 0
    var unresolvedAlternatives = 0
    var highwayProtectionWindows = 0
    var pooledCandidates = 0
    var selectedCandidates = 0
    var generationDroppedCorridor = 0

    // Verification exclusions.
    var geometryExcluded = 0
    var legMismatch = 0
    var legUnverified = 0
    var legSkippedAfterReject = 0
    var legQueries = 0
    var shapeOrTimeMismatches = 0
    var fullRouteRejections = 0

    var generationSummary: String {
        "후보생성: 분기구간 \(divergenceWindows)개(미분기 대안 \(unresolvedAlternatives)) · 고속보호 \(highwayProtectionWindows)구간 · 후보점 \(pooledCandidates)개 → 선택 \(selectedCandidates)곳 · 조기전환 구간 미충족 제외 \(generationDroppedCorridor)곳"
    }

    var verificationSummary: String {
        "검증제외: 기하 제외 \(geometryExcluded)곳 · 단독 불일치 \(legMismatch)곳 / 단독 미확인 \(legUnverified)곳 · 제외된 핀 이후 건너뛴 구간 \(legSkippedAfterReject)개 · 단독 조회 \(legQueries)회 · 전체 경로 형태/시간 불일치 \(shapeOrTimeMismatches)회 · 재경로 실패 \(fullRouteRejections)회"
    }

    var summary: String { generationSummary + " · " + verificationSummary }
}
