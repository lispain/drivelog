import Foundation
#if canImport(ActivityKit)
import ActivityKit

struct DriveLogActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var speedKmh: Int
        var gear: String
        var batteryPercent: Int
        var rangeKm: Int
        var destination: String
        var minutesToArrival: Int
        var kmToArrival: Double
        var speedLimitKmh: Int
        // 내비 안내 (카카오 길찾기)
        var nextGuidance: String = ""
        var nextDistanceM: Int = 0
        var arrivalTimeText: String = ""
        // 단속 경고 (카카오 안전운행 우선, 없으면 지도 데이터)
        var cameraName: String = ""
        var cameraDistanceM: Int = 0
        var cameraLimitKmh: Int = 0
        var cameraOverSpeed: Bool = false
        var cameraIsSection: Bool = false
        var cameraIsBackward: Bool = false
        var cameraSectionAvgKmh: Int = 0
        var cameraSectionRemainM: Int = 0
    }
    var title: String
}
#endif
