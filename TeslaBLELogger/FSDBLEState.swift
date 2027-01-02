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
        guard result.active != nil || result.hasStatistics else { return nil }
        return result
    }
    var hasStatistics: Bool {
        totalKm != nil || assistedKm != nil || currentHandsFreeKm != nil ||
        longestHandsFreeKm != nil || monthlyAssistedKm != nil || streakDays != nil ||
        rainbowRoadEnabled != nil || !monthlyMileage.isEmpty ||
        weekStartsOnSunday != nil || recentUsageDays != nil
    }

    func isActive(gear: Gear, sampleDate: Date, now: Date) -> Bool {
        active == true && gear == .drive && FSDAssistanceTracker.isFresh(sampleDate, now: now)
    }
}

/// Whether FSD is confirmed by current telemetry, not a guess based on the last value.
enum FSDAssistanceStatus: Equatable {
    case active
    case inactive
    case unknown
}

struct FSDAssistanceObservation: Equatable {
    let active: Bool
    let date: Date
}

struct FSDStatisticsObservation: Equatable {
    let value: FSDBLEState
    let date: Date
}

/// What the screen may show for FSD. Internal freshness (`FSDAssistanceStatus`)
/// stays at the strict 3-second rule for statistics and automatic decisions.
enum FSDAssistanceDisplay: Equatable {
    case none
    /// Fresh, confirmed response from the vehicle.
    case active
    case inactive
    /// Observation gap up to 8 seconds: keep the previous label muted as `갱신 중`.
    case updating(previousActive: Bool)
    /// No fresh sample for more than 8 seconds: `연결 확인 필요`, never `비활성`.
    case connectionCheckRequired
}

/// Dashboard badge presentation. Green is reserved for a confirmed active sample.
enum FSDAssistanceBadgeState: Equatable {
    case confirmedActive
    case updating
    case connectionCheckRequired
}

struct FSDAssistancePresentation: Equatable {
    var status: FSDAssistanceStatus = .unknown
    var display: FSDAssistanceDisplay = .none
    var lastObservation: FSDAssistanceObservation?
    var lastStatistics: FSDStatisticsObservation?
    var statisticsFresh = false
    // Diagnostic freshness remains separate from historical display.
    var hasRecentUnknown = false
    var showsLastActiveBadge = false

    /// Badge drawn on the dashboard. nil keeps the gear row visible (no badge).
    var badge: FSDAssistanceBadgeState? {
        switch display {
        case .active: return .confirmedActive
        case .updating(let previousActive): return previousActive ? .updating : nil
        case .connectionCheckRequired: return showsLastActiveBadge ? .connectionCheckRequired : nil
        case .inactive, .none: return nil
        }
    }
    var showsBadge: Bool { badge != nil }
}

/// Keep last telemetry for display only, separate from current confirmed mode and
/// accounting. A missing field, failed poll or new session cannot reuse cached active.
struct FSDAssistanceTracker {
    static let maximumAge: TimeInterval = 3
    /// Display-only grace. Internal freshness stays at `maximumAge`; the
    /// screen keeps the previous label muted for this long and then asks for
    /// a connection check instead of turning inactive.
    static let displayGrace: TimeInterval = 8
    private(set) var lastObservation: FSDAssistanceObservation?
    private(set) var lastStatistics: FSDStatisticsObservation?
    private var currentObservation: FSDAssistanceObservation?
    private var lastActiveBadgeEligible = false
    private var lastExplicitInactiveDate: Date?
    private var currentStatisticsDate: Date?
    private var lastGear: Gear = .unknown
    private var lastGearDate: Date?
    private var lastSampleDate: Date?

    static func isFresh(_ date: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age >= 0 && age < maximumAge
    }

    mutating func observe(_ sample: VehicleSample) {
        // Do not let reordered telemetry overwrite or revive an observation.
        guard lastSampleDate.map({ sample.date > $0 }) ?? true else { return }
        lastSampleDate = sample.date
        invalidate()
        guard sample.driveStateFresh else { return }
        if sample.gearFresh, sample.gear != .unknown {
            lastGear = sample.gear
            lastGearDate = sample.date
            if sample.gear != .drive { lastActiveBadgeEligible = false }
        }
        // A fresh explicit false is sufficient to retire the historical active
        // badge, even if the gear field itself is missing. Do not classify it
        // as a current D-gear observation unless the existing checks pass.
        if sample.fsd?.active == false {
            lastActiveBadgeEligible = false
            lastExplicitInactiveDate = sample.date
        }
        if let fsd = sample.fsd, fsd.hasStatistics {
            lastStatistics = FSDStatisticsObservation(value: fsd, date: sample.date)
            currentStatisticsDate = sample.date
        }
        guard sample.gearFresh, sample.gear == .drive, let active = sample.fsd?.active else { return }
        let observation = FSDAssistanceObservation(active: active, date: sample.date)
        lastObservation = observation
        currentObservation = observation
        lastActiveBadgeEligible = active
    }

    /// A failed poll or session boundary invalidates current values immediately.
    /// Keep the last confirmed timestamp/value visibly labeled as historical.
    mutating func invalidate() {
        currentObservation = nil
        currentStatisticsDate = nil
    }

    func presentation(now: Date, logging: Bool) -> FSDAssistancePresentation {
        var result = FSDAssistancePresentation(lastObservation: lastObservation,
                                               lastStatistics: lastStatistics)
        guard logging else { return result }
        if let currentObservation, Self.isFresh(currentObservation.date, now: now) {
            result.status = currentObservation.active ? .active : .inactive
        }
        result.statisticsFresh = currentStatisticsDate.map { Self.isFresh($0, now: now) } ?? false
        // Preserve the existing diagnostics window. Do not use statistics freshness
        // to keep the last-active display alive after its own observation expires.
        let lastReport = [lastObservation?.date, lastStatistics?.date].compactMap { $0 }.max()
        let recentReport = lastReport.map {
            let age = now.timeIntervalSince($0)
            return age >= 0 && age <= 120
        } ?? false
        let recentDriveGear = lastGearDate.map {
            let age = now.timeIntervalSince($0)
            return lastGear == .drive && age >= 0 && age <= 120
        } ?? false
        result.hasRecentUnknown = result.status == .unknown && recentDriveGear && recentReport
        let recentActiveObservation = lastObservation.map {
            let age = now.timeIntervalSince($0.date)
            return $0.active && age >= 0 && age <= 120
        } ?? false
        result.showsLastActiveBadge = result.hasRecentUnknown &&
            lastActiveBadgeEligible && recentActiveObservation
        // Screen display only: a real inactive response shows immediately, an
        // observation gap keeps the previous label muted for up to 8 seconds
        // and then shows `연결 확인 필요` instead of turning inactive.
        switch result.status {
        case .active: result.display = .active
        case .inactive: result.display = .inactive
        case .unknown:
            if let last = lastObservation, lastGear == .drive, lastGearDate != nil {
                let age = now.timeIntervalSince(last.date)
                if last.active, !lastActiveBadgeEligible {
                    // Explicit inactive without a fresh gear field, or a non-D
                    // sample, retires the historical active display at once.
                    let retiredAt = lastExplicitInactiveDate.flatMap { $0 > last.date ? $0 : nil } ?? last.date
                    let retiredAge = now.timeIntervalSince(retiredAt)
                    result.display = retiredAge >= 0 && retiredAge <= Self.displayGrace
                        ? .inactive : .connectionCheckRequired
                } else if age >= 0, age <= Self.displayGrace {
                    result.display = .updating(previousActive: last.active)
                } else if age > Self.displayGrace {
                    result.display = .connectionCheckRequired
                }
            }
        }
        return result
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

    mutating func breakContinuity() { previous = nil }

    mutating func observe(_ sample: VehicleSample) {
        observe(sample.driveStateFresh && sample.gearFresh && sample.gear == .drive ? sample.fsd : nil,
                at: sample.date)
    }

    mutating func observe(_ state: FSDBLEState?, at date: Date) {
        guard let state else { breakContinuity(); return }
        defer { previous = (state, date) }
        guard let previous else { return }
        let dt = date.timeIntervalSince(previous.date)
        guard dt > 0, dt <= FSDAssistanceTracker.maximumAge else { return }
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
        if let before = previous.state.active, let now = state.active {
            stats.activeIntervals += 1
            if before && now { stats.confirmedActiveSeconds += dt }
            if !before && now { stats.observedActivations += 1 }
        }
    }
}


/// 별도 분석 데이터. 업무용 차계부 거리·전비 계산에는 사용하지 않는다.
struct FSDTripAnalysis: Codable {
    struct Bucket: Codable {
        var km = 0.0
        var seconds = 0.0
        var energyWh = 0.0
        var energyKm = 0.0
        var efficiency: Double? { energyKm >= 0.1 ? energyWh / energyKm : nil }
    }
    struct Point: Codable {
        let lat: Double
        let lon: Double
        let date: Date
        let mode: String
        let connected: Bool
    }
    struct Transition: Codable {
        let date: Date
        let active: Bool
    }
    var assisted = Bucket()
    var inactive = Bucket()
    var longestKm = 0.0
    var transitions: [Transition] = []
    var points: [Point] = []
    var traceTruncated = false
}

struct FSDAnalysisAccumulator {
    private var previous: VehicleSample?
    private var continuousKm = 0.0
    private var pointContinuityBroken = false
    private(set) var data = FSDTripAnalysis()
    var result: FSDTripAnalysis? {
        data.assisted.seconds + data.inactive.seconds > 0 || !data.points.isEmpty ? data : nil
    }
    mutating func breakContinuity() {
        previous = nil
        continuousKm = 0
        pointContinuityBroken = true
    }
    private func mode(_ sample: VehicleSample) -> Bool? {
        sample.driveStateFresh && sample.gearFresh && sample.gear == .drive ? sample.fsd?.active : nil
    }
    mutating func observe(_ sample: VehicleSample) {
        let state = mode(sample)
        if state == nil || (previous.map({ old in
            let dt = sample.date.timeIntervalSince(old.date)
            return mode(old) != state || dt <= 0 || dt > FSDAssistanceTracker.maximumAge
        }) ?? true) {
            pointContinuityBroken = true
        }
        if let before = previous {
            let dt = sample.date.timeIntervalSince(before.date)
            if dt > 0, dt <= FSDAssistanceTracker.maximumAge, let a = mode(before), let b = state {
                if a != b {
                    if data.transitions.count < 1000 { data.transitions.append(.init(date: sample.date, active: b)) }
                    continuousKm = 0
                } else if let v1 = before.speedKmh, let v2 = sample.speedKmh,
                          v1.isFinite, v2.isFinite, (0...300).contains(v1), (0...300).contains(v2) {
                    let km = (v1 + v2) * 0.5 * dt / 3600
                    var bucket = b ? data.assisted : data.inactive
                    bucket.km += km
                    bucket.seconds += dt
                    if let p1 = before.powerKw, let p2 = sample.powerKw,
                       abs(Double(p1)) <= 1000, abs(Double(p2)) <= 1000 {
                        bucket.energyWh += (Double(p1) + Double(p2)) * 0.5 * dt / 3.6
                        bucket.energyKm += km
                    }
                    if b {
                        data.assisted = bucket
                        continuousKm += km
                        data.longestKm = max(data.longestKm, continuousKm)
                    } else { data.inactive = bucket; continuousKm = 0 }
                } else { continuousKm = 0 }
            } else { continuousKm = 0 }
        }
        if let lat = sample.latitude, let lon = sample.longitude, let fixDate = sample.locationDate,
           let accuracy = sample.locationAccuracyM, accuracy >= 0, accuracy <= 30,
           abs(sample.date.timeIntervalSince(fixDate)) <= 2 {
            let confirmed = state.flatMap { value in
                previous.flatMap { old in
                    mode(old) == value && sample.date.timeIntervalSince(old.date) > 0 &&
                    sample.date.timeIntervalSince(old.date) <= FSDAssistanceTracker.maximumAge ? value : nil
                }
            }
            appendPoint(lat: lat, lon: lon, date: fixDate, mode: confirmed.map { $0 ? "assisted" : "inactive" } ?? "unknown")
        }
        previous = sample
    }
    mutating func phoneFix(lat: Double, lon: Double, date: Date, accuracy: Double) {
        guard accuracy >= 0, accuracy <= 30,
              previous.map({ date.timeIntervalSince($0.date) > FSDAssistanceTracker.maximumAge }) ?? true else { return }
        breakContinuity()
        appendPoint(lat: lat, lon: lon, date: date, mode: "unknown")
    }
    private mutating func appendPoint(lat: Double, lon: Double, date: Date, mode: String) {
        guard lat.isFinite, lon.isFinite, abs(lat) <= 90, abs(lon) <= 180 else { return }
        guard data.points.count < 3000 else { data.traceTruncated = true; return }
        var connected = false
        if let last = data.points.last {
            let dt = date.timeIntervalSince(last.date)
            guard dt >= 0.5 else { return }
            let dy = (lat - last.lat) * 111_000
            let dx = (lon - last.lon) * 111_000 * cos(lat * .pi / 180)
            let meters = hypot(dx, dy)
            if dt < 5, meters < 3, last.mode == mode { return }
            // A change of mode must never color the preceding line as confirmed.
            // Keep an unknown span gray. Never bridge a missing telemetry
            // interval with a confirmed-mode line even if its endpoints match.
            connected = dt <= 10 && meters <= dt * 85 + 30 && last.mode == mode &&
                (!pointContinuityBroken || mode == "unknown")
        }
        data.points.append(.init(lat: lat, lon: lon, date: date, mode: mode, connected: connected))
        pointContinuityBroken = false
    }
}
