import Foundation

/// Read-only full-route detail requests. A directions request accepts at most
/// five intermediate stops plus one destination. Never drop a remaining stop.
enum RouteDetailSupport {
    static func chunks<T>(_ stops: [T]) -> [[T]] {
        stride(from: 0, to: stops.count, by: 6).map {
            Array(stops[$0..<min($0 + 6, stops.count)])
        }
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
