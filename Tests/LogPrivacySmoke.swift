import Foundation

@main
struct LogPrivacySmoke {
    static func main() {
        let normal = "[09:12:00] 데이터 요청(카테고리 분리): 성공[주행] 기어=D 속도=있음"
        precondition(LogPrivacy.redact(normal) == normal)
        let probe = "[2026-12-29 09:11:22.123] [BLE 탐색] DriveState [필드+속도] BLE속도=59.5km/h 카카오=구간진행/제한=60 거리=423m 구간잔여=423m 평균=59 drive{21:bytes=15/abcdef0123456789,17:v=138}"
        precondition(LogPrivacy.redact(probe) == probe)
        // Synthetic bit patterns, not a real vehicle location.
        let legacyLocation = "[2026-12-29 09:11:23.123] [BLE 탐색] LocationState [필드] location{122:f64=0x4000000000000000,123:f64=0x4010000000000000,128:f32=0x3f800000,129:v=42} drive{25:v=1}"
        let maskedLocation = LogPrivacy.redact(legacyLocation)
        precondition(maskedLocation.contains("location{122:f64,123:f64,128:f32,129:v}"))
        precondition(maskedLocation.contains("drive{25:v=1}"))
        precondition(LogPrivacy.redact(maskedLocation) == maskedLocation)
        precondition(LogPrivacy.redactStoredText(normal + "\n" + legacyLocation) == [normal, maskedLocation])
        let route = "[09:12:00] 목적지 BLE 전송 시작: 비밀상호 · 비밀집주소 · location:위도|경도|이름(field 90), payload 123B"
        let cleanRoute = LogPrivacy.redact(route)
        precondition(!cleanRoute.contains("비밀상호") && !cleanRoute.contains("비밀집주소"))
        precondition(cleanRoute.contains("payload 123B"))
        precondition(LogPrivacy.redact(cleanRoute) == cleanRoute)
        let batch = "목적지 BLE 일괄 전송 시작: 비밀상호 → 비밀카페 · 2곳 일괄(field 90), payload 190B"
        precondition(!LogPrivacy.redact(batch).contains("비밀"))
        let car = "진단: 차 목적지 자동 수신 검색 · 차='비밀카페' · 위치 37.1234,127.5678"
        precondition(!LogPrivacy.redact(car).contains("비밀") && !LogPrivacy.redact(car).contains("37.1234"))
        let workbook = "진단: 주행 구간 삭제 · 2026-12-29 · 비밀집 → 비밀회사 · 12.5km"
        precondition(!LogPrivacy.redact(workbook).contains("비밀") && LogPrivacy.redact(workbook).contains("12.5km"))
        let multi = "목적지 BLE 전송 시작: 비밀상호\n비밀상세주소 · payload 100B"
        precondition(!LogPrivacy.redact(multi).contains("비밀"))
        let oldLog = "이전 비밀상세주소\n" + route + "\n비밀상세주소\n" + normal + "\n" + probe
        let restored = LogPrivacy.redactStoredText(oldLog)
        precondition(restored.count == 4)
        precondition(!restored.joined().contains("비밀"))
        precondition(restored[2] == normal && restored[3] == probe)
        let assignment = "error client_secret=exampleSecretValue"
        precondition(LogPrivacy.redact(LogPrivacy.redact(assignment)) == LogPrivacy.redact(assignment))
        let sensitive = "오류 https://example.invalid/?key=SYNTHETICSECRET · Bearer fake-token-value · VIN 5YJ3E1EA1JF000001 · demo@example.invalid · 010-0000-0000 · 37.1234,127.5678"
        let sanitized = LogPrivacy.redact(sensitive)
        for value in ["SYNTHETICSECRET", "fake-token-value", "5YJ3E1EA1JF000001", "demo@example.invalid", "010-0000-0000", "37.1234"] {
            precondition(!sanitized.contains(value), "민감정보 가림 실패")
        }
        print("LogPrivacy smoke tests passed")
    }
}
