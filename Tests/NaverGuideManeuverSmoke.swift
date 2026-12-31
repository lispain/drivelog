import Foundation

@main struct NaverGuideManeuverSmoke {
    static func main() {
        // Full documented Directions 5/15 code fixture, grouped by expected
        // rendered icon; includes every collision with Kakao's code table.
        let fixtures: [([Int], String)] = [
            ([1, 50, 51, 52, 53, 54, 55, 56, 75, 78], "arrow.up"),
            ([2, 8, 11, 12], "arrow.turn.up.left"),
            ([3, 15, 16], "arrow.turn.up.right"),
            ([4, 13, 41, 57, 58, 59, 60, 62, 63, 64, 65, 76, 79], "arrow.up.left"),
            ([5, 14, 42, 66, 67, 68, 69, 71, 72, 73, 74, 77, 80], "arrow.up.right"),
            ([6], "uturn"),
            ([21, 28, 91, 98], "roundabout.12"),
            ([22, 34, 92, 104], "roundabout.6"),
            ([23, 93], "roundabout.7"), ([24, 94], "roundabout.8"),
            ([25, 95], "roundabout.9"), ([26, 96], "roundabout.10"),
            ([27, 97], "roundabout.11"), ([29, 99], "roundabout.1"),
            ([30, 100], "roundabout.2"), ([31, 101], "roundabout.3"),
            ([32, 102], "roundabout.4"), ([33, 103], "roundabout.5"),
            ([47], "cup.and.saucer.fill"), ([48, 49], "ferry.fill"),
            ([81, 82], "arrow.merge"), ([87, 88], "mappin.and.ellipse"),
            ([121, 122, 123], "creditcard")
        ]
        var seen = Set<Int>()
        for (codes, expected) in fixtures {
            for code in codes {
                precondition(seen.insert(code).inserted)
                let actual = NaverGuideManeuver.resolve(code).symbol(uturn: "uturn", roundabout: { "roundabout.\($0)" })
                precondition(actual == expected, "Naver code \(code): \(actual) != \(expected)")
            }
        }
        // In particular: underpass and overpass directions must stay in the
        // timeline, even if the text contains no old Kakao maneuver keywords.
        for code in [50, 55, 56, 62, 63, 64, 65, 71, 72, 73, 74, 81, 82, 121] {
            precondition(NaverGuideManeuver.resolve(code).includeInTimeline)
        }
        for code in [1, 87, 88] {
            precondition(!NaverGuideManeuver.resolve(code).includeInTimeline)
        }
        for code in [nil, -1, 0, 17, 999] as [Int?] {
            precondition(NaverGuideManeuver.resolve(code).symbol(uturn: "uturn", roundabout: { "roundabout.\($0)" }) == "questionmark.circle")
        }
        print("PASS: \(seen.count) NAVER guidance codes, timeline rules and unknowns")
    }
}
