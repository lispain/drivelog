import Foundation

@main
struct FSDBLESmoke {
    static func varint(_ value: UInt64) -> [UInt8] {
        var value = value, bytes: [UInt8] = []
        while value >= 128 {
            bytes.append(UInt8(value & 127) | 128)
            value >>= 7
        }
        bytes.append(UInt8(value))
        return bytes
    }

    static func floating(_ field: UInt64, _ value: Float) -> [UInt8] {
        let v = value.bitPattern
        return varint(field << 3 | 5) + (0..<4).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) }
    }

    static func state(_ total: Float, _ assisted: Float, _ active: UInt8) -> FSDBLEState {
        FSDBLEState.decode(Data(floating(16, total) + floating(17, assisted) + varint(25 << 3) + [active]))!
    }

    static func main() throws {
        let t = Date(timeIntervalSince1970: 100)
        let on = state(10, 5, 1), off = state(10, 5, 0)
        precondition(on.active == true && off.active == false)
        precondition(abs(on.totalKm! - 16.09344) < 0.0001)
        precondition(on.isActive(gear: .drive, sampleDate: t, now: t.addingTimeInterval(2)))
        precondition(!on.isActive(gear: .drive, sampleDate: t, now: t.addingTimeInterval(3)))
        precondition(!on.isActive(gear: .park, sampleDate: t, now: t))
        precondition(FSDBLEState.decode(Data(floating(16, 10)))?.active == nil)
        precondition(FSDBLEState.decode(Data([0xC8, 0x01, 2])) == nil)
        precondition(FSDBLEState.decode(Data([0xC8])) == nil)
        var a = FSDTripAccumulator()
        a.observe(off, at: t)
        a.observe(on, at: t.addingTimeInterval(1))
        a.observe(state(10.05, 5.05, 1), at: t.addingTimeInterval(2))
        a.observe(nil, at: t.addingTimeInterval(3))
        a.observe(state(1, 1, 1), at: t.addingTimeInterval(4))
        a.observe(state(1.01, 1.01, 1), at: t.addingTimeInterval(40))
        let result = a.result!
        precondition(result.observedActivations == 1 && result.confirmedActiveSeconds == 1)
        precondition(result.counterIntervals == 2 && result.activeIntervals == 2)
        precondition(abs(result.assistedKm - 0.0804672) < 0.001)
        let decoded = try JSONDecoder().decode(FSDTripStats.self, from: JSONEncoder().encode(result))
        precondition(decoded == result)
        print("FSD parser, freshness, counter gaps and Codable OK")
    }
}
