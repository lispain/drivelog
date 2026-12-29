import Foundation

/// 앱 안에서 최근 진단 로그를 보관한다. VIN과 키는 기록하지 않는다.
final class LogStore {
    private var lines: [String] = []
    // test 전용 BLE 탐색 로그는 일반 진단의 최근 300줄을 밀어내지 않도록 별도 보존.
    private var probeLines: [String] = []
    private static let probeCapacity = 6000
    private static let probeMarker = "] " + BLEFieldProbe.prefix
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

    private let probeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = documents.appendingPathComponent("diagnostic-log.txt")
        if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
            let saved = text.split(separator: "\n").map(String.init)
            lines = Array(saved.filter { !$0.contains(Self.probeMarker) }.suffix(300))
            probeLines = Array(saved.filter { $0.contains(Self.probeMarker) }.suffix(Self.probeCapacity))
        }
    }

    var isEmpty: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lines.isEmpty && probeLines.isEmpty
    }

    func add(_ message: String) {
        stateLock.lock()
        let now = Date()
        if message.hasPrefix(BLEFieldProbe.prefix) {
            let line = "[\(probeFormatter.string(from: now))] \(message)"
            probeLines.append(line)
            if probeLines.count > Self.probeCapacity {
                probeLines.removeFirst(probeLines.count - Self.probeCapacity)
            }
        } else {
            lines.append("[\(formatter.string(from: now))] \(message)")
            if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        }
        // 계속 수신되는 탐색 로그에서도 저장이 무한히 미뤄지지 않도록 첫 추가 후 한 번씩 저장.
        guard pendingSave == nil else { stateLock.unlock(); return }
        saveGeneration += 1
        let generation = saveGeneration
        let work = DispatchWorkItem { [weak self] in
            self?.writeSnapshot(expectedGeneration: generation)
        }
        pendingSave = work
        stateLock.unlock()
        ioQueue.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    /// 2초 단위로 모은 최신 스냅샷을 직렬 백그라운드 큐에서 파일로 쓴다.
    private func writeSnapshot(expectedGeneration: Int) {
        stateLock.lock()
        guard saveGeneration == expectedGeneration else {
            stateLock.unlock()
            return
        }
        pendingSave = nil
        let snapshot = lines + probeLines
        stateLock.unlock()
        let text = snapshot.joined(separator: "\n")
        try? text.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    func clear() {
        stateLock.lock()
        lines = []
        probeLines = []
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
        let snapshot = lines + probeLines
        stateLock.unlock()
        return snapshot.joined(separator: "\n")
    }
}
