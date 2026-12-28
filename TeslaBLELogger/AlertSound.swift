import Foundation
import Combine
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(CallKit)
import CallKit
#endif

// MARK: - 통화 중 음성 안내 차단
//
// 주행 중 전화를 하면 내비 음성 안내가 통화에 섮여 들리지 않게, 통화 중에는
// 앱 비프·TTS와 카카오 음성 안내를 모두 쉬운다(2026-12-18 요청).
// 통화 종료는 CXCallObserver가 알려 주므로 따로 조작하지 않아도 바로 돌아온다.

/// 지금 통화 중인지. 카카오 음성 안내 판단(`nonisolated`)에서도 읽어야 해서 잠금으로 감싼다.
enum CallState {
    private static let lock = NSLock()
    private static var onCall = false

    static var isOnCall: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onCall
    }

    fileprivate static func set(_ value: Bool) {
        lock.lock()
        onCall = value
        lock.unlock()
    }
}

#if canImport(CallKit)
/// 통화 시작·종료를 감시해 `CallState`를 갱신한다.
final class CallObserver: NSObject, CXCallObserverDelegate {
    static let shared = CallObserver()
    private let observer = CXCallObserver()

    private override init() {
        super.init()
        observer.setDelegate(self, queue: .main)
        update(observer.calls)
    }

    private func update(_ calls: [CXCall]) {
        let onCall = calls.contains { !$0.hasEnded }
        let wasOnCall = CallState.isOnCall
        CallState.set(onCall)
        // 통화가 막 시작됐으면 이미 울리던 안내를 바로 끊는다.
        if onCall, !wasOnCall {
            Task { @MainActor in AlertSound.shared.stopSpeaking() }
        }
    }

    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        update(callObserver.calls)
    }
}
#endif

// MARK: - 단속 알림음 (자체 생성)
//
// 저작권 있는 음원을 복제하지 않고 사인파 비프를 직접 합성한다.
// - 카메라 접근: 부드러운 2연 비프(880Hz) + 한국어 음성 안내 1회
//   (800m 진입 시, 300m 이내에서 한 번 더 짧게)
// - 제한속도 초과: 부드러운 2음 차임(딩-동, C5→G5)을 4초 간격 반복 + 진동(0.8.9),
//   음성 "속도를 줄이세요"는 20초 간격으로만
// 음성 안내는 AVSpeechSynthesizer(ko-KR)로 가능해 함께 구현했다.
// 오디오 세션은 .playback + .mixWithOthers라 무음 스위치와 무관하게 들리고,
// 재생 중인 음악은 작아지지 않고 그대로 유지된다(ducking 없음).
// PiP와 같은 카테고리를 써서 서로 세션을 뺏지 않는다.

@MainActor
final class AlertSound {
    static let shared = AlertSound()

    /// 0.7.182: AVAudioPlayerNode.scheduleBuffer가 ObjC 예외(EXC_CRASH SIGABRT)로
    /// 앱을 강제 종료시키던 문제(2026-12-24 06:57:29·07:10:48)를 없애기 위해,
    /// 합성한 비프를 WAV 데이터로 만들어 AVAudioPlayer로 재생한다.
    /// AVAudioPlayer는 실패해도 Swift 오류(try?)로만 돌아와 앱을 죽이지 않는다.
    private let synthesizer = AVSpeechSynthesizer()
    private var beepPlayer: AVAudioPlayer?
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?

    private var announcedKey: String?
    private var announcedClose = false
    private var lastOverBeep: Date = .distantPast
    private var lastOverVoice: Date = .distantPast

    private init() {
        #if canImport(CallKit)
        // 카카오 안내만 쓰는 날에도 통화 감시가 켜져 있게 미리 만들어 둔다.
        _ = CallObserver.shared
        #endif
        // 0.7.182: 통화·블루투스·다른 앱 때문에 오디오 세션/라우트가 바뀌면 진행 중인 비프를 멈추고,
        // 다음 경고음 때 오디오 세션을 새로 준비한다(끊긴 세션에 재생을 걸어 앱이 죽는 일 방지).
        let center = NotificationCenter.default
        routeObserver = center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.audioSessionChanged() }
        }
        interruptionObserver = center.addObserver(forName: AVAudioSession.interruptionNotification,
                                                  object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.audioSessionChanged() }
        }
    }

    /// 라우트·세션 변경(전화·블루투스·다른 앱) 시 재생을 멈추고 세션을 정리한다.
    private func audioSessionChanged() {
        beepPlayer?.stop()
        beepPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: 공개 API

    /// 단속 카메라가 안내 범위에 들어올 때/가까워질 때 호출한다. 중복 안내는 내부에서 막는다.
    func cameraApproach(name: String, limitKmh: Int?, distanceM: Double) {
        let key = "\(name)|\(limitKmh ?? 0)"
        if announcedKey != key {
            announcedKey = key
            announcedClose = distanceM <= 300
            beep(frequency: 880, count: 2, duration: 0.12, gap: 0.09)
            let limitText = limitKmh.map { " 제한속도 \($0)킬로미터입니다." } ?? ""
            speak("전방에 \(name)가 있습니다.\(limitText)")
        } else if !announcedClose, distanceM <= 300 {
            announcedClose = true
            beep(frequency: 880, count: 2, duration: 0.12, gap: 0.09)
        }
    }

    /// 제한속도 초과 상태일 때 반복 호출해도 내부 간격으로 조절된다.
    /// force=true면 경고가 켜지는 순간이라 간격과 무관하게 바로 울린다(0.7.135).
    /// 0.8.9: 1320Hz 단음 3연 비프 대신 부드러운 2음 차임(딩-동, C5→G5)을 울린다.
    func overSpeed(limitKmh: Int?, force: Bool = false) {
        let now = Date()
        if force || now.timeIntervalSince(lastOverBeep) > 4 {
            lastOverBeep = now
            overSpeedChime()
            #if canImport(UIKit)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            #endif
        }
        if now.timeIntervalSince(lastOverVoice) > 20 {
            lastOverVoice = now
            speak("제한속도를 초과했습니다. 속도를 줄이세요.")
        }
    }

    /// 과속 경고가 꺼지면 다음 켜짐 때 비프·음성이 바로 나갈 수 있게 간격을 초기화한다.
    func overSpeedCleared() {
        lastOverBeep = .distantPast
        lastOverVoice = .distantPast
    }

    /// 안내가 끝나면 다음 카메라를 새로 안내할 수 있게 초기화한다.
    func cameraCleared() {
        announcedKey = nil
        announcedClose = false
    }

    /// 통화가 시작되면 진행 중인 비프·음성을 바로 멈춘다(설정은 그대로 둔다).
    func stopSpeaking() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        beepPlayer?.stop()
        beepPlayer = nil
    }

    // MARK: 비프 합성

    private func beep(frequency: Double, count: Int, duration: Double, gap: Double) {
        // 통화 중에는 내비 음성 안내를 울리지 않는다.
        guard !CallState.isOnCall else { return }
        // 과속 단속 경고(마스터)가 꺼져 있으면 비프를 울리지 않는다.
        // (0.7.69부터 단속 경고음은 과속 단속 경고에 통합됐다)
        guard DriveSettings.cameraAlerts else { return }
        // 0.7.182: 오디오 세션 준비·버퍼 생성·재생 중 어느 단계가 실패해도 로그만 남기고 건너뛴다.
        // (AVAudioPlayerNode를 쓰지 않으므로 ObjC 예외로 앱이 종료되는 일이 없다)
        guard let data = makeWavData(frequency: frequency, count: count,
                                     duration: duration, gap: gap),
              prepareAudioSession() else { return }
        playWav(data)
    }

    /// 과속 경고음(0.8.9): 부드러운 2음 차임(딩-동, C5 523.25Hz → G5 783.99Hz).
    /// 통화 중 차단·마스터 설정(cameraAlerts)·볼륨(alertVolume) 조건은 기존 비프와 같다.
    private func overSpeedChime() {
        guard !CallState.isOnCall else { return }
        guard DriveSettings.cameraAlerts else { return }
        guard let data = makeChimeWavData(), prepareAudioSession() else { return }
        playWav(data)
    }

    /// 합성한 WAV를 설정 볼륨으로 재생한다. 실패해도 앱을 죽이지 않고 경고음만 건너뛴다.
    private func playWav(_ data: Data) {
        do {
            let player = try AVAudioPlayer(data: data)
            player.volume = Float(DriveSettings.alertVolume)
            player.prepareToPlay()
            beepPlayer = player
            player.play()
        } catch {
            beepPlayer = nil
        }
    }

    /// 오디오 세션을 경고음용(.playback + .mixWithOthers)으로 활성화한다.
    /// 다른 앱·통화·시스템 상태로 실패하면 크래시 없이 false를 돌려주고 경고음만 건너뛴다.
    private func prepareAudioSession() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            return true
        } catch {
            return false
        }
    }

    /// 비프를 16비트 모노 PCM WAV 데이터로 합성한다.(클릭 노이즈 방지용 페이드 인/아웃 포함)
    private func makeWavData(frequency: Double, count: Int, duration: Double, gap: Double) -> Data? {
        let sampleRate = 44_100
        let toneFrames = Int(Double(sampleRate) * duration)
        let gapFrames = Int(Double(sampleRate) * gap)
        let totalFrames = count * toneFrames + max(0, count - 1) * gapFrames
        guard totalFrames > 0 else { return nil }
        var samples = [Int16](repeating: 0, count: totalFrames)
        for beepIndex in 0..<count {
            let start = beepIndex * (toneFrames + gapFrames)
            for frame in 0..<toneFrames {
                let t = Double(frame) / Double(sampleRate)
                let envelope = min(1.0, min(Double(frame), Double(toneFrames - frame))
                    / (Double(sampleRate) * 0.01))
                let value = max(-1.0, min(1.0, sin(2 * .pi * frequency * t) * 0.5 * envelope))
                samples[start + frame] = Int16(value * 32767)
            }
        }
        return Self.wavData(from: samples, sampleRate: sampleRate)
    }

    /// 부드러운 2음 차임을 16비트 모노 PCM WAV로 합성한다(0.8.9).
    /// 1음 C5(523.25Hz) → 2음 G5(783.99Hz). 짧은 어택 뒤 지수 감쇠 엔벨로프로 울리고,
    /// 2·3배음을 작게 섞어 종소리처럼 따뜻하게 만든 뒤 끝은 0으로 페이드해 클릭을 막는다.
    private func makeChimeWavData() -> Data? {
        let sampleRate = 44_100
        let notes: [(frequency: Double, duration: Double)] = [(523.25, 0.42), (783.99, 0.62)]
        let gapFrames = Int(Double(sampleRate) * 0.03)
        let noteFrames = notes.map { Int(Double(sampleRate) * $0.duration) }
        let totalFrames = noteFrames.reduce(0, +) + gapFrames * max(0, notes.count - 1)
        guard totalFrames > 0 else { return nil }
        var samples = [Int16](repeating: 0, count: totalFrames)
        var cursor = 0
        for (index, note) in notes.enumerated() {
            let frames = noteFrames[index]
            let attackFrames = max(1.0, Double(sampleRate) * 0.012)
            // 지수 감쇠: 2음은 조금 더 길게 울려 '동' 하는 여운을 남긴다.
            let decayTau = note.duration * (index == 0 ? 0.26 : 0.30)
            let releaseFrames = max(1, min(frames / 6, Int(Double(sampleRate) * 0.05)))
            for frame in 0..<frames {
                let t = Double(frame) / Double(sampleRate)
                let attackEnv = min(1.0, Double(frame) / attackFrames)
                let decayEnv = exp(-t / decayTau)
                let releaseEnv: Double = frame >= frames - releaseFrames
                    ? Double(frames - frame) / Double(releaseFrames) : 1.0
                let envelope = attackEnv * decayEnv * releaseEnv
                let phase = 2 * .pi * note.frequency * t
                // 부드러운 배음 소량: 2배음 12%, 3배음 4%
                let tone = sin(phase) + 0.12 * sin(2 * phase) + 0.04 * sin(3 * phase)
                let value = max(-1.0, min(1.0, tone * 0.42 * envelope))
                samples[cursor + frame] = Int16(value * 32767)
            }
            cursor += frames + gapFrames
        }
        return Self.wavData(from: samples, sampleRate: sampleRate)
    }

    /// 16비트 모노 PCM 샘플을 WAV 파일 데이터로 감싼다.
    private static func wavData(from samples: [Int16], sampleRate: Int) -> Data {
        var data = Data()
        let dataSize = samples.count * 2
        func appendLE32(_ value: UInt32) {
            var x = value.littleEndian
            withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ value: UInt16) {
            var x = value.littleEndian
            withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        appendLE32(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendLE32(16)
        appendLE16(1)                       // PCM
        appendLE16(1)                       // 모노
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate * 2))  // 바이트/초
        appendLE16(2)                       // 블록 정렬
        appendLE16(16)                      // 비트 깊이
        data.append(contentsOf: Array("data".utf8))
        appendLE32(UInt32(dataSize))
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    // MARK: 음성 안내

    private func speak(_ text: String) {
        // 통화 중에는 말하지 않는다. 통화가 끝나면 다시 정상으로 돌아온다.
        guard !CallState.isOnCall else { return }
        // 설정에서 음성 안내 멘트를 끄면 말하지 않는다.
        guard DriveSettings.voiceGuide, DriveSettings.cameraAlerts else { return }
        utter(text, volume: DriveSettings.voiceVolume)
    }

    /// 문장 하나를 지정한 볼륨으로 바로 읽는다(0.8.7).
    /// 안내 종료 멘트 앱 fallback처럼 다른 음성 스위치와 무관하게 한 문장만 내야 할 때 쓴다.
    /// 통화 중에는 말하지 않고, ko-KR·.playback + .mixWithOthers 세션 규칙을 그대로 따른다.
    func speakOnce(_ text: String, volume: Double) {
        guard !CallState.isOnCall else { return }
        utter(text, volume: volume)
    }

    private func utter(_ text: String, volume: Double) {
        _ = prepareAudioSession()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "ko-KR")
        utterance.rate = 0.52
        // 설정 > 안내 멘트 볼륨(0.0~1.0)을 반영한다.
        utterance.volume = Float(volume)
        synthesizer.speak(utterance)
    }
}

// MARK: - 과속 경고 단일 판정 (0.7.135)
//
// 깜빡임(대시보드·PiP)과 경고음이 서로 다른 기준으로 돌던 것을 하나로 합쳤다.
// 기준은 사용자가 설정한 퍼센트 하나뿐이다: 단속 카메라가 잡힌 상태에서
// 표시 속도 >= 제한속도 × (1 + 설정 퍼센트)이면 경고가 켜진다.
// AppModel이 BLE 샘플·폰 GPS 콜백마다 update를 불러 판정하고,
// 켜지는 순간 앱 비프를 울리고 켜져 있는 동안 4초 간격으로 반복한다.
// 카카오 SDK 과속 경고음(.alert)은 KakaoSafety에서 차단하므로 이중으로 울리지 않고,
// 카메라 접근 멘트(.safety)는 그대로 유지된다. OSM 대체 경로도 이 판정만 쓴다.

@MainActor
final class OverSpeedWarning: ObservableObject {
    static let shared = OverSpeedWarning()

    /// 지금 과속 경고가 켜져 있는지. 대시보드·PiP 깜빡임이 이 값을 그대로 본다.
    @Published private(set) var isActive = false

    private init() {}

    /// AppModel이 샘플·위치 갱신마다 부른다. active는 설정 퍼센트 기준 판정 결과다.
    func update(active: Bool, limitKmh: Int?) {
        if active {
            if !isActive {
                isActive = true
                // 켜지는 순간 바로 울려 깜빡임 시작과 첫 소리를 맞춘다.
                AlertSound.shared.overSpeed(limitKmh: limitKmh, force: true)
            } else {
                // 켜져 있는 동안은 AlertSound 내부 4초 간격으로 반복된다.
                AlertSound.shared.overSpeed(limitKmh: limitKmh)
            }
        } else if isActive {
            isActive = false
            AlertSound.shared.overSpeedCleared()
        }
    }

    /// 하차·연결 끊김 등으로 경고를 즉시 끈다.
    func reset() {
        update(active: false, limitKmh: nil)
    }
}
