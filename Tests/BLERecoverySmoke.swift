import Foundation

// Standalone smoke for the same framer source used by the BLE package.
enum TeslaError: Error { case messageTooLarge(Int), invalidFrame }

@main
struct BLERecoverySmoke {
    static func main() throws {
        let t = Date(timeIntervalSince1970: 100)
        var framer = BLEFramer(chunkTimeout: 5)
        let a = Data([1, 2, 3]), b = Data([4, 5])
        let fa = try BLEFramer.encode(a), fb = try BLEFramer.encode(b)
        let head = try framer.receive(Data(fa.prefix(1)), now: t)
        precondition(head.isEmpty)
        let tail = try framer.receive(Data(fa.dropFirst()) + fb, now: t.addingTimeInterval(0.1))
        precondition(tail == [a, b])
        let partial = try framer.receive(Data(fa.prefix(3)), now: t.addingTimeInterval(1))
        precondition(partial.isEmpty)
        let reset = try framer.receive(fb, now: t.addingTimeInterval(7))
        precondition(reset == [b])
        do { _ = try framer.receive(Data([0, 0]), now: t.addingTimeInterval(8)); preconditionFailure("accepted zero frame") }
        catch TeslaError.invalidFrame { }
        let after = try framer.receive(fa, now: t.addingTimeInterval(9))
        precondition(after == [a])
        precondition(BLERecoveryPolicy.failureLimit(hadDriveSample: true, driving: true) == 3)
        precondition(BLERecoveryPolicy.failureLimit(hadDriveSample: false, driving: true) == 5)
        precondition(BLERecoveryPolicy.failureLimit(hadDriveSample: true, driving: false) == 5)
        precondition(!BLERecoveryPolicy.shouldUsePlain(rejected: false, decodeFailed: false, consecutiveCompressedTimeouts: 1))
        precondition(BLERecoveryPolicy.shouldUsePlain(rejected: false, decodeFailed: false, consecutiveCompressedTimeouts: 2))
        precondition(BLERecoveryPolicy.shouldUsePlain(rejected: true, decodeFailed: false, consecutiveCompressedTimeouts: 0))
        precondition(!BLERecoveryPolicy.auxiliaryAllowed(consecutiveDriveSuccesses: 1))
        precondition(BLERecoveryPolicy.auxiliaryAllowed(consecutiveDriveSuccesses: 2))
        precondition(!BLERecoveryPolicy.optionalProbeAllowed(secondsSinceFailure: 5, driveTurnSeconds: 0.4, driving: true))
        precondition(!BLERecoveryPolicy.optionalProbeAllowed(secondsSinceFailure: 10, driveTurnSeconds: 1, driving: true))
        precondition(BLERecoveryPolicy.optionalProbeAllowed(secondsSinceFailure: 10, driveTurnSeconds: 0.4, driving: true))
        precondition(BLERecoveryPolicy.optionalProbeRetryDelay(failures: 3) == 300)
        // Real compressed replies establish compatibility; ordinary missed reads do not undo it.
        precondition(!BLERecoveryPolicy.shouldUsePlain(rejected: false, decodeFailed: false,
            consecutiveCompressedTimeouts: 3, verifiedCompression: true))
        precondition(BLERecoveryPolicy.shouldUsePlain(rejected: true, decodeFailed: false,
            consecutiveCompressedTimeouts: 0, verifiedCompression: true))
        precondition(BLERecoveryPolicy.shouldUsePlain(rejected: false, decodeFailed: true,
            consecutiveCompressedTimeouts: 0, verifiedCompression: true))
        precondition(BLERecoveryPolicy.targetInterval(driving: true, recovering: false) == 0.65)
        precondition(BLERecoveryPolicy.targetInterval(driving: true, recovering: true) == 0.85)
        precondition(BLERecoveryPolicy.remainingDelay(turnSeconds: 1, driving: true, recovering: false) == 0.12)
        precondition(BLERecoveryPolicy.remainingDelay(turnSeconds: 0.5, driving: false, recovering: false) == 1.5)
        precondition(BLERecoveryPolicy.retryDelay(driving: true, timeout: true, failures: 1) == 0.2)
        precondition(BLERecoveryPolicy.retryDelay(driving: true, timeout: true, failures: 2) == 0.45)
        precondition(BLERecoveryPolicy.retryDelay(driving: false, timeout: true, failures: 1) == 0.5)
        precondition(BLERecoveryPolicy.retryDelay(driving: true, timeout: false, failures: 1) == 0.5)
        precondition(!BLERecoveryPolicy.auxiliaryAllowed(consecutiveDriveSuccesses: 2,
            secondsSinceFailure: 2, driveTurnSeconds: 0.5, driving: true))
        precondition(!BLERecoveryPolicy.auxiliaryAllowed(consecutiveDriveSuccesses: 2,
            secondsSinceFailure: 8, driveTurnSeconds: 1.2, driving: true))
        precondition(BLERecoveryPolicy.auxiliaryAllowed(consecutiveDriveSuccesses: 2,
            secondsSinceFailure: 2, driveTurnSeconds: 1.2, driving: true, overdue: true))
        precondition(!BLERecoveryPolicy.auxiliaryAllowed(consecutiveDriveSuccesses: 1,
            secondsSinceFailure: 8, driveTurnSeconds: 0.5, driving: true, overdue: true))
        precondition(BLERecoveryPolicy.auxiliaryAllowed(consecutiveDriveSuccesses: 2,
            secondsSinceFailure: 8, driveTurnSeconds: 0.5, driving: true))
        var timing = BLERecoveryPolicy.DriveTiming()
        for _ in 0..<5 { timing.succeeded(seconds: 0.5, driving: true) }
        precondition(timing.timeout == 2.5)
        for _ in 0..<12 { timing.succeeded(seconds: 0.5, driving: true) }
        precondition(abs(timing.timeout - 2.0) < 0.0001)
        // A single timeout keeps the deadline; only consecutive failures widen it.
        timing.failed(isTimeout: true, consecutiveFailures: 1)
        precondition(abs(timing.timeout - 2.0) < 0.0001)
        timing.failed(isTimeout: true, consecutiveFailures: 2)
        precondition(timing.timeout == 2.5)
        timing.failed(isTimeout: true, consecutiveFailures: 3)
        precondition(timing.timeout == 3.0)
        for _ in 0..<5 { timing.succeeded(seconds: 0.5, driving: true) }
        precondition(abs(timing.timeout - 2.5) < 0.0001)
        // Slower successful replies immediately restore generous deadlines; clamp at four seconds.
        timing.succeeded(seconds: 1.5, driving: true)
        precondition(timing.timeout == 3.5)
        timing.failed(isTimeout: true, consecutiveFailures: 2)
        precondition(timing.timeout == 4)
        timing.failed(isTimeout: true, consecutiveFailures: 3)
        precondition(timing.timeout == 4)
        for _ in 0..<30 { timing.succeeded(seconds: 0.5, driving: false) }
        precondition(timing.timeout == 2.5)
        // DriveState stays first; charge/location alternate by oldest overdue.
        precondition(BLERecoveryPolicy.turnReadPlan(chargeDue: false, locationDue: false,
            chargeAge: 0, locationAge: 0) == [.drive])
        precondition(BLERecoveryPolicy.turnReadPlan(chargeDue: true, locationDue: true,
            chargeAge: 20, locationAge: 10) == [.drive, .charge])
        precondition(BLERecoveryPolicy.turnReadPlan(chargeDue: true, locationDue: true,
            chargeAge: 10, locationAge: 20) == [.drive, .location])
        precondition(BLERecoveryPolicy.turnReadPlan(chargeDue: false, locationDue: true,
            chargeAge: 0, locationAge: 30) == [.drive, .location])
        precondition(BLERecoveryPolicy.turnReadPlan(chargeDue: true, locationDue: false,
            chargeAge: 30, locationAge: 0) == [.drive, .charge])
        // One immediate DriveState retry per single timeout; repeated timeouts back off.
        precondition(BLERecoveryPolicy.immediateDriveRetry(isTimeout: true, consecutiveTimeouts: 1))
        precondition(!BLERecoveryPolicy.immediateDriveRetry(isTimeout: true, consecutiveTimeouts: 2))
        precondition(!BLERecoveryPolicy.immediateDriveRetry(isTimeout: false, consecutiveTimeouts: 1))
        // Single in-flight serialization: a second request is suppressed, not overlapped.
        var gate = BLERecoveryPolicy.ReadGate()
        precondition(gate.begin(.drive) && gate.inFlight == .drive)
        precondition(!gate.begin(.charge) && gate.suppressed == 1 && gate.inFlight == .drive)
        gate.end(.charge)
        precondition(gate.inFlight == .drive, "Wrong category must not release the slot")
        gate.end(.drive)
        precondition(gate.inFlight == nil && gate.begin(.charge) && gate.inFlight == .charge)
        gate.end(.charge)
        precondition(gate.inFlight == nil)
        print("BLE framer and bounded recovery policies OK")
    }
}
