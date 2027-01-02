import Foundation

/// 사용자 선택 3번과 동일한 자체 합성 차임. AVAudioPlayer의 모노 PCM WAV 입력용.
enum OverSpeedChime {
    static func samples(sampleRate: Int = 44_100) -> [Int16] {
        guard sampleRate > 0 else { return [] }
        let notes: [(frequency: Double, duration: Double, gap: Double, decayFraction: Double)] = [
            (680, 0.15, 0.045, 0.44),
            (925, 0.15, 0.045, 0.44),
            (680, 0.29, 0, 0.35)
        ]
        let rate = Double(sampleRate)
        func frames(_ seconds: Double) -> Int {
            Int((seconds * rate).rounded(.toNearestOrEven))
        }
        let attack = max(1, frames(0.012))
        let release = max(1, frames(0.045))
        var raw: [Double] = []
        for note in notes {
            let count = frames(note.duration)
            guard count > 0 else { continue }
            for frame in 0..<count {
                let t = Double(frame) / rate
                let attackEnv = 0.5 - 0.5 * cos(Double.pi * min(1, Double(frame) / Double(attack)))
                let releaseEnv = 0.5 - 0.5 * cos(Double.pi * min(1, Double(count - 1 - frame) / Double(release)))
                let phase = 2 * Double.pi * note.frequency * t
                let tone = sin(phase) + 0.10 * sin(2 * phase) + 0.035 * sin(3 * phase)
                let decay = exp(-t / (note.duration * note.decayFraction))
                raw.append(tone * attackEnv * releaseEnv * decay)
            }
            raw.append(contentsOf: repeatElement(0.0, count: frames(note.gap)))
        }
        let peak = raw.reduce(0.0) { max($0, abs($1)) }
        guard peak > 0 else { return [] }
        // 청취용 샘플도 동일하게 0.42 피크 정규화. 실제 볼륨은 기존 앱 설정을 따른다.
        let scale = 0.42 * Double(Int16.max) / peak
        return raw.map { Int16(($0 * scale).rounded(.toNearestOrEven)) }
    }
}

// Independent one-shot speech policy. Live threshold changes affect whether a
// new phrase may start, not whether the phrase already underway can finish.
// Use monotonic elapsed time so a clock change cannot restart it.
struct OverSpeedVoicePolicy {
    enum Action: Equatable { case none, start, stop }
    private var lastAttempt: TimeInterval?
    private(set) var interrupted = false

    mutating func evaluate(active: Bool, enabled: Bool, playing: Bool,
                           now: TimeInterval) -> Action {
        guard enabled, !interrupted else { return playing ? .stop : .none }
        guard active, !playing, now.isFinite else { return .none }
        if let lastAttempt, now < lastAttempt + 20 { return .none }
        // Reserve the interval for this attempt, even on a playback error:
        // do not repeatedly retry failed audio on every GPS/BLE sample.
        lastAttempt = now
        return .start
    }

    mutating func setInterrupted(_ value: Bool) {
        interrupted = value
    }

    mutating func resetDrivingSession() {
        lastAttempt = nil
        // An actual system interruption continues until its end notification.
    }

    static func shouldCancelForRouteChange(categoryChange: Bool, sameOutput: Bool) -> Bool {
        !(categoryChange && sameOutput)
    }
}
