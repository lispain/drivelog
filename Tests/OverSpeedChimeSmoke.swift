import Foundation

@main
struct OverSpeedChimeSmoke {
    static func main() {
        let data = OverSpeedChime.samples()
        precondition(data.count == 29_987, "Preview duration changed")
        precondition(data.first == 0 && data.last == 0, "Click at waveform boundary")
        let peak = data.map { abs(Int($0)) }.max() ?? 0
        precondition(peak == 13_762, "Preview peak level changed")
        precondition(data[6_615..<8_599].allSatisfy { $0 == 0 }, "First gap must be silent")
        precondition(data[15_214..<17_198].allSatisfy { $0 == 0 }, "Second gap must be silent")
        let rms = sqrt(data.reduce(0.0) { $0 + pow(Double($1) / 32_768, 2) } / Double(data.count))
        precondition(rms > 0.12 && rms < 0.14, "Preview RMS changed")
        print("Selected 3-note chime smoke tests passed")
    }
}
