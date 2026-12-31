import Foundation

@main
struct RouteDetailSmoke {
    static func main() {
        for count in 0...25 {
            let stops = Array(0..<count)
            let groups = RouteDetailSupport.chunks(stops)
            precondition(groups.flatMap { $0 } == stops, "Dropped or reordered remaining stops")
            precondition(groups.allSatisfy { !$0.isEmpty && $0.count <= 6 }, "Directions API limit")
            if count > 0 {
                precondition(groups.last?.last == stops.last, "Final destination missing")
            } else {
                precondition(groups.isEmpty)
            }
        }
        precondition(RouteDetailSupport.chunks(Array(0..<7)) == [[0,1,2,3,4,5],[6]])
        let free = RouteDetailSupport.requestOptions(priority: "FREE")
        precondition(free.priority == "RECOMMEND" && free.avoid == "toll")
        let time = RouteDetailSupport.requestOptions(priority: "TIME")
        precondition(time.priority == "TIME" && time.avoid == nil)
        let recommend = RouteDetailSupport.requestOptions(priority: "RECOMMEND")
        precondition(recommend.priority == "RECOMMEND" && recommend.avoid == nil)
        precondition(RouteDetailSupport.keepsFinalPanel(autoSwitch: true, stopIndex: 2, stopCount: 3, held: false))
        precondition(!RouteDetailSupport.keepsFinalPanel(autoSwitch: true, stopIndex: 2, stopCount: 3, held: true))
        precondition(!RouteDetailSupport.keepsFinalPanel(autoSwitch: true, stopIndex: 1, stopCount: 3, held: false))
        precondition(!RouteDetailSupport.keepsFinalPanel(autoSwitch: false, stopIndex: 2, stopCount: 3, held: false))
        precondition(!RouteDetailSupport.keepsFinalPanel(autoSwitch: true, stopIndex: 0, stopCount: 1, held: false))
        // Native multi-waypoint limits keep ordinary 10-auto + 5-manual routes in one request.
        let allStops = Array(0..<16)
        precondition(RouteDetailSupport.chunks(allStops, maxWaypoints: 15) == [allStops])
        precondition(RouteDetailSupport.chunks(allStops, maxWaypoints: 30) == [allStops])
        let beyond = Array(0..<33)
        precondition(RouteDetailSupport.chunks(beyond, maxWaypoints: 30).map { $0.count } == [31, 2])
        precondition(RouteDetailSupport.chunks(beyond, maxWaypoints: 15).flatMap { $0 } == beyond)
        // Route replacement must invalidate even an outstanding request.
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: true, inFlight: true, hasRoute: true,
            elapsed: 0, movedM: 0, offsetM: nil, visible: false))
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: true, hasRoute: false,
            elapsed: 600, movedM: 2000, offsetM: 200, visible: true))
        // Opening/closing the same cached route doesn't force a request.
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 5, movedM: 5, offsetM: nil, visible: true))
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 60, movedM: 900, offsetM: 10, visible: false))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 300, movedM: 0, offsetM: nil, visible: false))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 31, movedM: 301, offsetM: 10, visible: true))
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 14, movedM: 1000, offsetM: 300, visible: true))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 15, movedM: 100, offsetM: 80, visible: true))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: true,
            elapsed: 60, movedM: 100, offsetM: 100, visible: false))
        precondition(!RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: false,
            elapsed: 10, movedM: 500, offsetM: nil, visible: true))
        precondition(RouteDetailSupport.shouldRefresh(keyChanged: false, inFlight: false, hasRoute: false,
            elapsed: 30, movedM: 0, offsetM: nil, visible: false))
        print("Route detail smoke tests passed")
    }
}
