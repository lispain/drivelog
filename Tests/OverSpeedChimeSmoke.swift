import Foundation
import AVFoundation
import CryptoKit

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

        // CI runs from the repository root; verify exactly the auditioned asset and native decode.
        let url = URL(fileURLWithPath: "TeslaBLELogger/OverSpeedWarningVoice.mp3")
        let voiceData = try! Data(contentsOf: url)
        let checksum = SHA256.hash(data: voiceData).map { String(format: "%02x", $0) }.joined()
        precondition(checksum == "29ee358fd919d82969c3254e0abffc9f678124f49ebbf4c2386742227735293f",
                     "Selected 8th voice asset changed")
        let voice = try! AVAudioFile(forReading: url)
        precondition(voice.processingFormat.channelCount == 1, "Voice must be mono")
        precondition(voice.processingFormat.sampleRate == 48_000, "Voice sample rate mismatch")
        let duration = Double(voice.length) / voice.processingFormat.sampleRate
        precondition(duration > 2.8 && duration < 3.8, "Voice duration mismatch")
        let buffer = AVAudioPCMBuffer(pcmFormat: voice.processingFormat, frameCapacity: AVAudioFrameCount(voice.length))!
        try! voice.read(into: buffer)
        precondition(buffer.frameLength > 0, "Voice failed to decode")
        print("Selected 8th voice asset smoke tests passed")
    }
}
