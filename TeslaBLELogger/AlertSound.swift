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
            Task { @MainActor in AlertSound.shared.stopSpeaking(reason: "통화 시작") }
        }
    }

    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        update(callObserver.calls)
    }
}
#endif

// MARK: - 과속 알림음 (자체 생성)
//
// 저작권 있는 음원을 복제하지 않고 사인파 비프를 직접 합성한다.
// - 제한속도 초과: 짧은 3음 차임(680→925→680Hz)을 4초 간격 반복 + 진동(0.8.9),
//   음성 "속도를 줄이세요"는 20초 간격으로만
// 과속 음성은 사용자 선택 8번 VoxCPM2 음원(오프라인), 리소스 오류 시 ko-KR TTS.
// 일반 음성 안내는 기존 AVSpeechSynthesizer(ko-KR)를 유지한다.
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
    private var overSpeedVoicePlayer: AVAudioPlayer?
    private let overSpeedFallbackSynthesizer = AVSpeechSynthesizer()
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?

    private var lastOverBeep: Date = .distantPast
    private var voicePolicy = OverSpeedVoiceSerializationPolicy()
    private var preparedOutputIDs: [String] = []
    /// 0.8.58: 카카오 SDK 단속 음성 ↔ 앱 과속 음성 직렬화 상태.
    private var lastOverSpeedActive = false
    private var pendingTimeoutWork: DispatchWorkItem?
    var onLog: ((String) -> Void)?

    private var isWarningVoicePlaying: Bool {
        overSpeedVoicePlayer?.isPlaying == true || overSpeedFallbackSynthesizer.isSpeaking
    }

    private init() {
        #if canImport(CallKit)
        // 카카오 안내만 쓰는 날에도 통화 감시가 켜져 있게 미리 만들어 둔다.
        _ = CallObserver.shared
        #endif
        // 0.7.182: 통화·블루투스·다른 앱 때문에 오디오 세션/라우트가 바뀌면 진행 중인 비프를 멈추고,
        // 다음 경고음 때 오디오 세션을 새로 준비한다(끊긴 세션에 재생을 걸어 앱이 죽는 일 방지).
        let center = NotificationCenter.default
        routeObserver = center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                           object: nil, queue: .main) { [weak self] notification in
            let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue ?? 0
            let previous = (notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
                            as? AVAudioSessionRouteDescription)?.outputs.map(\.uid)
            Task { @MainActor in self?.audioRouteChanged(reason: reason, previousOutputIDs: previous) }
        }
        interruptionObserver = center.addObserver(forName: AVAudioSession.interruptionNotification,
                                                  object: nil, queue: .main) { [weak self] notification in
            let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            Task { @MainActor in self?.audioInterrupted(type: type) }
        }
    }

    private func audioRouteChanged(reason: UInt, previousOutputIDs: [String]?) {
        let current = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid)
        let previous = previousOutputIDs.flatMap { $0.isEmpty ? nil : $0 } ?? preparedOutputIDs
        let sameOutput = !previous.isEmpty && previous == current
        let categoryChange = reason == AVAudioSession.RouteChangeReason.categoryChange.rawValue
        preparedOutputIDs = current
        // setCategory itself emits route notifications. An unchanged physical
        // output must not interrupt and deactivate our freshly started voice.
        guard OverSpeedVoicePolicy.shouldCancelForRouteChange(categoryChange: categoryChange,
                                                              sameOutput: sameOutput) else { return }
        if isWarningVoicePlaying || beepPlayer?.isPlaying == true {
            onLog?("진단: 오디오 출력 변경 · reason=\(reason)")
        }
        stopSpeaking(reason: "오디오 출력 변경")
        // Don't deactivate the shared session in response to its own route
        // notification. Prepare the current output on the next actual alert.
    }

    private func audioInterrupted(type: UInt?) {
        if type == AVAudioSession.InterruptionType.ended.rawValue {
            voicePolicy.setInterrupted(false)
            onLog?("진단: 오디오 인터럽트 종료")
            return
        }
        guard type == AVAudioSession.InterruptionType.began.rawValue else { return }
        voicePolicy.setInterrupted(true)
        onLog?("진단: 오디오 인터럽트 시작")
        stopSpeaking(reason: "오디오 인터럽트")
    }

    // MARK: 공개 API

    /// 제한속도 초과 상태일 때 반복 호출해도 내부 간격으로 조절된다.
    /// force=true면 경고가 켜지는 순간이라 간격과 무관하게 바로 울린다(0.7.135).
    /// 0.8.17: 사용자 선택 3번 차임을 울린다.
    func overSpeed(limitKmh: Int?, force: Bool = false) {
        let now = Date()
        if force || now.timeIntervalSince(lastOverBeep) > 4 {
            lastOverBeep = now
            overSpeedChime()
            #if canImport(UIKit)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            #endif
        }
    }

    /// 과속 해제는 현재 화면/차임에만 반영한다. 진행 중인 문장은 끝까지,
    /// 같은 경고의 음성 반복간격은 짧은 데이터 공백에도 그대로 유지한다.
    func overSpeedCleared() {
        lastOverBeep = .distantPast
    }

    func updateOverSpeedVoice(active: Bool) {
        lastOverSpeedActive = active
        let enabled = DriveSettings.voiceGuide && DriveSettings.cameraAlerts && !CallState.isOnCall
        switch voicePolicy.evaluate(active: active, enabled: enabled, playing: isWarningVoicePlaying,
                                    now: ProcessInfo.processInfo.systemUptime) {
        case .play:
            playOverSpeedVoice()
        case .timeoutPlay:
            onLog?("진단: 과속 음성 대기 상한 초과 · 재생")
            playOverSpeedVoice()
        case .timeoutDiscard:
            onLog?("진단: 과속 음성 대기 상한 초과 · 폐기")
        case .hold:
            onLog?("진단: 과속 음성 대기 · 카카오 SDK 재생 중")
            schedulePendingTimeout()
        case .discardPending:
            onLog?("진단: 대기 폐기 · 과속 해소")
        case .stop:
            stopOverSpeedVoice(reason: "음성 설정/통화/인터럽트")
        case .none:
            break
        }
    }

    /// 0.8.58: 카카오 SDK 단속 음성 재생 시작(willPlay).
    /// 진행 중인 앱 과속 음성은 SDK 음성에 양보하고, 시작 예정이던 과속 음성은 종료 후로 보류한다.
    func kakaoSafetyVoiceStarted() {
        let enabled = DriveSettings.voiceGuide && DriveSettings.cameraAlerts && !CallState.isOnCall
        switch voicePolicy.kakaoVoiceStarted(now: ProcessInfo.processInfo.systemUptime,
                                             active: lastOverSpeedActive, enabled: enabled,
                                             playing: isWarningVoicePlaying) {
        case .stop:
            stopOverSpeedVoice(reason: "카카오 단속 음성 시작")
            schedulePendingTimeout()
        default:
            break
        }
    }

    /// 0.8.58: 카카오 SDK 단속 음성 재생 종료(didFinish).
    /// 최신 과속 상태를 다시 확인해 여전히 유효하면 재생하고, 해소됐으면 대기 음성을 폐기한다.
    func kakaoSafetyVoiceFinished() {
        pendingTimeoutWork?.cancel()
        let enabled = DriveSettings.voiceGuide && DriveSettings.cameraAlerts && !CallState.isOnCall
        switch voicePolicy.kakaoVoiceFinished(active: lastOverSpeedActive, enabled: enabled,
                                              playing: isWarningVoicePlaying,
                                              now: ProcessInfo.processInfo.systemUptime) {
        case .play:
            playOverSpeedVoice()
        case .discardPending:
            onLog?("진단: 대기 폐기 · 과속 해소")
        default:
            break
        }
    }

    /// didFinish가 오지 않는 예외를 대비한 안전 대기 상한 검사 예약.
    private func schedulePendingTimeout() {
        pendingTimeoutWork?.cancel()
        guard voicePolicy.pending else { return }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.voicePolicy.pending else { return }
                self.updateOverSpeedVoice(active: self.lastOverSpeedActive)
            }
        }
        pendingTimeoutWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + OverSpeedVoiceSerializationPolicy.maxWaitSeconds + 0.05,
            execute: work)
    }

    /// 하차·주행 세션 종료 또는 알림 설정 꺼짐은 짧은 속도 변화와 달리 즉시 취소한다.
    func resetOverSpeed() {
        stopOverSpeedVoice(reason: "주행/경고 종료")
        beepPlayer?.stop()
        beepPlayer = nil
        lastOverBeep = .distantPast
        pendingTimeoutWork?.cancel()
        voicePolicy.resetDrivingSession()
        lastOverSpeedActive = false
    }

    /// 통화 및 실제 오디오 인터럽트 시 진행 중인 음성/비프를 바로 멈춘다.
    func stopSpeaking(reason: String = "오디오 정리") {
        stopOverSpeedVoice(reason: reason)
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        beepPlayer?.stop()
        beepPlayer = nil
        pendingTimeoutWork?.cancel()
        voicePolicy.cancelPending()
    }

    /// 백그라운드 유휴 자동 절전(0.8.15): 재생 중인 비프·음성을 멈추고 오디오 세션을 반납한다.
    /// 다음 경고음 때 prepareAudioSession()이 다시 활성화하므로 경고음 설정은 그대로 둔다.
    func releaseAudioSessionForIdleSleep() {
        stopSpeaking()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: 비프 합성

    /// 과속 경고음(0.8.17): 680 → 925 → 680Hz 3음 차임.
    /// 통화 중 차단·마스터 설정(cameraAlerts)·볼륨(alertVolume) 조건은 기존 비프와 같다.
    private func overSpeedChime() {
        guard !CallState.isOnCall, !voicePolicy.interrupted else { return }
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
            if session.category != .playback || session.mode != .default ||
                session.categoryOptions != [.mixWithOthers] {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            }
            try session.setActive(true)
            preparedOutputIDs = session.currentRoute.outputs.map(\.uid)
            return true
        } catch {
            return false
        }
    }

    /// 사용자 선택 3번 차임: 680 → 925 → 680Hz, 약 0.68초.
    /// 동일한 샘플 음색을 WAV로 합성하고 기존 설정 볼륨으로 재생한다.
    private func makeChimeWavData() -> Data? {
        let sampleRate = 44_100
        let samples = OverSpeedChime.samples(sampleRate: sampleRate)
        guard !samples.isEmpty else { return nil }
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

    /// 과속 경고 문장만 선택한 8번 음원으로 재생한다. 차임과 독립적으로 보존하고
    /// 기존 음성 볼륨을 적용한다. 파일 오류가 있을 때만 기존 한국어 TTS로 대체한다.
    private func playOverSpeedVoice() {
        guard !CallState.isOnCall, !voicePolicy.interrupted, !isWarningVoicePlaying,
              DriveSettings.voiceGuide, DriveSettings.cameraAlerts else { return }
        guard prepareAudioSession(), !CallState.isOnCall else {
            onLog?("진단: 과속 음성 재생 실패 · 오디오 세션")
            return
        }
        let volume = DriveSettings.voiceVolume
        if let url = Bundle.main.url(forResource: "OverSpeedWarningVoice", withExtension: "mp3"),
           let player = try? AVAudioPlayer(contentsOf: url) {
            player.volume = Float(volume)
            if player.prepareToPlay(), !CallState.isOnCall {
                overSpeedVoicePlayer = player
                if player.play() {
                    onLog?("진단: 과속 음성 재생 시작 · 앱 MP3")
                    return
                }
                overSpeedVoicePlayer = nil
            }
        }
        // 일반 내비 음성과 섞여 대기하지 않도록 과속 fallback도 독립적으로 정리한다.
        guard !CallState.isOnCall else { return }
        onLog?("진단: 과속 음성 재생 시작 · 앱 TTS")
        overSpeedFallbackSynthesizer.speak(makeUtterance("제한속도를 초과했습니다. 속도를 줄이세요.", volume: volume))
    }

    private func stopOverSpeedVoice(reason: String) {
        if isWarningVoicePlaying {
            onLog?("진단: 과속 음성 재생 중지 · \(reason)")
        }
        overSpeedVoicePlayer?.stop()
        overSpeedVoicePlayer = nil
        if overSpeedFallbackSynthesizer.isSpeaking {
            overSpeedFallbackSynthesizer.stopSpeaking(at: .immediate)
        }
    }

    /// 문장 하나를 지정한 볼륨으로 바로 읽는다(0.8.7).
    /// 안내 종료 멘트 앱 fallback처럼 다른 음성 스위치와 무관하게 한 문장만 내야 할 때 쓴다.
    /// 통화 중에는 말하지 않고, ko-KR·.playback + .mixWithOthers 세션 규칙을 그대로 따른다.
    func speakOnce(_ text: String, volume: Double) {
        guard !CallState.isOnCall, !voicePolicy.interrupted else { return }
        utter(text, volume: volume)
    }

    private func utter(_ text: String, volume: Double) {
        _ = prepareAudioSession()
        synthesizer.speak(makeUtterance(text, volume: volume))
    }

    private func makeUtterance(_ text: String, volume: Double) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "ko-KR")
        utterance.rate = 0.52
        // 설정 > 안내 멘트 볼륨(0.0~1.0)을 반영한다.
        utterance.volume = Float(volume)
        return utterance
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
// 카메라 접근 멘트(.safety)는 그대로 유지된다.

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
        AlertSound.shared.updateOverSpeedVoice(active: active)
    }

    /// 하차·연결 끊김·경고 설정 꺼짐 등은 진행 중인 문장까지 즉시 종료한다.
    func reset() {
        if isActive { isActive = false }
        AlertSound.shared.resetOverSpeed()
    }
}
