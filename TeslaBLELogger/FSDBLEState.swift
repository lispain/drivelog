import Foundation

/// Experimental community DriveState schema, corroborated by the 2026-12-30
/// off/on capture. Field absence means unknown, not off. Counters are miles.
struct FSDBLEState: Equatable {
    var active: Bool?
    var totalKm: Double?
    var assistedKm: Double?
    var currentHandsFreeKm: Double?
    var longestHandsFreeKm: Double?
    var monthlyAssistedKm: Double?
    var streakDays: Int?
    var rainbowRoadEnabled: Bool?
    var monthlyMileage: [MonthlyMileage] = []
    var weekStartsOnSunday: Bool?
    var recentUsageDays: [Bool]?

    struct MonthlyMileage: Equatable {
        let yearMonth: String
        let assistedKm: Double
        let totalKm: Double
    }

    private static func month(_ data: Data) -> MonthlyMileage? {
        guard let fields = BLEWireFields.decode(data) else { return nil }
        var label: String?, assisted: Double?, total: Double?
        for f in fields {
            switch (f.number, f.value) {
            case (1, .bytes(let value)):
                if let text = String(data: value, encoding: .utf8), text.count == 7,
                   text.range(of: "^[0-9]{4}-(0[1-9]|1[0-2])$", options: .regularExpression) != nil { label = text }
            case (2, .fixed32(let v)): assisted = Double(Float(bitPattern: v)) * 1.609344
            case (3, .fixed32(let v)): total = Double(Float(bitPattern: v)) * 1.609344
            default: break
            }
        }
        guard let label, let assisted, let total, assisted.isFinite, total.isFinite,
              assisted >= 0, total >= 0, total <= 10_000_000, assisted <= total + 0.1 else { return nil }
        return MonthlyMileage(yearMonth: label, assistedKm: assisted, totalKm: total)
    }

    private mutating func readUsage(_ data: Data) {
        guard let fields = BLEWireFields.decode(data) else { return }
        var days: [Bool] = []
        for f in fields {
            switch (f.number, f.value) {
            case (1, .varint(let v)) where v <= 1: weekStartsOnSunday = v == 1
            case (2, .varint(let v)) where v <= 1: days.append(v == 1)
            case (2, .bytes(let values)):
                guard values.count <= 7, values.allSatisfy({ $0 <= 1 }) else { return }
                days.append(contentsOf: values.map { $0 == 1 })
            default: break
            }
        }
        if days.count == 7 { recentUsageDays = days }
    }

    static func decode(_ data: Data) -> FSDBLEState? {
        guard data.count <= 65_536 else { return nil }
        let bytes = Array(data)
        var i = 0
        var result = FSDBLEState()
        func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard i < bytes.count else { return nil }
                let b = bytes[i]
                i += 1
                if shift == 63 && b > 1 { return nil }
                value |= UInt64(b & 127) << shift
                if b & 128 == 0 { return value }
            }
            return nil
        }
        while i < bytes.count {
            guard let tag = varint(), tag >> 3 > 0, tag >> 3 <= 536_870_911 else { return nil }
            let field = tag >> 3
            switch tag & 7 {
            case 0:
                guard let value = varint() else { return nil }
                if field == 25 { result.active = value <= 1 ? value == 1 : nil }
                if field == 22, value <= 36500 { result.streakDays = Int(value) }
                if field == 24, value <= 1 { result.rainbowRoadEnabled = value == 1 }
            case 1:
                guard bytes.count - i >= 8 else { return nil }
                i += 8
            case 2:
                guard let n = varint(), n <= UInt64(bytes.count - i) else { return nil }
                let payload = Data(bytes[i..<(i + Int(n))])
                i += Int(n)
                if field == 21, result.monthlyMileage.count < 120, let month = Self.month(payload) {
                    result.monthlyMileage.append(month)
                } else if field == 23 { result.readUsage(payload) }
            case 5:
                guard bytes.count - i >= 4 else { return nil }
                let bits = UInt32(bytes[i]) | UInt32(bytes[i+1]) << 8 |
                    UInt32(bytes[i+2]) << 16 | UInt32(bytes[i+3]) << 24
                i += 4
                let miles = Double(Float(bitPattern: bits))
                guard miles.isFinite, miles >= 0, miles < 10_000_000 else { continue }
                let km = miles * 1.609344
                switch field {
                case 16: result.totalKm = km
                case 17: result.assistedKm = km
                case 18: result.currentHandsFreeKm = km
                case 19: result.longestHandsFreeKm = km
                case 20: result.monthlyAssistedKm = km
                default: break
                }
            default: return nil
            }
        }
        guard result.active != nil || result.totalKm != nil || result.assistedKm != nil else { return nil }
        return result
    }
    func isActive(gear: Gear, sampleDate: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(sampleDate)
        return active == true && gear == .drive && age >= 0 && age < 3
    }
}

/// Only confirmed counter intervals and adjacent active samples are counted.
/// No interpolation over missing telemetry, no classification of FSD exits as interventions.
struct FSDTripStats: Codable, Equatable {
    var observedKm = 0.0
    var assistedKm = 0.0
    var confirmedActiveSeconds = 0.0
    var observedActivations = 0
    var counterIntervals = 0
    var activeIntervals = 0

    var usagePercent: Double? {
        guard observedKm >= 0.05 else { return nil }
        return min(100, max(0, assistedKm / observedKm * 100))
    }

    static func sum(_ values: [FSDTripStats]) -> FSDTripStats? {
        guard !values.isEmpty else { return nil }
        return values.reduce(FSDTripStats()) { a, b in
            FSDTripStats(observedKm: a.observedKm + b.observedKm,
                         assistedKm: a.assistedKm + b.assistedKm,
                         confirmedActiveSeconds: a.confirmedActiveSeconds + b.confirmedActiveSeconds,
                         observedActivations: a.observedActivations + b.observedActivations,
                         counterIntervals: a.counterIntervals + b.counterIntervals,
                         activeIntervals: a.activeIntervals + b.activeIntervals)
        }
    }
}

struct FSDTripAccumulator {
    private var previous: (state: FSDBLEState, date: Date)?
    private var stats = FSDTripStats()
    var result: FSDTripStats? {
        stats.counterIntervals > 0 || stats.activeIntervals > 0 ? stats : nil
    }

    mutating func observe(_ state: FSDBLEState?, at date: Date) {
        guard let state else { previous = nil; return }
        defer { previous = (state, date) }
        guard let previous else { return }
        let dt = date.timeIntervalSince(previous.date)
        guard dt > 0, dt <= 30 else { return }
        if let beforeTotal = previous.state.totalKm, let afterTotal = state.totalKm,
           let beforeAssisted = previous.state.assistedKm, let afterAssisted = state.assistedKm {
            let km = afterTotal - beforeTotal, assisted = afterAssisted - beforeAssisted
            // Reject counter reset/profile switch or implausible jump. Quantization
            // may put the assisted delta slightly above the total delta.
            if km >= 0, assisted >= 0, km <= dt * 0.1 + 0.05, assisted <= km + 0.03 {
                stats.observedKm += km
                stats.assistedKm += min(km, assisted)
                stats.counterIntervals += 1
            }
        }
        if dt <= 3, let before = previous.state.active, let now = state.active {
            stats.activeIntervals += 1
            if before && now { stats.confirmedActiveSeconds += dt }
            if !before && now { stats.observedActivations += 1 }
        }
    }
}
