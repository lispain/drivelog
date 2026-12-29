import Foundation

/// Read-only full-route detail requests. A directions request accepts at most
/// five intermediate stops plus one destination. Never drop a remaining stop.
enum RouteDetailSupport {
    static func chunks<T>(_ stops: [T]) -> [[T]] {
        stride(from: 0, to: stops.count, by: 6).map {
            Array(stops[$0..<min($0 + 6, stops.count)])
        }
    }

    static func requestOptions(priority: String) -> (priority: String, avoid: String?) {
        switch priority {
        case "FREE": return ("RECOMMEND", "toll")
        case "TIME": return ("TIME", nil)
        default: return ("RECOMMEND", nil)
        }
    }
}
