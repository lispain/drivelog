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
        print("BLE framer and bounded recovery policies OK")
    }
}
