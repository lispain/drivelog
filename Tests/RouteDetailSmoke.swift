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
        print("Route detail smoke tests passed")
    }
}
