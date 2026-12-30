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
        func bytes(_ field: UInt64, _ payload: [UInt8]) -> [UInt8] {
            varint(field << 3 | 2) + varint(UInt64(payload.count)) + payload
        }
        let monthly = bytes(1, Array("2026-12".utf8)) + floating(2, 12) + floating(3, 30)
        let usage = varint(1 << 3) + [1] + bytes(2, [1, 0, 1, 0, 1, 0, 1])
        var details = floating(16, 30)
        details += bytes(21, monthly)
        details += varint(22 << 3) + [44]
        details += bytes(23, usage)
        details += varint(24 << 3) + [0]
        let more = Data(details)
        let detailed = FSDBLEState.decode(more)!
        precondition(detailed.streakDays == 44 && detailed.rainbowRoadEnabled == false)
        precondition(detailed.monthlyMileage.first?.yearMonth == "2026-12")
        precondition(detailed.recentUsageDays?.filter { $0 }.count == 4)
        func double(_ field: UInt64, _ value: Double) -> [UInt8] {
            varint(field << 3 | 1) + (0..<8).map { UInt8(truncatingIfNeeded: value.bitPattern >> ($0 * 8)) }
        }
        let geo = Data(double(124, 37.123456789) + double(125, 127.123456789) + floating(128, 1))
        let fix = BLELocationFix.decode(geo)!
        precondition(abs(fix.latitude - 37.123456789) < 0.000000001)
        precondition(BLELocationFix.decode(Data(double(124, 94) + double(125, 127) + floating(128, 1))) == nil)
        precondition(BLELocationFix.decode(Data(double(124, 37) + double(125, 127))) == nil)
        precondition(BLELocationFix.preferVehicle(carAge: 1, carAccuracy: 1, phoneAge: 0.5, phoneAccuracy: 20))
        precondition(!BLELocationFix.preferVehicle(carAge: 5, carAccuracy: 1, phoneAge: 1, phoneAccuracy: 20))
        precondition(!BLELocationFix.preferVehicle(carAge: 1, carAccuracy: 1, phoneAge: 0.5, phoneAccuracy: 5))
        precondition(BLEWireFields.decode(Data([0x0a, 0xff])) == nil)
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
        func analysisSample(_ offset: Double, _ state: FSDBLEState?, fresh: Bool = true) -> VehicleSample {
            VehicleSample(date: t.addingTimeInterval(offset), gear: .drive, speedKmh: 36, odometerKm: nil,
                          batteryPercent: nil, rangeKm: nil, powerKw: 10, routeDestination: nil,
                          routeMinutesToArrival: nil, routeKmToArrival: nil, routeEnergyAtArrival: nil,
                          latitude: nil, longitude: nil, driveStateFresh: fresh, fsd: state)
        }
        var analysis = FSDAnalysisAccumulator()
        analysis.observe(analysisSample(0, on))
        analysis.observe(analysisSample(1, on))
        analysis.observe(analysisSample(2, off))
        analysis.observe(analysisSample(3, off))
        analysis.observe(analysisSample(4, on, fresh: false))
        analysis.observe(analysisSample(20, on))
        analysis.observe(analysisSample(21, on))
        let detail = analysis.result!
        precondition(abs(detail.assisted.km - 0.02) < 0.000001)
        precondition(abs(detail.inactive.km - 0.01) < 0.000001)
        precondition(abs(detail.longestKm - 0.01) < 0.000001)
        precondition(detail.transitions.count == 1)
        _ = try JSONDecoder().decode(FSDTripAnalysis.self, from: JSONEncoder().encode(detail))
        print("FSD parser, freshness, counter gaps, mode analysis and Codable OK")
    }
}
