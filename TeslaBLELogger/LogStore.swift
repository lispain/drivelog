import Foundation

/// 진단 로그는 저장/공유 전에 장소·주소·인증값 등 알려진 개인정보를 가린다.
final class LogStore {
    private var lines: [String] = []
    private let fileURL: URL
    private let stateLock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.lispain.teslablelogger.logstore.io", qos: .utility)
    private var pendingSave: DispatchWorkItem?
    private var saveGeneration = 0
    /// 0.7.139: 로그 한 줄마다 메인 스레드에서 파일 전체를 동기 저장하지 않고
    /// 2초 동안 모아 백그라운드에서 한 번만 저장한다.
    private static let saveDelay: TimeInterval = 2.0
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = documents.appendingPathComponent("diagnostic-log.txt")
        if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
            let original = Array(text.split(separator: "\n").map(String.init).suffix(300))
            lines = Array(LogPrivacy.redactStoredText(text).suffix(300))
            if lines != original { rewriteSanitizedSnapshot(lines) }
        }
    }

    // 이전 버전이 저장한 원문 로그도 한 번 가려서 디스크에 다시 저장한다.
    // 이 작업은 같은 직렬 큐에서 이후 저장/지우기와 순서가 보장된다.
    private func rewriteSanitizedSnapshot(_ snapshot: [String]) {
        let url = fileURL
        ioQueue.async {
            try? snapshot.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    var isEmpty: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lines.isEmpty
    }

    func add(_ message: String) {
        stateLock.lock()
        let line = "[\(formatter.string(from: Date()))] \(LogPrivacy.redact(message))"
        lines.append(line)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        saveGeneration += 1
        let generation = saveGeneration
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.writeSnapshot(expectedGeneration: generation)
        }
        pendingSave = work
        stateLock.unlock()
        ioQueue.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    /// 디바운스 뒤 직렬 백그라운드 큐에서 최신 스냅샷을 파일로 쓴다.
    private func writeSnapshot(expectedGeneration: Int) {
        stateLock.lock()
        guard saveGeneration == expectedGeneration else {
            stateLock.unlock()
            return
        }
        let snapshot = lines
        stateLock.unlock()
        let text = snapshot.joined(separator: "\n")
        try? text.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    func clear() {
        stateLock.lock()
        lines = []
        saveGeneration += 1
        pendingSave?.cancel()
        pendingSave = nil
        stateLock.unlock()
        // 진행 중이던 저장이 끝난 뒤 파일을 지운다(직렬 큐 순서 보장).
        let url = fileURL
        ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    var text: String {
        stateLock.lock()
        let snapshot = lines
        stateLock.unlock()
        return snapshot.joined(separator: "\n")
    }
}
