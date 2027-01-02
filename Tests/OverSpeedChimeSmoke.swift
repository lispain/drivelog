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

        var policy = OverSpeedVoicePolicy()
        precondition(policy.evaluate(active: true, enabled: true, playing: false, now: 0) == .start)
        // A single inactive sample must neither stop nor reset an in-flight phrase.
        precondition(policy.evaluate(active: false, enabled: true, playing: true, now: 0.3) == .none)
        precondition(policy.evaluate(active: true, enabled: true, playing: true, now: 0.5) == .none)
        precondition(policy.evaluate(active: true, enabled: true, playing: false, now: 4) == .none)
        precondition(policy.evaluate(active: false, enabled: true, playing: false, now: 21) == .none)
        precondition(policy.evaluate(active: true, enabled: true, playing: false, now: 21) == .start)
        precondition(policy.evaluate(active: true, enabled: true, playing: true, now: 42) == .none)
        precondition(policy.evaluate(active: true, enabled: false, playing: true, now: 42) == .stop)
        policy.setInterrupted(true)
        precondition(policy.evaluate(active: true, enabled: true, playing: true, now: 43) == .stop)
        policy.resetDrivingSession()
        precondition(policy.evaluate(active: true, enabled: true, playing: false, now: 44) == .none)
        policy.setInterrupted(false)
        precondition(policy.evaluate(active: true, enabled: true, playing: false, now: 45) == .start)
        precondition(!OverSpeedVoicePolicy.shouldCancelForRouteChange(categoryChange: true, sameOutput: true))
        precondition(OverSpeedVoicePolicy.shouldCancelForRouteChange(categoryChange: true, sameOutput: false))
        precondition(OverSpeedVoicePolicy.shouldCancelForRouteChange(categoryChange: false, sameOutput: true))
        print("Overspeed voice continuity, cooldown and interruption smoke tests passed")

        // 0.8.58: 카카오 SDK 단속 음성 ↔ 앱 과속 음성(MP3) 직렬화(16:49:21 겹침 수정).
        var serial = OverSpeedVoiceSerializationPolicy()
        precondition(serial.kakaoVoiceStarted(now: 100, active: false, enabled: true, playing: false) == .none)
        precondition(serial.kakaoSafetyVoiceActive)
        // SDK 단속 음성 재생 중: 앱 과속 음성을 즉시 재생하지 않고 보관한다.
        precondition(serial.evaluate(active: true, enabled: true, playing: false, now: 101) == .hold)
        precondition(serial.pending && serial.pendingSince == 101)
        precondition(serial.evaluate(active: true, enabled: true, playing: false, now: 101.2) == .none)
        // 종료(didFinish) 시 여전히 과속이면 그때 재생한다.
        precondition(serial.kakaoVoiceFinished(active: true, enabled: true, playing: false, now: 105) == .play)
        precondition(!serial.pending && !serial.kakaoSafetyVoiceActive)
        precondition(serial.evaluate(active: true, enabled: true, playing: true, now: 105.4) == .none)
        precondition(serial.evaluate(active: true, enabled: true, playing: false, now: 110) == .none)
        precondition(serial.evaluate(active: true, enabled: true, playing: false, now: 125.1) == .play)

        // 종료 시 과속이 해소됐으면 대기 음성을 폐기한다.
        var resolved = OverSpeedVoiceSerializationPolicy()
        _ = resolved.kakaoVoiceStarted(now: 200, active: false, enabled: true, playing: false)
        precondition(resolved.evaluate(active: true, enabled: true, playing: false, now: 201) == .hold)
        precondition(resolved.kakaoVoiceFinished(active: false, enabled: true, playing: false, now: 206) == .discardPending)
        precondition(!resolved.pending)
        // 대기 중 과속이 해소돼도 폐기한다.
        var cleared = OverSpeedVoiceSerializationPolicy()
        _ = cleared.kakaoVoiceStarted(now: 300, active: false, enabled: true, playing: false)
        precondition(cleared.evaluate(active: true, enabled: true, playing: false, now: 301) == .hold)
        precondition(cleared.evaluate(active: false, enabled: true, playing: false, now: 302) == .discardPending)
        // didFinish 미수신: 9초 안전 상한을 넘으면 잠김 없이 최신 상태로 해제한다.
        precondition(OverSpeedVoiceSerializationPolicy.maxWaitSeconds >= 8
                     && OverSpeedVoiceSerializationPolicy.maxWaitSeconds <= 10)
        var timedOut = OverSpeedVoiceSerializationPolicy()
        _ = timedOut.kakaoVoiceStarted(now: 400, active: false, enabled: true, playing: false)
        precondition(timedOut.evaluate(active: true, enabled: true, playing: false, now: 401) == .hold)
        precondition(timedOut.evaluate(active: true, enabled: true, playing: false, now: 409.5) == .none)
        precondition(timedOut.evaluate(active: true, enabled: true, playing: false, now: 410.1) == .timeoutPlay)
        precondition(!timedOut.kakaoSafetyVoiceActive && !timedOut.pending)
        var timedOutResolved = OverSpeedVoiceSerializationPolicy()
        _ = timedOutResolved.kakaoVoiceStarted(now: 500, active: false, enabled: true, playing: false)
        precondition(timedOutResolved.evaluate(active: true, enabled: true, playing: false, now: 501) == .hold)
        precondition(timedOutResolved.evaluate(active: false, enabled: true, playing: false, now: 511) == .timeoutDiscard)
        // 이미 재생 중인 앱 과속 음성은 SDK 단속 음성에 양보하고, 종료 후 재생 대기한다.
        var yielding = OverSpeedVoiceSerializationPolicy()
        precondition(yielding.kakaoVoiceStarted(now: 600, active: true, enabled: true, playing: true) == .stop)
        precondition(yielding.pending)
        precondition(yielding.kakaoVoiceFinished(active: true, enabled: true, playing: false, now: 604) == .play)
        // 통화/인터럽트는 대기를 취소한다.
        var interrupted = OverSpeedVoiceSerializationPolicy()
        _ = interrupted.kakaoVoiceStarted(now: 700, active: false, enabled: true, playing: false)
        precondition(interrupted.evaluate(active: true, enabled: true, playing: false, now: 701) == .hold)
        interrupted.setInterrupted(true)
        precondition(!interrupted.pending)
        precondition(interrupted.evaluate(active: true, enabled: true, playing: false, now: 702) == .none)
        print("Overspeed voice ↔ Kakao safety voice serialization smoke tests passed")
    }
}
