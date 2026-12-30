import Foundation

// Minimal camera shape for the standalone probe smoke test (app has its own type).
struct CameraAlert {
    var isSection = false
    var isBackward = false
    var limitKmh: Int? = nil
    var distanceM: Double = 0
    var sectionRemainM: Int? = nil
    var sectionAvgSpeedKmh: Int? = nil
}

@main
struct BLEProfileProbeSmoke {
    static func tokens(_ line: String) -> String {
        line.components(separatedBy: "프로필지문=").last!.components(separatedBy: " ").first!
    }

    static func main() {
        var probe = BLEFieldProbe()
        let first = Date(timeIntervalSince1970: 100)
        func observe(_ value: UInt8, _ offset: Double) -> String {
            probe.observe(category: "GuiSettings", blocks: [("extra1", Data([8, value]))],
                          speedKmh: nil, camera: nil, profileTracking: true,
                          now: first.addingTimeInterval(offset))!
        }
        let a = tokens(observe(1, 0))
        let b = tokens(observe(2, 4))
        let repeatA = tokens(observe(1, 8))
        precondition(a.hasPrefix("extra1.1=") && a != b && a == repeatA)
        let drive = probe.observe(category: "DriveState",
                                  blocks: [("drive", Data([128, 1, 3, 208, 1, 7])), ("location", Data([8, 5]))],
                                  speedKmh: 20, camera: nil, profileTracking: true, now: first)!
        precondition(tokens(drive).hasPrefix("drive.26="))
        precondition(!tokens(drive).contains("drive.16") && !tokens(drive).contains("location"))
        let plain = probe.observe(category: "ChargeState", blocks: [("charge", Data([8, 5]))],
                                  speedKmh: nil, camera: nil, now: first)!
        precondition(!plain.contains("프로필지문="))
        probe.reset()
        precondition(tokens(observe(1, 12)) != a)
        print("BLE profile probe session tokens, repeated value comparison and redaction OK")
    }
}
