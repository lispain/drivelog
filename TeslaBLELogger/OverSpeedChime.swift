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

    /// 0.8.58: 카카오 SDK 단속 음성 종료 뒤 대기 과속 음성을 즉시 재생할 때
    /// 재생 간격을 새 재생 시각부터 다시 센다.
    mutating func authorizeRelease(at now: TimeInterval) {
        guard now.isFinite else { return }
        lastAttempt = now
    }

    static func shouldCancelForRouteChange(categoryChange: Bool, sameOutput: Bool) -> Bool {
        !(categoryChange && sameOutput)
    }
}

/// 0.8.58: 카카오 SDK 단속 음성 ↔ 앱 과속 음성(MP3) 직렬화 정책(16:49:21 겹침 수정).
/// SDK 단속 음성이 재생 중일 때는 앱 과속 음성을 즉시 재생하지 않고 보류하며,
/// 종료(didFinish) 때 최신 과속 상태를 다시 확인해 여전히 유효하면 그때 재생,
/// 해소됐으면 대기를 폐기한다. didFinish가 오지 않는 예외를 대비해 대기 상한(9초)을 둔다.
struct OverSpeedVoiceSerializationPolicy {
    static let maxWaitSeconds: TimeInterval = 9

    enum Action: Equatable {
        case none
        case play
        case stop
        case hold
        case discardPending
        case timeoutPlay
        case timeoutDiscard
    }

    private(set) var voice = OverSpeedVoicePolicy()
    private(set) var kakaoSafetyVoiceActive = false
    private(set) var pendingSince: TimeInterval?

    var interrupted: Bool { voice.interrupted }
    var pending: Bool { pendingSince != nil }

    mutating func setInterrupted(_ value: Bool) {
        voice.setInterrupted(value)
        if value { pendingSince = nil }
    }

    mutating func resetDrivingSession() {
        voice.resetDrivingSession()
        pendingSince = nil
        kakaoSafetyVoiceActive = false
    }

    /// 대기 중인 과속 음성을 취소한다(통화·오디오 인터럽트·세션 종료 등).
    mutating func cancelPending() { pendingSince = nil }

    /// 주기 판정(0.2초 BLE·GPS 경신).
    mutating func evaluate(active: Bool, enabled: Bool, playing: Bool, now: TimeInterval) -> Action {
        guard now.isFinite else { return .none }
        if let since = pendingSince, now - since >= Self.maxWaitSeconds {
            pendingSince = nil
            kakaoSafetyVoiceActive = false
            guard active, enabled, !voice.interrupted, !playing else { return .timeoutDiscard }
            voice.authorizeRelease(at: now)
            return .timeoutPlay
        }
        if pendingSince != nil {
            if !active || !enabled || voice.interrupted {
                pendingSince = nil
                return .discardPending
            }
            // 이미 대기 중이면 기본 정책을 다시 평가하지 않는다(반복 보류 로그·간격 예약 방지).
            return .none
        }
        switch voice.evaluate(active: active, enabled: enabled, playing: playing, now: now) {
        case .start:
            if kakaoSafetyVoiceActive {
                pendingSince = now
                return .hold
            }
            return .play
        case .stop:
            return .stop
        case .none:
            return .none
        }
    }

    /// 카카오 SDK 단속 음성 재생 시작(willPlay). 재생 중인 앱 과속 음성은 SDK에 양보한다.
    mutating func kakaoVoiceStarted(now: TimeInterval, active: Bool, enabled: Bool, playing: Bool) -> Action {
        kakaoSafetyVoiceActive = true
        guard playing else { return .none }
        if pendingSince == nil, active, enabled, !voice.interrupted, now.isFinite {
            pendingSince = now
        }
        return .stop
    }

    /// 카카오 SDK 단속 음성 재생 종료(didFinish). 대기 중이던 과속 음성을 최신 상태로 재판정한다.
    mutating func kakaoVoiceFinished(active: Bool, enabled: Bool, playing: Bool, now: TimeInterval) -> Action {
        kakaoSafetyVoiceActive = false
        guard pendingSince != nil, now.isFinite else { return .none }
        pendingSince = nil
        guard active, enabled, !voice.interrupted, !playing else { return .discardPending }
        voice.authorizeRelease(at: now)
        return .play
    }
}
