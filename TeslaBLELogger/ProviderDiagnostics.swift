import Foundation

/// Only structured, bounded codes and fixed labels reach shared diagnostics.
/// Provider messages, response bodies, URLs, coordinates and API keys never do.
enum ProviderDiagnostics {
    struct ExPayload {
        var list: [[String: String]]
        var count: Int?
        var pageSize: Int?
    }

    static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return Int(number.stringValue) }
        if let text = value as? String { return Int(text) }
        return nil
    }

    static func kakaoCode(_ data: Data) -> Int? {
        guard let json = jsonObject(data), let code = integer(json["code"]),
              (-99999...99999).contains(code) else { return nil }
        return code
    }

    static func http(_ status: Int?, kakaoData: Data? = nil) -> String {
        guard let status else { return "HTTP 응답 없음" }
        let code = kakaoData.flatMap(kakaoCode)
        let reason: String
        if code == -10 || status == 429 { reason = "요청 한도 초과" }
        else if code == -401 || code == -903 || status == 401 { reason = "인증 키/앱 등록 확인" }
        else if status == 403 { reason = "API 사용 권한/설정 확인" }
        else if status == 400 { reason = "요청 값 확인" }
        else if (500...599).contains(status) { reason = "서버 오류" }
        else { reason = "요청 실패" }
        let suffix = code.map { " · code \($0)" } ?? ""
        return "HTTP \(status) · \(reason)\(suffix)"
    }

    static func transport(_ error: Error) -> String {
        if error is CancellationError { return "요청 취소" }
        guard let code = (error as? URLError)?.code else { return "통신 오류" }
        switch code {
        case .cancelled: return "요청 취소"
        case .timedOut: return "통신 시간 초과"
        case .notConnectedToInternet: return "인터넷 연결 없음"
        case .networkConnectionLost: return "인터넷 연결 끊김"
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed: return "서버 연결 실패"
        default: return "통신 오류(URLError \(code.rawValue))"
        }
    }

    static func ex(_ data: Data) -> (payload: ExPayload?, diagnostic: String) {
        guard let json = jsonObject(data) else { return (nil, "JSON 해석 실패") }
        guard let code = json["code"] as? String else { return (nil, "응답 코드 없음") }
        guard code == "SUCCESS" else {
            let safeCodes = ["ERROR", "FAIL", "INVALID_KEY", "INVALID_PARAMETER", "UNAUTHORIZED", "FORBIDDEN"]
            let safe = safeCodes.contains(code) ? code : "비정상"
            return (nil, "도로공사 응답 코드 \(safe)")
        }
        guard let rawList = json["list"] as? [[String: Any]] else {
            return (nil, "목록 형식 오류")
        }
        let list = rawList.map { element -> [String: String] in
            var row: [String: String] = [:]
            for (field, value) in element {
                if let string = value as? String { row[field] = string }
                else if let number = value as? NSNumber { row[field] = number.stringValue }
            }
            return row
        }
        return (ExPayload(list: list, count: integer(json["count"]), pageSize: integer(json["pageSize"])),
                "성공 · \(list.count)행")
    }

    static func completeCatalogue(locationRows: Int, count: Int?, lastPage: Int, pages: Int?) -> Bool {
        guard let count, let pages, count > 0, pages >= 1, pages <= 20,
              lastPage >= pages, locationRows >= count else { return false }
        return true
    }

    static func completeDirections(rows: Int, count: Int?) -> Bool {
        guard let count, count > 0 else { return false }
        return rows >= count
    }

    static func kakaoRoute(_ data: Data) -> (route: [String: Any]?, diagnostic: String) {
        guard let json = jsonObject(data) else { return (nil, "JSON 해석 실패") }
        guard let routes = json["routes"] as? [[String: Any]], let route = routes.first else {
            let code = kakaoCode(data).map { " · code \($0)" } ?? ""
            return (nil, "경로 응답 없음" + code)
        }
        guard let code = integer(route["result_code"]), (-99999...99999).contains(code) else {
            return (nil, "경로 결과 코드 없음")
        }
        guard code == 0 else { return (nil, "경로 결과 코드 \(code)") }
        return (route, "성공")
    }
}

/// In-memory retry gate. A changed key is allowed immediately; same-key
/// repeated updates don't spam a failing provider.
struct ProviderRetryGate {
    private var failedKey: String?
    private var failedAt: Date?
    private var consecutiveFailures = 0
    func canAttempt(key: String, now: Date = Date(), delay: TimeInterval) -> Bool {
        guard failedKey == key, let failedAt else { return true }
        let age = now.timeIntervalSince(failedAt)
        return age < 0 || age >= min(900, delay * Double(1 << min(4, max(0, consecutiveFailures - 1))))
    }
    mutating func markFailure(key: String, now: Date = Date()) {
        consecutiveFailures = failedKey == key ? min(5, consecutiveFailures + 1) : 1
        failedKey = key
        failedAt = now
    }
    mutating func reset() {
        failedKey = nil
        failedAt = nil
        consecutiveFailures = 0
    }
}
