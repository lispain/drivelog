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

    static func token(_ path: String, _ line: String) -> String? {
        tokens(line).split(separator: ",").map(String.init).first { $0.hasPrefix(path + "=") }
    }

    static func varint(_ initial: UInt64) -> [UInt8] {
        var v = initial, result: [UInt8] = []
        while v >= 128 { result.append(UInt8(v & 127) | 128); v >>= 7 }
        result.append(UInt8(v))
        return result
    }

    static func bytes(_ field: UInt64, _ payload: [UInt8]) -> [UInt8] {
        varint(field << 3 | 2) + varint(UInt64(payload.count)) + payload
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

        // A known monthly-statistics payload exposes only nested wire shape, never dates or mileage
        // bytes. Its subfields must NOT be offered as profile candidates.
        let month = bytes(1, Array("2026-12".utf8)) + [21, 0, 0, 128, 63, 29, 0, 0, 128, 64]
        let monthBlock = bytes(21, month)
        let unknown = bytes(26, [8, 2, 16, 99])
        let envelope = varint(999 << 3) + [1] + [8, 41]
        let nested = probe.observe(category: "DriveState",
                                   blocks: [("drive", Data(monthBlock + unknown + [200, 1, 1])),
                                            ("vehicleData", Data(envelope)), ("location", Data([8, 99]))],
                                   speedKmh: 18, camera: nil, profileTracking: true,
                                   now: first.addingTimeInterval(13))!
        precondition(nested.contains("21:bytes=19/wire?[1:bytes=7,2:f32,3:f32]"))
        precondition(nested.contains("25:v=1"))
        precondition(!nested.contains("2026-12") && !nested.contains("v=99"))
        precondition(token("drive.26.1", nested) != nil)
        precondition(token("vehicleData.1", nested) != nil)
        precondition(!tokens(nested).contains("drive.21") && !tokens(nested).contains("drive.25")
                     && !tokens(nested).contains("location") && !tokens(nested).contains("vehicleData.999"))

        // Candidate leaf remains stable even if another field in its enclosing message changes.
        let next = probe.observe(category: "DriveState",
                                 blocks: [("drive", Data(bytes(26, [8, 2, 16, 42])))],
                                 speedKmh: 18, camera: nil, profileTracking: true,
                                 now: first.addingTimeInterval(15))!
        precondition(token("drive.26", next) != token("drive.26", nested))
        precondition(token("drive.26.1", next) == token("drive.26.1", nested))
        precondition(token("drive.26.2", next) != token("drive.26.2", nested))

        // One line/sec cap, but the latest in-memory observation can still be marked. Avoid repeated
        // labels on one stale snapshot and require distinct repeated values for candidate reports.
        probe.reset()
        func capture(_ value: UInt8, _ seconds: Double) -> String? {
            probe.observe(category: "GuiSettings", blocks: [("extra1", Data([8, value]))],
                          speedKmh: nil, camera: nil, profileTracking: true,
                          now: first.addingTimeInterval(seconds))
        }
        _ = capture(1, 20)
        precondition(capture(2, 20.5) == nil)
        precondition(probe.markProfile("스탠다드", now: first.addingTimeInterval(20.6)).contains("1회"))
        precondition(probe.markProfile("스탠다드", now: first.addingTimeInterval(20.7)).contains("새로운 후보 필드 없음"))
        _ = capture(2, 23)
        _ = probe.markProfile("스탠다드", now: first.addingTimeInterval(23.1))
        _ = capture(3, 26)
        _ = probe.markProfile("컴포트", now: first.addingTimeInterval(26.1))
        _ = capture(3, 29)
        let correlation = probe.markProfile("컴포트", now: first.addingTimeInterval(29.1))
        precondition(correlation.contains("후보 GuiSettings/extra1.1") && correlation.contains("의미 미확인"))

        // Distinguish identical numeric values carried by different wire types.
        let v = capture(1, 32)!
        let fixed = probe.observe(category: "GuiSettings", blocks: [("extra1", Data([13, 1, 0, 0, 0]))],
                                  speedKmh: nil, camera: nil, profileTracking: true,
                                  now: first.addingTimeInterval(33))!
        precondition(token("extra1.1", v) != token("extra1.1", fixed))

        // A malformed/oversized nested value is never exposed as text or a guessed schema.
        let privateText = Array("private synthetic payload".utf8)
        let opaque = probe.observe(category: "GuiSettings", blocks: [("extra1", Data(bytes(1, privateText)))],
                                   speedKmh: nil, camera: nil, profileTracking: true,
                                   now: first.addingTimeInterval(35))!
        precondition(!opaque.contains("private synthetic payload"))
        precondition(!opaque.contains("sha="))
        let huge = probe.observe(category: "GuiSettings", blocks: [("extra1", Data(repeating: 8, count: 17_000))],
                                 speedKmh: nil, camera: nil, profileTracking: true,
                                 now: first.addingTimeInterval(36))!
        precondition(huge.contains("큰블록") && tokens(huge) == "-")
        let many = probe.observe(category: "DriveState",
                                 blocks: [("drive", Data(Array(repeating: [UInt8(8), 1], count: 120).flatMap { $0 }))],
                                 speedKmh: nil, camera: nil, profileTracking: true,
                                 now: first.addingTimeInterval(37))!
        precondition(many.contains("제한") && many.count < 2000)

        let at100 = CameraAlert(limitKmh: 50, distanceM: 100)
        let at70 = CameraAlert(limitKmh: 50, distanceM: 70)
        _ = probe.observe(category: "DriveState", blocks: [], speedKmh: 30, camera: at100,
                          now: first.addingTimeInterval(40))
        let approaching = probe.observe(category: "DriveState", blocks: [], speedKmh: 30, camera: at70,
                                        now: first.addingTimeInterval(41))!
        precondition(approaching.contains("카메라") && approaching.contains("카카오=접근/제한=50") &&
                     approaching.contains("거리=70m"))
        _ = probe.failed(category: "DriveState", now: first.addingTimeInterval(42))
        precondition(probe.markProfile("나무늘보", now: first.addingTimeInterval(42)).contains("새로운 후보 필드 없음"))
        print("BLE profile probe: bounded nested shapes, redaction, session tokens, repeated observations and camera context OK")
    }
}
