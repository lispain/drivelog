import Foundation

/// 공유/보관 진단 로그 전용. 실제 목적지·설정·기록 데이터와 차량 명령에는 적용하지 않는다.
enum LogPrivacy {
    private static let placeholder = "[개인정보 가림]"

    // 자유 입력 장소명/주소를 정규식으로 추측하지 않고, 해당 로그 이벤트 전체에서
    // 정해진 이벤트 이름과 비식별 진단 숫자만 남긴다. 이전 버전 로그도 같은 규칙으로 처리한다.
    private static let placeEventPrefixes = [
        "목적지 BLE 일괄 전송 시작:", "목적지 BLE 전송 시작:",
        "목적지 일괄 전송 건너뜀:", "목적지 전송 건너뜀:",
        "목적지 BLE 일괄 전송 실패:", "목적지 BLE 전송 실패:",
        "목적지 BLE 전송 시간 초과",
        "일괄 전송 모드: 버튼으로 앱 안내만",
        "경유지 도착",
        "진단: 오래된 미전송 정차지 자동 재시도 보류",
        "진단: 미전송 정차지 자동 재시도 중단",
        "진단: 미전송 정차지 자동 재시도 보류",
        "진단: 미전송 정차지 재시도",
        "진단: 내비 모드 경유지 추가",
        "진단: 내비 모드 목적지 설정",
        "진단: 차 목적지 자동 수신 검색",
        "진단: 차 목적지 자동 수신 실패",
        "진단: 차 목적지 자동 수신",
        "진단: 차 목적지 불일치 정리",
        "진단: 차 목적지가 이전 정차지",
        "진단: 차 목적지 다름",
        "진단: 카카오 경로 여정 생성 요청",
        "진단: 카카오 경로 주행 모드 시작",
        "진단: 내비 뷰가 목적지 변경 감지",
        "진단: 내비 뷰가 경유지 추가 감지",
        "진단: 내비 경로 변경(경유지 삭제 등)",
        "진단: 내비 경로 변경 취소",
        "진단: 내비 경로 유지",
        "진단: 내비 경로 동기화 보류(출발 위치 없음)",
        "진단: 내비 목적지 동기화 요청",
        "진단: 내비 목적지 여정 생성 실패",
        "진단: 내비 경로 재설정 완료",
        "진단: 주행 구간 삭제"
    ]
    private static let timestamp = try! NSRegularExpression(
        pattern: #"^\[(?:\d{4}-\d{2}-\d{2} )?\d{2}:\d{2}:\d{2}(?:\.\d+)?\] "#)
    // 사용자 이름·주소 등 임의 문자열 대신 이벤트에서 안전한 형식의 진단 수치만 별도로 추출.
    private static let diagnostics = try! NSRegularExpression(
        pattern: #"(?:payload\s+\d+B|경유지\s+\d+곳|\d+(?:\.\d+)?\s*(?:km|m|초|분|회|곳)|\d+/\d+)"#)

    // Older test builds emitted fixed-width location wire values as hex.
    // Strip values inside location blocks only, keeping field numbers/types and
    // leaving useful DriveState telemetry untouched. Reload and export both use this sanitizer.
    private static let probeLocationBlock = try! NSRegularExpression(
        pattern: #"(?i)\blocation\{[^}]*\}"#)
    private static let probeNumericValue = try! NSRegularExpression(
        pattern: #"(?i)(\b\d+:(?:f64|f32|v))=(?:0x[0-9a-f]+|[0-9]+)"#)

    private static let patterns: [(NSRegularExpression, String)] = [
        (#"(?i)https?://[^\s<>\x22']+"#, "[URL 가림]"),
        (#"(?i)\b(?:bearer|kakaoak)\s+[^\s,;\x22']+"#, "[인증값 가림]"),
        (#"(?i)(\b(?:access[_-]?token|refresh[_-]?token|client[_-]?secret|api[_-]?key|service[_-]?key|password|private[_-]?key)\b[\x22']?\s*[:=]\s*[\x22']?)[^\s,;\x22'\[\]}]+"#, "$1[인증값 가림]"),
        (#"(?<![A-Za-z0-9])(?=[A-HJ-NPR-Z0-9]{17}(?![A-Za-z0-9]))(?=[A-HJ-NPR-Z0-9]*[A-HJ-NPR-Z])(?=[A-HJ-NPR-Z0-9]*\d)[A-HJ-NPR-Z0-9]{17}(?![A-Za-z0-9])"#, "[VIN 가림]"),
        (#"(?i)\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#, "[이메일 가림]"),
        (#"(?<!\d)(?:\+82[ -]?)?01[016789][ -]?\d{3,4}[ -]?\d{4}(?!\d)"#, "[전화번호 가림]"),
        (#"(?<!\d)\d{6}-[1-8]\d{6}(?!\d)"#, "[식별번호 가림]"),
        (#"(?<!\d)\d{2,3}[가-힣]\d{4}(?!\d)"#, "[차량번호 가림]"),
        (#"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#, "[식별자 가림]"),
        (#"(?<![\d.])[-+]?\d{1,3}\.\d{2,}\s*[,|/]\s*[-+]?\d{1,3}\.\d{2,}(?![\d.])"#, "[좌표 가림]"),
        (#"(?i)((?:\blatitude|\blongitude|\blat|\blon|위도|경도)\s*[:=]\s*)[-+]?\d+(?:\.\d+)?"#, "$1[좌표 가림]"),
        (#"(?i)/(?:Users|home|var/mobile)/[^\s<>\x22']+"#, "[로컬 경로 가림]"),
        (#"(?<![A-Za-z0-9_+/-])[A-Za-z0-9_+/-]{32,}={0,2}(?![A-Za-z0-9_+/-])"#, "[긴 식별값 가림]")
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    /// 저장된 이전 버전 로그는 타임스탬프를 기준으로 원래 메시지 단위로 묶는다.
    /// 여러 줄짜리 장소/주소나 잘린 첫 줄이 실수로 그대로 공유되는 것을 방지한다.
    static func redactStoredText(_ text: String) -> [String] {
        var result: [String] = []
        var pending: String?
        for part in text.split(separator: "\n") {
            let line = String(part)
            if timestamp.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                if let pending { result.append(redact(pending)) }
                pending = line
            } else if let previous = pending {
                pending = previous + "\n" + line
            } else {
                result.append("[이전 로그 단편 가림]")
            }
        }
        if let pending { result.append(redact(pending)) }
        return result
    }

    static func redact(_ input: String) -> String {
        // 한 메시지가 여러 줄로 분리되면 주소/이름 일부가 새로운 비식별 이벤트처럼
        // 보일 수 있으므로 수신 단계에서 한 줄로 유지한다.
        let singleLine = input.components(separatedBy: .newlines).joined(separator: " ")
        let wholeRange = NSRange(singleLine.startIndex..., in: singleLine)
        let header: String
        var body: String
        if let match = timestamp.firstMatch(in: singleLine, range: wholeRange),
           let range = Range(match.range, in: singleLine) {
            header = String(singleLine[range])
            body = String(singleLine[range.upperBound...])
        } else {
            header = ""
            body = singleLine
        }
        if let prefix = placeEventPrefixes.first(where: { body.hasPrefix($0) }) {
            // 두 번 비식별화해도 숫자·이벤트가 중복 추가되지 않는다.
            let matches = diagnostics.matches(in: body, range: NSRange(body.startIndex..., in: body))
            let values = matches.compactMap { match in
                Range(match.range, in: body).map { String(body[$0]) }
            }
            body = prefix + " " + placeholder + (values.isEmpty ? "" : " · " + values.joined(separator: " · "))
        }
        if body.hasPrefix("[BLE 탐색] ") {
            let matches = probeLocationBlock.matches(in: body, range: NSRange(body.startIndex..., in: body))
            for match in matches.reversed() {
                guard let range = Range(match.range, in: body) else { continue }
                let original = String(body[range])
                let masked = probeNumericValue.stringByReplacingMatches(
                    in: original, range: NSRange(original.startIndex..., in: original), withTemplate: "$1")
                body.replaceSubrange(range, with: masked)
            }
        }
        for (pattern, replacement) in patterns {
            body = pattern.stringByReplacingMatches(in: body, range: NSRange(body.startIndex..., in: body),
                                                    withTemplate: replacement)
        }
        return header + body
    }
}
