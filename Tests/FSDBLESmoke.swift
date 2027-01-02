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
        func analysisSample(_ offset: Double, _ state: FSDBLEState?, fresh: Bool = true,
                            gear: Gear = .drive, gearFresh: Bool = true,
                            withLocation: Bool = false) -> VehicleSample {
            let date = t.addingTimeInterval(offset)
            return VehicleSample(date: date, gear: gear, speedKmh: 36, odometerKm: nil,
                                 batteryPercent: nil, rangeKm: nil, powerKw: 10, routeDestination: nil,
                                 routeMinutesToArrival: nil, routeKmToArrival: nil, routeEnergyAtArrival: nil,
                                 latitude: withLocation ? 10 + offset / 10_000 : nil,
                                 longitude: withLocation ? 20 : nil,
                                 locationDate: withLocation ? date : nil,
                                 locationAccuracyM: withLocation ? 1 : nil,
                                 driveStateFresh: fresh, gearFresh: gearFresh, fsd: state)
        }
        // Current mode and last received values are separate. Never reuse a
        // prior active value after a missing field, timeout, cached gear or reconnect.
        let statsOnly = FSDBLEState.decode(Data(floating(16, 10)))!
        precondition(FSDBLEState.decode(Data(bytes(21, monthly)))?.monthlyMileage.count == 1)
        var tracker = FSDAssistanceTracker()
        precondition(!tracker.presentation(now: t, logging: true).showsBadge)
        tracker.observe(analysisSample(0, on))
        let confirmed = tracker.presentation(now: t, logging: true)
        precondition(confirmed.status == .active && confirmed.statisticsFresh)
        precondition(confirmed.showsBadge && !confirmed.hasRecentUnknown && !confirmed.showsLastActiveBadge)
        precondition(confirmed.lastObservation?.date == t)
        let stale = tracker.presentation(now: t.addingTimeInterval(3), logging: true)
        precondition(stale.status == .unknown && stale.hasRecentUnknown && stale.showsLastActiveBadge && !stale.statisticsFresh)
        precondition(stale.lastStatistics?.date == t && stale.lastObservation?.active == true)
        tracker.observe(analysisSample(1, nil))
        let missing = tracker.presentation(now: t.addingTimeInterval(1), logging: true)
        precondition(missing.status == .unknown && missing.showsLastActiveBadge && missing.showsBadge && !missing.statisticsFresh)
        precondition(missing.lastStatistics == confirmed.lastStatistics)
        tracker.observe(analysisSample(2, statsOnly))
        let partial = tracker.presentation(now: t.addingTimeInterval(2), logging: true)
        precondition(partial.status == .unknown && partial.statisticsFresh && partial.showsLastActiveBadge)
        precondition(partial.lastObservation?.date == t)
        tracker.observe(analysisSample(3, off))
        let disengaged = tracker.presentation(now: t.addingTimeInterval(3), logging: true)
        precondition(disengaged.status == .inactive && !disengaged.showsBadge)
        tracker.observe(analysisSample(4, on, gearFresh: false))
        let cachedGear = tracker.presentation(now: t.addingTimeInterval(4), logging: true)
        precondition(cachedGear.status == .unknown && cachedGear.lastObservation?.active == false && !cachedGear.showsBadge)
        precondition(cachedGear.statisticsFresh)
        tracker.observe(analysisSample(5, on, fresh: false))
        precondition(tracker.presentation(now: t.addingTimeInterval(5), logging: true).status == .unknown)
        tracker.observe(analysisSample(6, on))
        tracker.invalidate()
        let disconnected = tracker.presentation(now: t.addingTimeInterval(6.1), logging: true)
        precondition(disconnected.status == .unknown && !disconnected.statisticsFresh && disconnected.showsLastActiveBadge)
        precondition(disconnected.lastObservation?.active == true)
        tracker.observe(analysisSample(5.5, on)) // older response cannot revive status
        precondition(tracker.presentation(now: t.addingTimeInterval(6.1), logging: true).status == .unknown)
        tracker.observe(analysisSample(7, on))
        precondition(tracker.presentation(now: t.addingTimeInterval(7), logging: true).status == .active)
        tracker.observe(analysisSample(8, on, gear: .park))
        let parked = tracker.presentation(now: t.addingTimeInterval(8), logging: true)
        precondition(parked.status == .unknown && !parked.showsBadge)
        precondition(parked.display == .none, "A fresh non-D gear sample is not an observation gap")
        precondition(!tracker.presentation(now: t.addingTimeInterval(8), logging: false).showsBadge)
        tracker.observe(analysisSample(9, nil))
        precondition(!tracker.presentation(now: t.addingTimeInterval(9), logging: true).showsBadge,
                     "A new D sample must not revive the pre-P historical activation")
        tracker.observe(analysisSample(10, on))
        precondition(tracker.presentation(now: t.addingTimeInterval(10), logging: true).status == .active)
        tracker.observe(analysisSample(11, off, gearFresh: false))
        precondition(!tracker.presentation(now: t.addingTimeInterval(11), logging: true).showsBadge,
                     "Fresh explicit inactive must retire historical active even if gear is missing")
        precondition(tracker.presentation(now: t.addingTimeInterval(11), logging: true).display == .inactive)
        tracker.observe(analysisSample(12, on))
        tracker.observe(analysisSample(13, statsOnly))
        let recentGap = tracker.presentation(now: t.addingTimeInterval(20), logging: true)
        precondition(recentGap.status == .unknown && recentGap.showsLastActiveBadge)
        tracker.observe(analysisSample(133, statsOnly))
        let expired = tracker.presentation(now: t.addingTimeInterval(133), logging: true)
        precondition(expired.status == .unknown && expired.hasRecentUnknown && expired.statisticsFresh)
        precondition(!expired.showsBadge && !expired.showsLastActiveBadge,
                     "Fresh statistics must not extend an expired last-active observation")
        tracker.observe(analysisSample(134, off))
        tracker.observe(analysisSample(135, nil))
        precondition(!tracker.presentation(now: t.addingTimeInterval(135), logging: true).showsBadge)
        var statsOnlyTracker = FSDAssistanceTracker()
        statsOnlyTracker.observe(analysisSample(1, statsOnly))
        precondition(!statsOnlyTracker.presentation(now: t.addingTimeInterval(1), logging: true).showsBadge)

        // Display vs internal freshness: a 3...8 second gap keeps the previous
        // label muted (`갱신 중`), longer gaps ask for a connection check, and a
        // real inactive response updates immediately without flashing.
        var displayTracker = FSDAssistanceTracker()
        displayTracker.observe(analysisSample(0, on))
        let shown = displayTracker.presentation(now: t, logging: true)
        precondition(shown.display == .active && shown.badge == .some(.confirmedActive) && shown.showsBadge)
        let gap3 = displayTracker.presentation(now: t.addingTimeInterval(3), logging: true)
        precondition(gap3.status == .unknown && gap3.display == .updating(previousActive: true))
        precondition(gap3.badge == .some(.updating) && gap3.showsBadge, "Stale sample must not stay bright green or inactive")
        precondition(displayTracker.presentation(now: t.addingTimeInterval(8), logging: true).display == .updating(previousActive: true))
        let gap81 = displayTracker.presentation(now: t.addingTimeInterval(8.1), logging: true)
        precondition(gap81.status == .unknown && gap81.display == .connectionCheckRequired)
        precondition(gap81.badge == .some(.connectionCheckRequired) && gap81.display != .inactive)
        // A missing FSD field/timeout is never recorded as inactive and never fresh active.
        displayTracker.observe(analysisSample(9, nil))
        let missing9 = displayTracker.presentation(now: t.addingTimeInterval(9), logging: true)
        precondition(missing9.status == .unknown && missing9.display == .connectionCheckRequired)
        precondition(missing9.lastObservation?.active == true)
        // A real inactive response shows immediately.
        displayTracker.observe(analysisSample(10, off))
        let off10 = displayTracker.presentation(now: t.addingTimeInterval(10), logging: true)
        precondition(off10.status == .inactive && off10.display == .inactive)
        precondition(off10.badge == nil && !off10.showsBadge)
        // Gap after inactive keeps the previous label muted, never active/green.
        displayTracker.observe(analysisSample(15, nil))
        let offGap = displayTracker.presentation(now: t.addingTimeInterval(16), logging: true)
        precondition(offGap.status == .unknown && offGap.display == .updating(previousActive: false))
        precondition(offGap.badge == nil && !offGap.showsBadge)
        // Statistics freshness stays at 3 seconds and is separate from display.
        displayTracker.observe(analysisSample(20, statsOnly))
        let statsGap = displayTracker.presentation(now: t.addingTimeInterval(21), logging: true)
        precondition(statsGap.statisticsFresh && statsGap.status == .unknown)
        precondition(statsGap.display == .connectionCheckRequired)
        precondition(!on.isActive(gear: .drive, sampleDate: t, now: t.addingTimeInterval(3)))

        var adjacent = FSDTripAccumulator()
        adjacent.observe(analysisSample(0, on))
        adjacent.observe(analysisSample(1, state(10.02, 5.02, 1)))
        adjacent.breakContinuity()
        adjacent.observe(analysisSample(2, state(10.04, 5.04, 1)))
        adjacent.observe(analysisSample(3, state(10.06, 5.06, 1)))
        adjacent.observe(analysisSample(4, state(10.08, 5.08, 1), gearFresh: false))
        adjacent.observe(analysisSample(5, state(10.1, 5.1, 1)))
        adjacent.observe(analysisSample(10, state(10.12, 5.12, 1))) // short-ish but stale gap
        let adjacentStats = adjacent.result!
        precondition(adjacentStats.counterIntervals == 2 && adjacentStats.activeIntervals == 2)
        precondition(adjacentStats.confirmedActiveSeconds == 2)
        precondition(adjacentStats.observedActivations == 0) // a recovered sample is not an activation
        precondition(abs(adjacentStats.assistedKm - 0.04 * 1.609344) < 0.0001)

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

        var trace = FSDAnalysisAccumulator()
        trace.observe(analysisSample(0, on, withLocation: true))
        trace.observe(analysisSample(1, on, withLocation: true))
        trace.breakContinuity()
        trace.observe(analysisSample(2, on)) // no GPS point to carry the unknown mode
        trace.observe(analysisSample(3, on, withLocation: true))
        trace.observe(analysisSample(4, on, withLocation: true))
        let points = trace.result!.points
        precondition(points.count == 4 && points[1].mode == "assisted")
        precondition(points[2].mode == "assisted" && !points[2].connected)
        precondition(points[3].connected)
        print("FSD parser, tri-state freshness, recovery, counter gaps, mode trace and Codable OK")
    }
}
