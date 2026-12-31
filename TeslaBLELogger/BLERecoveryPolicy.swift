import Foundation

/// Small, deterministic recovery policy for the serial telemetry loop. No extra vehicle commands.
struct BLERecoveryPolicy {
    static func failureLimit(hadDriveSample: Bool, driving: Bool) -> Int {
        hadDriveSample && driving ? 3 : 5
    }

    static func shouldUsePlain(rejected: Bool, decodeFailed: Bool, consecutiveCompressedTimeouts: Int) -> Bool {
        rejected || decodeFailed || consecutiveCompressedTimeouts >= 2
    }

    // Essential location/charge must not starve if drive RTT is consistently slow.
    // The stricter latency/cooldown guard is applied only to optional probes.
    static func auxiliaryAllowed(consecutiveDriveSuccesses: Int) -> Bool {
        consecutiveDriveSuccesses >= 2
    }

    static func optionalProbeAllowed(secondsSinceFailure: TimeInterval, driveTurnSeconds: TimeInterval,
                                     driving: Bool) -> Bool {
        secondsSinceFailure >= 8 && (!driving || driveTurnSeconds <= 0.8)
    }

    static func optionalProbeRetryDelay(failures: Int) -> TimeInterval {
        failures >= 3 ? 300 : 60
    }
}
