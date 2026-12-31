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
