import Foundation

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

    static func requestOptions(priority: String) -> (priority: String, avoid: String?) {
        switch priority {
        case "FREE": return ("RECOMMEND", "toll")
        case "TIME": return ("TIME", nil)
        default: return ("RECOMMEND", nil)
        }
    }
}
