import Foundation
import CryptoKit

/// test 전용: 기존 GetVehicleData 응답만 관찰한다. 요청 주기·권한·차량 제어는 바꾸지 않는다.
/// 알 수 없는 문자열/중첩 메시지는 원문을 남기지 않고 길이와 해시만 비교한다.
struct BLEFieldProbe {
    static let prefix = "[BLE 탐색] "
    private struct Snapshot {
        var fields: String
        var camera: String
        var speedBucket: Int?
        var loggedAt: Date
    }
    private var last: [String: Snapshot] = [:]
    private var failureLoggedAt: [String: Date] = [:]

    mutating func reset() {
        last.removeAll()
        failureLoggedAt.removeAll()
    }

    /// 공백도 남겨 "값 변화 없음"과 "응답을 받지 못함"을 구별한다.
    mutating func failed(category: String, now: Date = Date()) -> String? {
        last.removeValue(forKey: category)
        guard failureLoggedAt[category].map({ now.timeIntervalSince($0) >= 10 }) ?? true else { return nil }
        failureLoggedAt[category] = now
        return "\(Self.prefix)\(category) 응답 없음/실패 (미정의 필드 비교 불가)"
    }

    /// 카테고리별 별도 비교. 카메라 표시는 카카오 SDK 기준이며 테슬라 감속 원인을 뜻하지 않는다.
    mutating func observe(category: String, blocks: [(String, Data)], speedKmh: Double?,
                          camera: CameraAlert?, now: Date = Date()) -> String? {
        failureLoggedAt.removeValue(forKey: category)
        let fields = blocks.map { name, bytes in
            "\(name){\(Self.describe(bytes, redactNumeric: name != "drive"))}"
        }.joined(separator: " ")
        let cameraState: String
        if let camera {
            let kind = camera.isSection ? "구간진행" : (camera.isBackward ? "후면" : "접근")
            cameraState = "\(kind)/제한=\(camera.limitKmh.map { String($0) } ?? "-")"
        } else { cameraState = "없음" }
        let bucket = speedKmh.flatMap { speed -> Int? in
            guard speed.isFinite, speed >= 0, speed < 1000 else { return nil }
            return Int(speed / 2)
        }
        let previous = last[category]
        let cameraChanged = previous?.camera != cameraState
        let fieldsChanged = previous?.fields != fields
        let speedChanged = previous?.speedBucket != bucket
        let heartbeat = previous.map { now.timeIntervalSince($0.loggedAt) >= 10 } ?? true
        guard cameraChanged || fieldsChanged || speedChanged || heartbeat else { return nil }
        last[category] = Snapshot(fields: fields, camera: cameraState, speedBucket: bucket, loggedAt: now)
        let speed = speedKmh.map { String(format: "%.1f", $0) } ?? "-"
        let distance = camera.flatMap { $0.distanceM.isFinite ? String(format: "%.0f", $0.distanceM) : nil } ?? "-"
        let remain = camera.flatMap { $0.sectionRemainM }.map { String($0) } ?? "-"
        let average = camera.flatMap { $0.sectionAvgSpeedKmh }.map { String($0) } ?? "-"
        let changes = [fieldsChanged ? "필드" : nil, cameraChanged ? "카메라" : nil,
                       speedChanged ? "속도" : nil, heartbeat ? "기준" : nil].compactMap { $0 }.joined(separator: "+")
        return "\(Self.prefix)\(category) [\(changes)] BLE속도=\(speed)km/h 카카오=\(cameraState) 거리=\(distance)m 구간잔여=\(remain)m 평균=\(average) \(fields)"
    }

    /// protobuf wire 형식의 필드 번호·숫자 값·바이트 길이/해시를 출력한다.
    /// 고정 길이 수치는 해석을 단정하지 않고 원시 비트 값으로 표시한다.
    static func describe(_ data: Data, redactNumeric: Bool = false) -> String {
        guard !data.isEmpty else { return "-" }
        let bytes = [UInt8](data)
        var cursor = 0
        var fields: [String] = []
        func readVarint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard cursor < bytes.count else { return nil }
                let byte = bytes[cursor]
                cursor += 1
                if shift == 63 && byte > 1 { return nil }
                value |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return value }
            }
            return nil
        }
        func readFixed(_ length: Int) -> String? {
            guard length <= bytes.count - cursor else { return nil }
            let value = bytes[cursor..<(cursor + length)].reversed().map { String(format: "%02x", $0) }.joined()
            cursor += length
            return value
        }
        func fallback() -> String { "해석불가(n=\(bytes.count),sha=\(digest(data)))" }
        while cursor < bytes.count {
            guard let tag = readVarint(), tag >> 3 > 0, tag >> 3 <= 536_870_911 else { return fallback() }
            let field = tag >> 3
            switch tag & 7 {
            case 0:
                guard let value = readVarint() else { return fallback() }
                fields.append(redactNumeric ? "\(field):v" : "\(field):v=\(value)")
            case 1:
                guard let value = readFixed(8) else { return fallback() }
                fields.append(redactNumeric ? "\(field):f64" : "\(field):f64=0x\(value)")
            case 2:
                guard let length = readVarint(), length <= UInt64(bytes.count - cursor) else { return fallback() }
                let end = cursor + Int(length)
                let payload = Data(bytes[cursor..<end])
                cursor = end
                fields.append("\(field):bytes=\(length)/\(digest(payload))")
            case 5:
                guard let value = readFixed(4) else { return fallback() }
                fields.append(redactNumeric ? "\(field):f32" : "\(field):f32=0x\(value)")
            default: return fallback()
            }
        }
        return fields.joined(separator: ",")
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

