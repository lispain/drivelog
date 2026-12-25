import Foundation

/// 앱 안에서 최근 진단 로그를 보관한다. VIN과 키는 기록하지 않는다.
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
            lines = text.split(separator: "\n").map(String.init).suffix(300).map { $0 }
        }
    }

    var isEmpty: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lines.isEmpty
    }

    func add(_ message: String) {
        stateLock.lock()
        let line = "[\(formatter.string(from: Date()))] \(message)"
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
