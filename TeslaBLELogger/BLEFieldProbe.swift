import Foundation
import CryptoKit

/// test 전용: 기존 GetVehicleData 응답만 관찰한다. 요청 주기·권한·차량 제어는 바꾸지 않는다.
/// 미정의 숫자/문자열은 원문을 내보내지 않는다. 중첩 wire 모양도 의미가 확인된 스키마가 아니다.
struct BLEFieldProbe {
    static let prefix = "[BLE 탐색] "
    // Keep parsing, retained comparisons and diagnostic output bounded even for a large response.
    private static let maxBlockBytes = 16_384
    private static let maxNestedBytes = 256
    private static let maxFieldVisits = 96
    private struct Snapshot {
        var fingerprints: [String: Data]
        var camera: String
        var cameraDistanceBucket: Int?
        var speedBucket: Int?
        var profileTracking: Bool
        var loggedAt: Date
    }
    private var last: [String: Snapshot] = [:]
    private var failureLoggedAt: [String: Date] = [:]
    private var latest: [String: (date: Date, fingerprints: [String: Data])] = [:]
    private var lastMarkedAt: [String: Date] = [:]
    private var profileMarks: [String: [[String: Data]]] = [:]
    private var profileLogKey = SymmetricKey(size: .bits256)

    /// 두 번 이상 반복된 각 라벨의 안정 필드만 비교한다. 라벨은 사용자 입력이며 판정값이 아니다.
    mutating func markProfile(_ label: String, now: Date = Date()) -> String {
        guard ["신속", "스탠다드", "컴포트", "나무늘보"].contains(label) else {
            return Self.prefix + "프로필 라벨 저장 실패: 지원하지 않는 라벨"
        }
        var fields: [String: Data] = [:]
        var used: [String: Date] = [:]
        for (category, snapshot) in latest {
            let age = now.timeIntervalSince(snapshot.date)
            guard age >= 0, age <= 8, snapshot.date > (lastMarkedAt[category] ?? .distantPast),
                  ["DriveState", "GuiSettings", "VehicleConfig"].contains(category) else { continue }
            for (key, digest) in snapshot.fingerprints where Self.isProfileCandidate(key) {
                fields[category + "/" + key] = digest
                used[category] = snapshot.date
            }
        }
        guard !fields.isEmpty else { return Self.prefix + "프로필 라벨 저장 실패: 새로운 후보 필드 없음" }
        for (category, date) in used { lastMarkedAt[category] = date }
        profileMarks[label, default: []].append(fields)
        if profileMarks[label, default: []].count > 6 { profileMarks[label]?.removeFirst() }
        let repeated = profileMarks.filter { $0.value.count >= 2 }
        var candidates = Set<String>()
        if repeated.count >= 2, let first = repeated.values.first?.first {
            for key in first.keys {
                let values = repeated.values.compactMap { group -> Data? in
                    guard let value = group.first?[key], group.allSatisfy({ $0[key] == value }) else { return nil }
                    return value
                }
                // All compared labels must have a stable and distinct value. Even this association
                // is experimental and does not prove that the field is an FSD profile.
                if values.count == repeated.count, Set(values).count == repeated.count { candidates.insert(key) }
            }
        }
        let markCount = profileMarks[label]?.count ?? 0
        let candidateText = candidates.isEmpty ? "없음/미확인" : candidates.sorted().prefix(24).joined(separator: ",")
        return "\(Self.prefix)프로필 관측 \(label) · \(markCount)회 · 반복 비교 \(repeated.count)종 · 후보 \(candidateText) (의미 미확인)"
    }

    mutating func reset() {
        last.removeAll()
        failureLoggedAt.removeAll()
        latest.removeAll()
        lastMarkedAt.removeAll()
        profileMarks.removeAll()
        profileLogKey = SymmetricKey(size: .bits256)
    }

    /// 공백도 남겨 "값 변화 없음"과 "응답을 받지 못함"을 구별한다.
    mutating func failed(category: String, now: Date = Date()) -> String? {
        last.removeValue(forKey: category)
        latest.removeValue(forKey: category)
        guard failureLoggedAt[category].map({ now.timeIntervalSince($0) >= 10 }) ?? true else { return nil }
        failureLoggedAt[category] = now
        return "\(Self.prefix)\(category) 응답 없음/실패 (미정의 필드 비교 불가)"
    }

    /// 카테고리별 별도 비교. 카메라 표시는 카카오 SDK 기준이며 테슬라 감속 원인을 뜻하지 않는다.
    mutating func observe(category: String, blocks: [(String, Data)], speedKmh: Double?,
                          camera: CameraAlert?, profileTracking: Bool = false, now: Date = Date()) -> String? {
        failureLoggedAt.removeValue(forKey: category)
        var budget = Self.maxFieldVisits
        var grouped: [String: Data] = [:]
        let shapes = blocks.prefix(12).map { name, bytes in
            "\(name){\(Self.inspect(bytes, path: name, depth: 0, budget: &budget, grouped: &grouped, allowDriveValues: name == "drive"))}"
        }
        let fields = shapes.joined(separator: " ") + (blocks.count > 12 ? " [블록 제한]" : "")
        let fingerprints = grouped.mapValues { Data(SHA256.hash(data: $0)) }
        // Update even when a diagnostic line is throttled. A manual label uses only new, recent observations.
        latest[category] = (now, fingerprints)
        let cameraState: String
        if let camera {
            let kind = camera.isSection ? "구간진행" : (camera.isBackward ? "후면" : "접근")
            cameraState = "\(kind)/제한=\(camera.limitKmh.map { String($0) } ?? "-")"
        } else { cameraState = "없음" }
        let distanceBucket = camera.flatMap { alert -> Int? in
            guard alert.distanceM.isFinite, alert.distanceM >= 0, alert.distanceM <= 1_000_000 else { return nil }
            return Int(alert.distanceM / 25)
        }
        let bucket = speedKmh.flatMap { speed -> Int? in
            guard speed.isFinite, speed >= 0, speed < 1000 else { return nil }
            return Int(speed / 2)
        }
        let previous = last[category]
        let cameraChanged = previous?.camera != cameraState || previous?.cameraDistanceBucket != distanceBucket
        let fieldsChanged = previous?.fingerprints != fingerprints
        let trackingChanged = previous?.profileTracking != profileTracking
        let changed = Set((previous?.fingerprints.keys.map { $0 } ?? []) + Array(fingerprints.keys))
            .filter { previous?.fingerprints[$0] != fingerprints[$0] }
        let changedText = changed.sorted().prefix(24).joined(separator: ",")
        let speedChanged = previous?.speedBucket != bucket
        let elapsed = previous.map { now.timeIntervalSince($0.loggedAt) } ?? .infinity
        let heartbeat = elapsed >= 10 || elapsed < 0
        // One line per second per category at most in steady state. Comparisons remain against
        // the last emitted sample so a lasting change during the throttle window is logged next.
        guard elapsed >= 1 || elapsed < 0 else { return nil }
        guard cameraChanged || fieldsChanged || speedChanged || trackingChanged || heartbeat else { return nil }
        last[category] = Snapshot(fingerprints: fingerprints, camera: cameraState,
                                  cameraDistanceBucket: distanceBucket, speedBucket: bucket,
                                  profileTracking: profileTracking, loggedAt: now)
        let speed = bucket == nil ? "-" : speedKmh.map { String(format: "%.1f", $0) } ?? "-"
        let distance = distanceBucket == nil ? "-" : camera.map { String(format: "%.0f", $0.distanceM) } ?? "-"
        let remain = camera.flatMap { $0.sectionRemainM }.map { String($0) } ?? "-"
        let average = camera.flatMap { $0.sectionAvgSpeedKmh }.map { String($0) } ?? "-"
        let changes = [fieldsChanged ? "필드" : nil, cameraChanged ? "카메라" : nil,
                       speedChanged ? "속도" : nil, trackingChanged ? "탐색" : nil,
                       heartbeat ? "기준" : nil].compactMap { $0 }.joined(separator: "+")
        // Unclassified field paths and session-keyed tokens, not the field values. Their
        // alignment with a driver-selected profile or Kakao camera is a hypothesis only.
        let tokens = profileTracking ? profileTokens(fingerprints) : ""
        let profileText = profileTracking ? " 프로필지문=\(tokens.isEmpty ? "-" : tokens)" : ""
        return "\(Self.prefix)\(category) [\(changes)] BLE속도=\(speed)km/h 카카오=\(cameraState) 거리=\(distance)m 구간잔여=\(remain)m 평균=\(average) 변경필드=\(changedText)\(profileText) \(fields)"
    }

    private static func isProfileCandidate(_ key: String) -> Bool {
        let path = key.split(separator: ".")
        guard path.count >= 2, let number = UInt64(path[1]) else { return false }
        let root = path[0]
        if root == "drive" {
            // Field 21 contains monthly statistics; 16...25 are already accounted for by FSDBLEState.
            // Exclude their children too; don't mistake changing distance or activity for a profile.
            return !(16...25).contains(number)
        }
        if root == "response" || root == "vehicleData" {
            return number != 999 // observed common envelope flag, not a profile candidate
        }
        return root.hasPrefix("extra") && UInt64(root.dropFirst(5)) != nil
    }

    private func profileTokens(_ fingerprints: [String: Data]) -> String {
        let candidates = fingerprints.keys.filter { Self.isProfileCandidate($0) }.sorted()
        return candidates.prefix(24).compactMap { key -> String? in
            guard let value = fingerprints[key] else { return nil }
            let token = HMAC<SHA256>.authenticationCode(for: Data(key.utf8) + value, using: profileLogKey)
                .prefix(6).map { String(format: "%02x", $0) }.joined()
            return "\(key)=\(token)"
        }.joined(separator: ",")
    }

    /// Decode bounded wire-shape metadata; recursively inspect short, completely parseable
    /// byte payloads (max two levels). A wire? marker explicitly denotes a possible nested
    /// message, not a verified schema. No text, raw bytes or unkeyed value hashes are exported.
    private static func inspect(_ data: Data, path: String, depth: Int, budget: inout Int,
                                grouped: inout [String: Data], allowDriveValues: Bool) -> String {
        guard !data.isEmpty else { return "-" }
        guard budget > 0 else { return "제한" }
        guard data.count <= (depth == 0 ? maxBlockBytes : maxNestedBytes) else {
            return "큰블록(n=\(data.count))"
        }
        guard let decoded = BLEWireFields.decode(data) else { return "해석불가(n=\(data.count))" }
        let limit = depth == 0 ? 48 : 12
        // Do not interpret a packed value or arbitrary string as a sprawling message.
        if depth > 0, decoded.count > limit { return "제한" }
        var parts: [String] = []
        var processed = 0
        for field in decoded.prefix(limit) {
            guard budget > 0 else { break }
            budget -= 1
            processed += 1
            let key = "\(path).\(field.number)"
            let value: Data
            let wireType: UInt8
            var shape: String
            switch field.value {
            case .varint(let v):
                wireType = 0
                value = Data(String(v).utf8)
                // Only known DriveState statistics with the expected wire type/range.
                let known = depth == 0 && allowDriveValues &&
                    ((field.number == 22 && v <= 36500) || ((field.number == 24 || field.number == 25) && v <= 1))
                shape = known ? "v=\(v)" : "v"
            case .fixed64(let v):
                wireType = 1
                value = Data(String(v).utf8)
                shape = "f64"
            case .bytes(let bytes):
                wireType = 2
                value = bytes
                shape = "bytes=\(bytes.count)"
                if depth < 2, !bytes.isEmpty, bytes.count <= maxNestedBytes, budget > 0,
                   let nested = BLEWireFields.decode(bytes), !nested.isEmpty, nested.count <= 12 {
                    let child = inspect(bytes, path: key, depth: depth + 1, budget: &budget,
                                        grouped: &grouped, allowDriveValues: false)
                    shape += "/wire?[\(child)]"
                }
            case .fixed32(let v):
                wireType = 5
                value = Data(String(v).utf8)
                let miles = Float(bitPattern: v)
                let known = depth == 0 && allowDriveValues && (16...20).contains(field.number) &&
                    miles.isFinite && miles >= 0 && miles < 10_000_000
                shape = known ? "f32=0x" + String(format: "%08x", v) : "f32"
            }
            // Include type and repeated-field order in comparison. Unknown bytes and numeric
            // values are hashed in memory; only HMAC tokens (when opted in) leave the process.
            let digest = Data(SHA256.hash(data: Data([wireType]) + value))
            grouped[key, default: Data()].append(digest)
            parts.append("\(field.number):\(shape)")
        }
        if processed < decoded.count { parts.append("제한") }
        return parts.joined(separator: ",")
    }
}
