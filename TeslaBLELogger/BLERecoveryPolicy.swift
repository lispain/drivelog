import Foundation

/// Small, deterministic recovery policy for the serial telemetry loop. No extra vehicle commands.
struct BLERecoveryPolicy {
    /// Vehicle data read categories. `DriveState` is always scheduled first.
    enum ReadCategory: String, Equatable {
        case drive = "DriveState"
        case charge = "ChargeState"
        case location = "LocationState"
        case probe = "Probe"
    }

    /// One turn's read plan: `DriveState` first, then at most one auxiliary
    /// category, oldest overdue first so charge and location are scheduled
    /// fairly without starving either.
    static func turnReadPlan(chargeDue: Bool, locationDue: Bool,
                             chargeAge: TimeInterval, locationAge: TimeInterval) -> [ReadCategory] {
        var plan: [ReadCategory] = [.drive]
        guard chargeDue || locationDue else { return plan }
        if chargeDue, locationDue {
            plan.append(chargeAge >= locationAge ? .charge : .location)
        } else {
            plan.append(chargeDue ? .charge : .location)
        }
        return plan
    }

    /// A single timeout gets one immediate DriveState retry on the same
    /// session; repeated consecutive failures keep the normal backoff and
    /// session recovery.
    static func immediateDriveRetry(isTimeout: Bool, consecutiveTimeouts: Int) -> Bool {
        isTimeout && consecutiveTimeouts == 1
    }

    /// Single in-flight serialization gate for vehicle data reads. Attempts
    /// while a request is in flight are counted and suppressed instead of
    /// overlapping.
    struct ReadGate {
        private(set) var inFlight: ReadCategory?
        private(set) var suppressed = 0

        mutating func begin(_ category: ReadCategory) -> Bool {
            guard inFlight == nil else { suppressed += 1; return false }
            inFlight = category
            return true
        }

        mutating func end(_ category: ReadCategory) {
            if inFlight == category { inFlight = nil }
        }
    }

    static func failureLimit(hadDriveSample: Bool, driving: Bool) -> Int {
        hadDriveSample && driving ? 3 : 5
    }

    static func shouldUsePlain(rejected: Bool, decodeFailed: Bool,
                               consecutiveCompressedTimeouts: Int, verifiedCompression: Bool = false) -> Bool {
        // An ordinary timeout is not evidence of unsupported compression when
        // this vehicle has already returned authenticated compressed telemetry.
        rejected || decodeFailed || (!verifiedCompression && consecutiveCompressedTimeouts >= 2)
    }

    static func targetInterval(driving: Bool, recovering: Bool) -> TimeInterval {
        driving ? (recovering ? 0.85 : 0.65) : 2
    }

    static func remainingDelay(turnSeconds: TimeInterval, driving: Bool, recovering: Bool) -> TimeInterval {
        // A small quiet gap also applies when the round trip itself exceeds the target.
        max(driving ? 0.12 : 0, targetInterval(driving: driving, recovering: recovering) - max(0, turnSeconds))
    }

    static func retryDelay(driving: Bool, timeout: Bool, failures: Int) -> TimeInterval {
        guard driving, timeout else { return 0.5 }
        return failures == 1 ? 0.2 : 0.45
    }

    static let auxiliaryQuietSeconds: TimeInterval = 0.12

    static func auxiliaryAllowed(consecutiveDriveSuccesses: Int, secondsSinceFailure: TimeInterval = .infinity,
                                 driveTurnSeconds: TimeInterval = 0, driving: Bool = false,
                                 overdue: Bool = false) -> Bool {
        guard consecutiveDriveSuccesses >= 2 else { return false }
        // Give primary data a recovery window, unless deferred charge/location
        // have reached twice their ordinary interval. Never starve them indefinitely.
        return !driving || overdue || (secondsSinceFailure >= 5 && driveTurnSeconds <= 1)
    }

    static func optionalProbeAllowed(secondsSinceFailure: TimeInterval, driveTurnSeconds: TimeInterval,
                                     driving: Bool) -> Bool {
        secondsSinceFailure >= 8 && (!driving || driveTurnSeconds <= 0.8)
    }

    static func optionalProbeRetryDelay(failures: Int) -> TimeInterval {
        failures >= 3 ? 300 : 60
    }

    /// Bounded rolling latency estimate, fed only actual successful primary reads.
    /// Start conservatively; shorten only after six healthy driving responses.
    /// After failure, enlarge the next deadline and require new evidence to reduce it.
    struct DriveTiming {
        private(set) var timeout: TimeInterval = 2.5
        private var recent: [TimeInterval] = []

        mutating func succeeded(seconds: TimeInterval, driving: Bool) {
            guard seconds.isFinite, seconds >= 0 else { return }
            guard driving else {
                recent.removeAll(keepingCapacity: true)
                timeout = max(2.5, timeout - 0.1)
                return
            }
            recent.append(seconds)
            if recent.count > 12 { recent.removeFirst() }
            let sorted = recent.sorted()
            let p90 = sorted[Int(ceil(Double(sorted.count) * 0.9)) - 1]
            let target = min(4, max(recent.count >= 6 ? 2.0 : 2.5, p90 * 2 + 0.5))
            timeout = min(4, max(target, timeout - 0.1))
        }

        mutating func failed(isTimeout: Bool, consecutiveFailures: Int = 1) {
            recent.removeAll(keepingCapacity: true)
            // A single timeout does not widen the deadline; only repeated
            // consecutive failures expand the backoff.
            guard consecutiveFailures >= 2, isTimeout else { return }
            timeout = min(4, max(2.5, timeout + 0.5))
        }
    }
}
