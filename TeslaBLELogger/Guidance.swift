import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 공통 거리/방위 계산

enum GeoMath {
    static func distanceM(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let r = 6_371_000.0
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dp = (lat2 - lat1) * .pi / 180, dl = (lon2 - lon1) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(sqrt(a))
    }
    /// 0=북, 90=동
    static func bearing(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let p1 = lat1 * .pi / 180, p2 = lat2 * .pi / 180
        let dl = (lon2 - lon1) * .pi / 180
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }
}

// MARK: - 과속 단속 카메라 안내
//
// 단속 카메라 안내는 KakaoSafety.swift(KNSDK 안전운행 모드)가 담당한다.
// 네이티브 앱 키가 없거나 인증에 실패하면 단속 안내가 켜지지 않는다.

struct CameraAlert {
    var distanceM: Double
    var limitKmh: Int?
    var name: String
    var isOverSpeed: Bool
    var isSection: Bool = false
    var sectionAvgSpeedKmh: Int? = nil
    var sectionRemainM: Int? = nil
    /// 뒤에서 찍는(후면) 단속 카메라. 구간 단속이 아닐 때만 참이 된다.
    var isBackward: Bool = false
}

// MARK: - 카카오 길찾기 경로 안내 (경로 비교 팝업)
//
// 자동차 길찾기 REST API는 기존 카카오 REST 키로 쓸 수 있다.
// roads(도로 좌표)를 이어 붙여 경로선을 만들고, guides(안내 지점)로 다음·그다음 안내와
// 남은 분기점 목록을 만든다. 경로 주변 휴게소와 충전기는 HighwayRestService가 찾는다.
// 차선 안내는 제휴 SDK(KNSDK) 전용이라 REST 응답에 없어 안내 문구+화살표로 대체한다.

struct RoutePoint {
    var lat: Double
    var lon: Double

    /// 경로선 지문(0.7.111). 점 개수·처음·끝만 비교하면 중간 경로가 바뀐 재탐색 경로선을
    /// 놓칠 수 있어, 앞뒤와 균등 간격 표본점(최대 9개)을 함께 지문으로 만든다.
    static func fingerprint(_ points: [RoutePoint]) -> String {
        guard !points.isEmpty else { return "0" }
        let sampleCount = min(points.count, 9)
        var parts = ["\(points.count)"]
        if sampleCount == 1 {
            parts.append("\(points[0].lat),\(points[0].lon)")
        } else {
            for index in 0..<sampleCount {
                let pointIndex = Int((Double(index) * Double(points.count - 1)
                                      / Double(sampleCount - 1)).rounded())
                let point = points[pointIndex]
                parts.append("\(point.lat),\(point.lon)")
            }
        }
        return parts.joined(separator: "|")
    }
}

/// 카카오 길찾기 응답의 도로 좌표를 이어 붙인 경로선.
/// 경로 시작부터의 거리(along)를 미리 계산해 두고, 현재 위치를 투영해 남은 거리를 구한다.
struct RoutePolyline {
    var points: [RoutePoint] = []
    private(set) var cumulative: [Double] = []
    private(set) var totalM: Double = 0

    init(points: [RoutePoint] = []) {
        self.points = points
        rebuild()
    }

    /// 같은 자리를 반복하는 점은 건너뛰고 덧붙인다. 누적 거리는 rebuild()로 한 번에 계산한다.
    mutating func append(_ point: RoutePoint) {
        if let last = points.last,
           GeoMath.distanceM(lat1: last.lat, lon1: last.lon, lat2: point.lat, lon2: point.lon) < 1.0 {
            return
        }
        points.append(point)
    }

    mutating func rebuild() {
        cumulative = []
        var total = 0.0
        for (index, point) in points.enumerated() {
            if index > 0 {
                let previous = points[index - 1]
                total += GeoMath.distanceM(lat1: previous.lat, lon1: previous.lon,
                                           lat2: point.lat, lon2: point.lon)
            }
            cumulative.append(total)
        }
        totalM = total
    }

    var isEmpty: Bool { points.count < 2 }

    /// 점을 경로선에 투영해 (경로 시작부터의 거리, 경로선에서 떨어진 거리)를 구한다.
    func project(lat: Double, lon: Double, within range: ClosedRange<Double>? = nil) -> (alongM: Double, offsetM: Double) {
        guard !isEmpty, cumulative.count == points.count else {
            return (0, .greatestFiniteMagnitude)
        }
        let metersPerDegLat = 111_320.0
        let metersPerDegLon = 111_320.0 * cos(lat * .pi / 180)
        var bestAlong = 0.0
        var bestOffset = Double.greatestFiniteMagnitude
        for index in 1..<points.count {
            let segmentStart = cumulative[index - 1], segmentEnd = cumulative[index]
            if let range, segmentEnd < range.lowerBound || segmentStart > range.upperBound { continue }
            let a = points[index - 1]
            let b = points[index]
            let ax = (a.lon - lon) * metersPerDegLon, ay = (a.lat - lat) * metersPerDegLat
            let bx = (b.lon - lon) * metersPerDegLon, by = (b.lat - lat) * metersPerDegLat
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            var t = 0.0
            if lengthSquared > 0 {
                t = max(0, min(1, -(ax * dx + ay * dy) / lengthSquared))
            }
            if let range, segmentEnd > segmentStart {
                let lower = max(0, (range.lowerBound - segmentStart) / (segmentEnd - segmentStart))
                let upper = min(1, (range.upperBound - segmentStart) / (segmentEnd - segmentStart))
                t = max(lower, min(upper, t))
            }
            let px = ax + dx * t, py = ay + dy * t
            let offset = (px * px + py * py).squareRoot()
            if offset < bestOffset - 0.001 {
                bestOffset = offset
                let segment = cumulative[index] - cumulative[index - 1]
                bestAlong = cumulative[index - 1] + segment * t
            }
        }
        return (bestAlong, bestOffset)
    }

    /// 경로 시작부터 alongM 떨어진 지점의 좌표.
    func point(at alongM: Double) -> RoutePoint {
        guard let first = points.first, cumulative.count == points.count else {
            return points.first ?? RoutePoint(lat: 0, lon: 0)
        }
        guard alongM > 0 else { return first }
        guard alongM < totalM, points.count > 1 else { return points.last ?? first }
        var low = 0
        var high = cumulative.count - 1
        while low < high {
            let mid = (low + high) / 2
            if cumulative[mid] < alongM { low = mid + 1 } else { high = mid }
        }
        let upper = max(1, low)
        let lower = upper - 1
        let a = points[lower]
        let b = points[upper]
        let segment = cumulative[upper] - cumulative[lower]
        let t = segment > 0 ? (alongM - cumulative[lower]) / segment : 0
        return RoutePoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
    }
}

/// 지금 위치 기준 남은 안내 한 단계 (분기점·교차로·진출로 등).
struct RouteStep: Identifiable, Equatable {
    let id: Int
    var name: String
    var guidance: String
    /// 카카오 길찾기 guides[].type 숫자 코드(좌회전 1, 우회전 2, 10·11시 방향 등).
    var guideType: Int? = nil
    /// 지금 위치에서 이 안내 지점까지 남은 거리(m).
    var distanceM: Double
    var latitude: Double
    var longitude: Double
    /// 카카오내비 SDK(KNRGCode)에서 온 안내일 때의 화살표(0.7.117). nil이면 guideType·문구로 고른다.
    var symbol: String? = nil
}

/// 카카오 길찾기 한 번의 결과로 화면에 그릴 모든 값.
struct RouteGuide {
    var destinationName: String
    var nextGuidance: String
    /// 다음 안내·그다음 안내의 카카오 guides[].type 코드. 화살표 세분화에 쓴다.
    var nextGuideType: Int? = nil
    var secondGuideType: Int? = nil
    var nextDistanceM: Double
    var remainingM: Double
    var durationSec: Double
    /// 바로 다음 안내 지점 이름 (예: "판교JC")
    var nextName: String = ""
    /// 그다음 안내 (오른쪽에 작게)
    var secondGuidance: String = ""
    var secondDistanceM: Double = 0
    /// 남은 분기점·교차로 목록 (가까운 순)
    var upcomingSteps: [RouteStep] = []
    /// 경로상 휴게소 (가까운 순)
    var restAreas: [RouteRestArea] = []
    /// 휴게소·충전기 안내 한 줄 (예: "충전 상태 12:03 기준")
    var restInfoNote: String = ""
    /// 내비 모드 지도에 그릴 경로선(카카오 길찾기 roads를 이어 붙인 좌표).
    var routePoints: [RoutePoint] = []
    /// 카카오내비 SDK(KNRGCode) 안내일 때의 현재·다음 회전 화살표(0.7.117).
    /// nil이면 nextGuideType·문구로 고른다.
    var nextSymbol: String? = nil
    var secondSymbol: String? = nil
    /// 현재 SDK 주경로에 한정된 예상 통행료(REST 상세 경로에 합성하지 않는다).
    var tollGates: [RouteTollGate] = []
    var nextTollGate: RouteTollGate? = nil
    var expectedTollWon: Int? = nil

    /// 파란 박스를 펼쳤을 때 보여 줄 분기점 + 휴게소 통합 목록 (가까운 순).
    var timeline: [RouteTimelineItem] {
        // restAreas에 이미 들어 있는 휴게소와 같은 휴게소를 가리키는 안내 지점은
        // 분기점 카드로 중복 표시하지 않고 녹색 휴게소 카드 하나로 합친다.
        func isRestStepDuplicate(_ step: RouteStep) -> Bool {
            let name = step.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let guidance = step.guidance.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = name.isEmpty ? guidance : name
            let stepBase = HighwayRestService.baseName(label)
            let stepHasRest = (name + " " + guidance).contains("휴게소")
            return restAreas.contains { area in
                if !stepBase.isEmpty, HighwayRestService.baseName(area.name) == stepBase {
                    return true
                }
                return stepHasRest && area.name.contains("휴게소")
                    && abs(area.distanceM - step.distanceM) <= 1500
            }
        }
        var items: [RouteTimelineItem] = upcomingSteps
            .filter { !isRestStepDuplicate($0) }
            .map { step in
                let guidance = step.guidance.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = step.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return RouteTimelineItem(id: "step-\(step.id)", kind: .junction,
                                         title: name.isEmpty ? guidance : name,
                                         subtitle: name.isEmpty ? "" : guidance,
                                         distanceM: step.distanceM, restArea: nil,
                                         guideType: step.guideType, symbol: step.symbol)
            }
        for area in restAreas {
            items.append(RouteTimelineItem(id: "rest-\(area.id)", kind: .restArea,
                                           title: area.name, subtitle: area.subtitle,
                                           distanceM: area.distanceM, restArea: area))
        }
        return items.sorted { $0.distanceM < $1.distanceM }
    }
}

/// 길찾기 응답에서 뽑은 안내 지점.
struct RoutePlannedStep {
    var name: String
    var guidance: String
    /// 카카오 길찾기 guides[].type 숫자 코드.
    var guideType: Int? = nil
    var latitude: Double
    var longitude: Double
    /// 경로 시작부터 이 지점까지의 거리(m).
    var alongM: Double = 0
    /// 제공자별로 이미 해석된 아이콘. 네이버 type은 카카오 guideType으로 전달하지 않는다.
    var symbol: String? = nil
    /// 네이버는 공식 코드 기준으로 상세 목록 포함 여부도 결정한다.
    var includeInTimeline: Bool? = nil
}

extension RouteGuide {
    /// 카카오 길찾기 guides[].type(없으면 안내 문구)에 맞는 TBT 화살표.
    /// 대시보드·내비 모드·PiP·위젯이 모두 이 함수 하나를 쓰고, 표시할 때는 `TurnIcon`을 거친다.
    /// 유턴(3 또는 "유턴")은 세로 유턴 토큰(`TurnSymbol.uturn`), 회전교차로(30~41·70~81 또는
    /// "회전교차로 N시"·"로터리 N시")는 출구 시계판 토큰(`TurnSymbol.roundabout(hour:)`)을 돌려준다.
    static func symbolName(type: Int?, guidance: String) -> String {
        if let type {
            switch type {
            case 101: return "mappin.and.ellipse"
            case 3: return TurnSymbol.uturn
            case 1: return "arrow.turn.up.left"
            case 2: return "arrow.turn.up.right"
            case 20, 21, 22: return "arrow.turn.down.right"
            case 24, 25, 26: return "arrow.turn.down.left"
            case 5, 8, 11, 27, 28, 43, 46, 48, 82: return "arrow.up.left"
            case 6, 7, 9, 10, 12, 18, 19, 42, 44, 45, 47, 49, 83: return "arrow.up.right"
            case 30...41: return TurnSymbol.roundabout(hour: type - 29)   // 30=1시 … 41=12시
            case 70...81: return TurnSymbol.roundabout(hour: type - 69)   // 70=1시 … 81=12시
            case 86: return "arrow.merge"
            case 0, 14, 15, 29, 84, 85, 300, 301: return "arrow.up"
            default: break
            }
        }
        // type이 없거나 목록에 없는 값이면 안내 문구로 폴백해 세분화한다.
        if guidance.contains("목적지") || guidance.contains("도착") { return "mappin.and.ellipse" }
        if guidance.contains("유턴") { return TurnSymbol.uturn }
        // "회전교차로 11시"·"로터리 12시"처럼 출구 시각을 알 수 있으면 시계판 토큰을 쓴다.
        if let hour = TurnSymbol.roundaboutHour(in: guidance) { return TurnSymbol.roundabout(hour: hour) }
        if guidance.contains("로터리") || guidance.contains("회전교차로") { return "arrow.triangle.2.circlepath" }
        if guidance.contains("합류") { return "arrow.merge" }
        // "11시"가 "1시"를 포함하므로 10·11시를 먼저 본다.
        if guidance.contains("10시") || guidance.contains("11시")
            || guidance.contains("왼쪽 방향") || guidance.contains("좌측") { return "arrow.up.left" }
        // "12시"가 "2시"를 포함하므로 1·2시보다 먼저 본다. 정면 직진이다.
        if guidance.contains("12시") { return "arrow.up" }
        if guidance.contains("1시") || guidance.contains("2시")
            || guidance.contains("오른쪽 방향") || guidance.contains("우측")
            || guidance.contains("출구") || guidance.contains("진출") { return "arrow.up.right" }
        if guidance.contains("좌회전") || guidance.contains("왼쪽") { return "arrow.turn.up.left" }
        if guidance.contains("우회전") || guidance.contains("오른쪽") { return "arrow.turn.up.right" }
        return "arrow.up"
    }

    // MARK: 카카오내비 SDK(KNRGCode) → 화살표·한글 안내 (0.7.117)
    //
    // KNGuidance(KNGuide_Route.curDirection·nextDirection, KNRoute.mainDirectionList)가 주는
    // KNRGCode(KNSDKDef.h)를 앱의 기존 회전 아이콘과 한글 안내 문구로 빠짐없이 옮긴다.
    // 계기판 상단 TBT 배너·경로 상세·PiP·잠금화면이 내비 모드(KNNaviView)와 같은 회전을 그린다.

    /// KNRGCode에 맞는 TBT 화살표. 유턴·회차지점은 세로 유턴 토큰(`TurnSymbol.uturn`),
    /// 회전교차로(30~41·70~81)는 출구 시각을 담은 시계판 토큰(`TurnSymbol.roundabout(hour:)`)을 준다.
    static func symbolName(rgCode: Int) -> String {
        switch rgCode {
        case 101:
            return "mappin.and.ellipse"                 // 목적지 도착
        case 3, 906:
            return TurnSymbol.uturn                     // 유턴 · 회차지점
        case 1, 63:
            return "arrow.turn.up.left"                 // 좌회전 · 비보호 좌회전
        case 2:
            return "arrow.turn.up.right"                // 우회전
        case 5, 8, 11, 43, 46, 48, 66, 67, 82, 87, 88, 91, 92:
            return "arrow.up.left"                      // 왼쪽 방향·좌측 진출입·좌측 직진·좌측 터널·고가·지하차도
        case 6, 7, 9, 10, 12, 42, 44, 45, 47, 49, 68, 69, 83, 89, 90, 93, 94:
            return "arrow.up.right"                     // 오른쪽 방향·우측 진출입·우측 직진·우측 터널·고가·지하차도
        case 18...29:
            // 18=Direction_1(1시 방향) … 29=Direction_12(12시 방향).
            switch rgCode - 17 {
            case 12: return "arrow.up"
            case 10, 11: return "arrow.up.left"
            case 1, 2: return "arrow.up.right"
            case 3...5: return "arrow.turn.up.right"
            case 7...9: return "arrow.turn.up.left"
            default: return TurnSymbol.uturn            // 6시 = 유턴
            }
        case 30...41: return TurnSymbol.roundabout(hour: rgCode - 29)   // 회전교차로 1~12시
        case 70...81: return TurnSymbol.roundabout(hour: rgCode - 69)   // 로터리 1~12시
        case 86:
            return "arrow.merge"                        // 합류
        default:
            // 직진(0) · 고가/지하차도(14~17) · 터널(64,65) · 요금소(84,85) · 페리 · 실내(900~905) · 출발(100) 등
            return "arrow.up"
        }
    }

    /// KNRGCode에 맞는 한글 안내 문구.
    /// includeName이 참이면 표지판 방면명(`directionNames`)이나 노드명(`nodeName`)을 앞에 붙여
    /// "일산 방면 좌회전"·"판교JC에서 우회전"처럼 보여 준다. 작은 "그다음 안내" 칸에서는 끈다.
    static func guidanceText(rgCode: Int, nodeName: String? = nil,
                             directionNames: [String]? = nil, includeName: Bool = true) -> String {
        let base: String
        switch rgCode {
        case 100: base = "출발"
        case 101: return "목적지 도착"
        case 1000: base = "경유지"
        case 0: base = "직진"
        case 1: base = "좌회전"
        case 2: base = "우회전"
        case 3: base = "유턴"
        case 5: base = "왼쪽 방향"
        case 6: base = "오른쪽 방향"
        case 7: base = "고속도로 진출"
        case 8: base = "왼쪽 고속도로 진출"
        case 9: base = "오른쪽 고속도로 진출"
        case 10: base = "고속도로 진입"
        case 11: base = "왼쪽 고속도로 진입"
        case 12: base = "오른쪽 고속도로 진입"
        case 14: base = "고가차도 진입"
        case 15: base = "지하차도 진입"
        case 16: base = "고가차도 옆길"
        case 17: base = "지하차도 옆길"
        case 18...29: base = "\(rgCode - 17)시 방향"
        case 30...41: base = "회전교차로 \(rgCode - 29)시 방향"
        case 42: base = "도시고속도로 진출"
        case 43: base = "왼쪽 도시고속도로 진출"
        case 44: base = "오른쪽 도시고속도로 진출"
        case 45: base = "도시고속도로 진입"
        case 46: base = "왼쪽 도시고속도로 진입"
        case 47: base = "오른쪽 도시고속도로 진입"
        case 48: base = "고속도로 왼쪽 차로 이동"
        case 49: base = "고속도로 오른쪽 차로 이동"
        case 61: base = "페리 승선"
        case 62: base = "페리 하선"
        case 63: base = "비보호 좌회전"
        case 64: base = "터널 진입"
        case 65: base = "터널 옆길"
        case 66: base = "왼쪽 터널 진입"
        case 67: base = "왼쪽 터널 옆길"
        case 68: base = "오른쪽 터널 진입"
        case 69: base = "오른쪽 터널 옆길"
        case 70...81: base = "회전교차로 \(rgCode - 69)시 방향"
        case 82: base = "왼쪽 직진"
        case 83: base = "오른쪽 직진"
        case 84: base = "요금소"
        case 85: base = "하이패스 요금소"
        case 86: base = "합류"
        case 87: base = "왼쪽 고가차도 진입"
        case 88: base = "왼쪽 고가차도 옆길"
        case 89: base = "오른쪽 고가차도 진입"
        case 90: base = "오른쪽 고가차도 옆길"
        case 91: base = "왼쪽 지하차도 진입"
        case 92: base = "왼쪽 지하차도 옆길"
        case 93: base = "오른쪽 지하차도 진입"
        case 94: base = "오른쪽 지하차도 옆길"
        case 900: base = "주차장 진입"
        case 901: base = "주차장 진출"
        case 902: base = "주차장 상층 이동"
        case 903: base = "주차장 하층 이동"
        case 904: base = "인접 주차장으로 진출"
        case 905: base = "인접 주차장에서 진입"
        case 906: base = "회차지점"
        default: base = "직진"
        }
        guard includeName, rgCode != 100 else { return base }
        let direction = directionNames?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        if !direction.isEmpty { return "\(direction) 방면 \(base)" }
        let node = (nodeName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !node.isEmpty, !base.contains(node) { return "\(node)에서 \(base)" }
        return base
    }

    /// 카카오내비 SDK(KNGuidance)가 알려 준 실시간 경로 안내 값(0.7.117)을 덮어쓴다.
    /// TBT 회전(현재·다음)·거리·남은 거리·도착 시간·주요 회전 목록을 SDK 값으로 맞춰
    /// 계기판·PiP·잠금화면이 내비 모드(KNNaviView)와 같은 경로를 보여 주게 한다.
    /// 휴게소·충전기(restAreas·restInfoNote)와 안전운행 경로선(routePoints)은 REST 값을 유지한다.
    func applying(sdk: SdkRouteGuide) -> RouteGuide {
        var merged = self
        if !sdk.destinationName.isEmpty { merged.destinationName = sdk.destinationName }
        merged.nextGuidance = sdk.nextGuidance
        merged.nextGuideType = nil
        merged.nextSymbol = sdk.nextSymbol
        merged.nextDistanceM = sdk.nextDistanceM
        merged.nextName = sdk.nextName
        merged.secondGuidance = sdk.secondGuidance
        merged.secondGuideType = nil
        merged.secondSymbol = sdk.secondSymbol
        merged.secondDistanceM = sdk.secondDistanceM
        merged.remainingM = sdk.remainingM
        merged.durationSec = sdk.remainingSec
        merged.tollGates = sdk.tollGates
        merged.nextTollGate = sdk.nextTollGate
        merged.expectedTollWon = sdk.expectedTollWon
        if !sdk.upcomingSteps.isEmpty { merged.upcomingSteps = sdk.upcomingSteps }
        return merged
    }
}

/// 카카오 길찾기 roads 한 구간의 도로명과 경로상 위치. 휴게소 노선 대조에 쓴다.
struct RouteRoadSegment {
    var name: String
    var startAlongM: Double
    var endAlongM: Double
}

/// 안내 문구에 이름으로 들어 있는 휴게소 지점.
struct RouteRestPoint {
    var name: String
    var latitude: Double
    var longitude: Double
}

/// 길찾기 응답 한 번을 파싱한 결과.
struct ParsedRoute {
    var polyline: RoutePolyline
    var steps: [RoutePlannedStep]
    var restPoints: [RouteRestPoint]
    var roadSegments: [RouteRoadSegment] = []
    // Provider-verified cumulative end positions of each ordered stop leg. Empty means ambiguous.
    var legEndsM: [Double] = []
    var afterFirstStop: FinalETASupport.Amount? = nil
    var remainingM: Double
    var durationSec: Double
}

@MainActor
final class RouteGuideService: ObservableObject {
    /// PiP 타이머처럼 대시보드 뷰 밖에서도 경로 안내(TBT·도착 정보)를 읽을 수 있게 공유한다.
    static let shared = RouteGuideService()
    // AppModel owns refresh scheduling. The dashboard observes the same RAM cache
    // even when its view is recreated, without affecting live SDK guidance.
    static let finalDetail = RouteGuideService(detailOnly: true)

    // 최종 경로 상세는 읽기 전용. 실제 SDK 경로·카메라 필터·PiP/잠금화면에는 영향 없음.
    private let detailOnly: Bool
    private var detailFetchInFlight = false
    private var normalFetchInFlight = false
    private var detailFetchTask: Task<Void, Never>?
    private var detailVisible = false
    private var detailRestSnapshot: ParsedRoute?
    private var detailRestNeedsLoad = false
    private var lastHiddenProjectionAt = Date.distantPast
    private(set) var detailRemainingM: Double?
    var onDetailResult: ((String, RouteEngine, Double, Double, FinalETASupport.Amount?) -> Void)?
    @Published private(set) var detailState = "최종 목적지까지 경로 조회 중…"
    private(set) var detailPlanID: String?

    @Published var guide: RouteGuide? {
        // 목적지 없는 안전운행 모드의 단속 안내(KakaoSafetyService)가 실제 경로선 밖의
        // 진출 램프·옆길 카메라를 거를 수 있게, 안내 경로가 설정·갱신·해제(nil)될 때마다
        // 같은 경로선(routePoints)을 스레드 안전 스냅샷에 동기화한다.
        // 5Hz 거리 보간으로 거리 숫자만 바뀔 때는 무거운 경로선 재구성(setRoute)을 건너뛴다.
        didSet {
            let oldPoints = oldValue?.routePoints ?? []
            let newPoints = guide?.routePoints ?? []
            if !detailOnly && RoutePoint.fingerprint(oldPoints) != RoutePoint.fingerprint(newPoints) {
                ActiveRouteSafetyFilter.shared.setRoute(newPoints)
            }
        }
    }
    var onLog: ((String) -> Void)? {
        didSet { restService.onLog = onLog }
    }

    /// 경로상 휴게소·충전기 (HighwayRestService.swift)
    private let restService = HighwayRestService()
    /// 카카오내비 SDK(KNGuidance) 경로 안내 중인지(0.7.117).
    /// 이때 TBT·남은 거리·도착 시간은 REST 길찾기 값이 아니라 `KakaoSafetyService.sdkGuide`
    /// (내비 모드 KNNaviView와 같은 SDK 경로) 값을 쓴다.
    private var sdkActive = false
    /// KakaoSafetyService.sdkGuide 구독.
    private var sdkCancellable: AnyCancellable?

    private var lastFetch: Date = .distantPast
    private var fetchLat = 0.0, fetchLon = 0.0
    private var destinationKey = ""
    private var requestedKey = ""
    /// 길찾기 요청 세대. 목적지가 바뀌거나 clear되면 올라가서,
    /// 늦게 도착한 옛 목적지 응답이 새 안내를 덮지 못하게 한다.
    private var fetchGeneration = 0

    private var polyline = RoutePolyline()
    private var projectedPosition: (lat: Double, lon: Double, alongM: Double, offsetM: Double)?
    private func projectPosition(lat: Double, lon: Double) -> (alongM: Double, offsetM: Double) {
        if let cached = projectedPosition, cached.lat == lat, cached.lon == lon {
            return (cached.alongM, cached.offsetM)
        }
        let p = polyline.project(lat: lat, lon: lon)
        projectedPosition = (lat, lon, p.alongM, p.offsetM)
        return p
    }
    private var steps: [RoutePlannedStep] = []
    private var legEndsM: [Double] = []
    private var restSeeds: [RestAreaSeed] = []
    private var restNote = ""
    private var destinationName = ""
    /// 길찾기를 받은 시점의 경로상 위치·남은 거리·소요시간. 이동분을 빼서 지금 값을 만든다.
    private var baseAlongM = 0.0
    private var baseRemainingM = 0.0
    private var baseDurationSec = 0.0
    private var lastPosition: (lat: Double, lon: Double)?
    /// 마지막으로 화면에 내보낸 값의 지문. 매 표본마다 다시 그리는 것을 막는다.
    private var publishedKey = ""
    /// 휴게소·충전기 정보가 갱신될 때마다 올라가는 번호.
    private var restVersion = 0
    /// TBT 거리 0.2초(5Hz) 표시 보간 상태(0.7.109).
    private var guideTicker: Timer?
    private var guideTickAt = Date()
    /// 마지막으로 실제 위치 기준으로 안내 거리를 맞춘 좌표. 같은 좌표가 반복될 때는 재동기화하지 않는다.
    private var lastResyncPosition: (lat: Double, lon: Double)?
    /// 카카오 길찾기 origin의 초기 진행 방향(angle) 인자용 최근 주행 방향(0=북, 시계방향).
    /// 유효한 course(>=0)가 있으면 그것을 쓰고, 없으면 최근 10m 이상 이동한 두 점의 방위로 보완한다.
    private var lastCourse: Double?
    private var lastCourseAt: Date?
    private var courseAnchor: (lat: Double, lon: Double)?
    /// 경로선에서 이 거리(m) 이상 벗어나면 300m/30초 주기를 기다리지 않고 재탐색한다.
    private static let offRouteDistanceM: Double = 45
    /// 경로 이탈 재탐색은 직전 길찾기 요청 뒤 최소 이 시간(초)이 지나야 다시 보낸다.
    private static let offRouteCooldown: TimeInterval = 6
    /// 이 시간(초) 안에 갱신된 주행 방향만 origin angle로 보낸다.
    private static let courseFreshSeconds: TimeInterval = 15

    init(detailOnly: Bool = false) {
        self.detailOnly = detailOnly
        restService.onUpdate = { [weak self] seeds, note in
            guard let self else { return }
            self.restSeeds = seeds
            self.restNote = note
            self.restVersion += 1
            if let position = self.lastPosition, !self.detailOnly || self.detailVisible || self.guide == nil {
                self.publish(lat: position.lat, lon: position.lon)
            }
        }
        // 카카오내비 SDK 경로 안내 값이 바뀌면(0.7.117) 바로 TBT·남은 거리·도착 시간에 반영한다.
        if !detailOnly {
            sdkCancellable = KakaoSafetyService.shared.$sdkGuide
                .receive(on: DispatchQueue.main)
                .sink { [weak self] sdk in
                    Task { @MainActor in self?.applySdkGuide(sdk) }
                }
        }
    }

    /// 카카오내비 SDK(KNGuidance) 경로 안내 값 반영(0.7.117).
    /// - SDK 경로 안내 중(sdk != nil): TBT·남은 거리·도착 시간·주요 회전 목록을 SDK 값으로 덮어쓴다.
    /// - SDK 안내가 끝남(nil: 도착·안전운행 복귀·여정 생성 실패): REST 폴백 값으로 되돌아간다.
    private func applySdkGuide(_ sdk: SdkRouteGuide?) {
        guard let sdk else {
            guard sdkActive else { return }
            sdkActive = false
            if var current = guide {
                current.tollGates = []
                current.nextTollGate = nil
                current.expectedTollWon = nil
                guide = current
            }
            // SDK 경로 안내가 끝났다(안전운행 복귀·도착·여정 생성 실패). REST 폴백 값이 있으면 다시 보여 준다.
            if let position = lastPosition, !polyline.isEmpty {
                publish(lat: position.lat, lon: position.lon)
            }
            return
        }
        sdkActive = true
        if let current = guide {
            guide = current.applying(sdk: sdk)
        } else if let position = lastPosition, !polyline.isEmpty {
            // REST 응답이 오기 전에 SDK 경로가 먼저 준비된 경우: publish가 SDK 값을 합쳐 만든다.
            publish(lat: position.lat, lon: position.lon)
        } else {
            // REST 경로선조차 없을 때: SDK 값만으로 카드를 채운다.
            guide = RouteGuide(
                destinationName: sdk.destinationName.isEmpty ? destinationName : sdk.destinationName,
                nextGuidance: sdk.nextGuidance,
                nextDistanceM: sdk.nextDistanceM,
                remainingM: sdk.remainingM,
                durationSec: sdk.remainingSec,
                nextName: sdk.nextName,
                secondGuidance: sdk.secondGuidance,
                secondDistanceM: sdk.secondDistanceM,
                upcomingSteps: sdk.upcomingSteps,
                nextSymbol: sdk.nextSymbol,
                secondSymbol: sdk.secondSymbol,
                tollGates: sdk.tollGates, nextTollGate: sdk.nextTollGate,
                expectedTollWon: sdk.expectedTollWon)
        }
    }

    func update(lat: Double, lon: Double, destinationName: String,
                destLat: Double, destLon: Double, apiKey: String, dataGoKrKey: String = "",
                exDataKey: String = "", course: Double? = nil,
                sessionKey: String? = nil, suppressStartGuide: Bool = false,
                detailPlan: AppModel.AutoSwitchDetailPlan? = nil,
                naver: NaverMapsCredentials? = nil) {
        guard !detailOnly || detailPlan != nil else { return }
        // 경로 상세는 선택한 제공자 키만 있으면 된다(네이버 선택 시 카카오 키 불필요, 0.8.30).
        let detailProvider = detailPlan?.provider
        let hasKakao = !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasNaver = naver?.ready == true
        let hasPreferred = detailProvider == .naver ? hasNaver : hasKakao
        let hasDetailKey = hasPreferred || (detailPlan?.allowProviderFallback == true && (hasKakao || hasNaver))
        guard detailOnly ? hasDetailKey : !apiKey.isEmpty else {
            if detailOnly {
                if detailPlanID != detailPlan?.id || guide != nil || detailFetchInFlight { clear() }
                detailPlanID = detailPlan?.id
                let message = detailProvider == .naver ? "네이버 API 키가 필요해요" : "카카오 REST API 키가 필요해요"
                if detailState != message { detailState = message }
            }
            return
        }
        // 카카오 단속 안내(KNSDK)도 같은 목적지로 경로 주행(KNTrip) 모드를 쓰게 맞춘다.
        // 목적지가 바뀌면 새 KNTrip으로 전환하고, 도착·취소는 clear()에서 안전운행 모드로 돌린다.
        // sessionKey(자동 전환은 전송 그룹 ID, 그 밖에는 전송 그룹#정차지 단계)는 안내 시작 멘트 중복 재생 방지에 쓴다(0.7.147·0.7.155).
        // suppressStartGuide(자동 전환 다음 정차지)면 시작 멘트를 무조건 생략한다(0.8.4).
        if !detailOnly {
            KakaoSafetyService.shared.setTripDestination(name: destinationName,
                                                         latitude: destLat, longitude: destLon,
                                                         sessionKey: sessionKey,
                                                         suppressStartGuide: suppressStartGuide)
        }
        lastPosition = (lat, lon)
        // 카카오 길찾기 origin 형식 3(`${x},${y},angle=deg`, 0=북·시계방향, 0~360 정수)에 쓸
        // 주행 방향. 유효한 course(>=0)가 있으면 쓰고, 없으면 최근 10m 이상 이동한 방향으로 보완한다.
        var derivedCourse: Double?
        if let anchor = courseAnchor {
            if GeoMath.distanceM(lat1: anchor.lat, lon1: anchor.lon, lat2: lat, lon2: lon) >= 10 {
                derivedCourse = GeoMath.bearing(lat1: anchor.lat, lon1: anchor.lon, lat2: lat, lon2: lon)
                courseAnchor = (lat, lon)
            }
        } else {
            courseAnchor = (lat, lon)
        }
        if let course, course.isFinite, course >= 0, course <= 360 {
            lastCourse = course.truncatingRemainder(dividingBy: 360)
            lastCourseAt = Date()
        } else if let derivedCourse {
            lastCourse = derivedCourse
            lastCourseAt = Date()
        }
        let key = detailPlan?.id ?? "\(destLat),\(destLon)"
        let moved = GeoMath.distanceM(lat1: fetchLat, lon1: fetchLon, lat2: lat, lon2: lon)
        // 실제 위치(폰 GPS·차량 위치)가 새로 들어왔는지. 0.2초 BLE 샘플이 같은 폰 GPS 좌표를
        // 다시 넘길 때는 보간 기준을 되돌리지 않고, 위치가 바뀐 경우에만 실제 경로 거리로 재동기화한다.
        var positionResync = lastResyncPosition.map {
            GeoMath.distanceM(lat1: $0.lat, lon1: $0.lon, lat2: lat, lon2: lon) >= 1.0
        } ?? true
        // 목적지가 바뀌면 옛 안내(경유지 등)를 즉시 지운다. 새 길찾기 응답이
        // 오기 전까지 publish가 옛 polyline으로 옛 목적지를 다시 띄우던 문제 방지.
        if key != destinationKey {
            fetchGeneration += 1
            detailFetchInFlight = false
            normalFetchInFlight = false
            detailFetchTask?.cancel()
            detailFetchTask = nil
            if detailOnly {
                detailPlanID = detailPlan?.id
                detailRemainingM = nil
                lastHiddenProjectionAt = .distantPast
                detailRestSnapshot = nil
                detailRestNeedsLoad = false
                detailState = "최종 목적지까지 경로 조회 중…"
            }
            guide = nil
            publishedKey = ""
            polyline = RoutePolyline()
            projectedPosition = nil
            steps = []
            legEndsM = []
            restSeeds = []
            restNote = ""
            self.destinationName = destinationName
            restService.clear()
            // 새 목적지의 첫 안내는 현재 위치에서 기준을 새로 잡는다.
            lastResyncPosition = (lat, lon)
            positionResync = true
        } else if positionResync {
            lastResyncPosition = (lat, lon)
        }
        // 네트워크 호출만 제한하고, 남은 거리 계산은 매 표본마다 새로 한다.
        // 300m 이동·30초 경과 외에, 현재 경로선에서 45m 이상 벗어났으면(직전 길찾기 후
        // 쿨다운 6초 경과 시) 0.7.111부터 그 즉시 재탐색한다.
        let now = Date()
        let sinceFetch = now.timeIntervalSince(lastFetch)
        var offRouteReroute = false
        var offRouteOffsetM = 0.0
        var detailOffset: Double?
        var detailProjection: (alongM: Double, offsetM: Double)?
        // Hidden distance/off-route projection runs at most every 5 seconds
        // so a long path does not compete with the BLE/UI loop.
        let detailProjectionDue = detailVisible || now.timeIntervalSince(lastHiddenProjectionAt) >= 5
        let checkDeviation = detailOnly
            ? (detailProjectionDue && RouteDetailSupport.shouldCheckDeviation(elapsed: sinceFetch, visible: detailVisible))
            : sinceFetch >= Self.offRouteCooldown
        if key == destinationKey, !polyline.isEmpty, !sdkActive, checkDeviation {
            let projection = projectPosition(lat: lat, lon: lon)
            let offset = projection.offsetM
            if detailOnly { detailOffset = offset; detailProjection = projection }
            if offset >= Self.offRouteDistanceM {
                offRouteReroute = true
                offRouteOffsetM = offset
            }
        }
        let shouldFetch = detailOnly
            ? RouteDetailSupport.shouldRefresh(keyChanged: key != destinationKey, inFlight: detailFetchInFlight,
                hasRoute: !polyline.isEmpty, elapsed: sinceFetch, movedM: moved,
                offsetM: detailOffset, visible: detailVisible)
            : (key != destinationKey || (!normalFetchInFlight && (sinceFetch > 30 || (moved > 300 && sinceFetch >= 15) || offRouteReroute)))
        if shouldFetch {
            if offRouteReroute, moved <= 300, sinceFetch <= 30 {
                onLog?("진단: 경로선 이탈 \(Int(offRouteOffsetM))m · \(String(format: "%.1f", sinceFetch))초 만에 재탐색")
            }
            let angle: Int? = lastCourse.flatMap { value -> Int? in
                guard let at = lastCourseAt,
                      now.timeIntervalSince(at) <= Self.courseFreshSeconds else { return nil }
                return min(360, max(0, Int(value.rounded())))
            }
            if detailOnly, guide != nil, detailOffset.map({ $0 >= (detailVisible ? 75 : 100) }) == true {
                detailState = "경로 이탈 · 갱신 중"
            }
            destinationKey = key
            lastFetch = now
            fetchLat = lat
            fetchLon = lon
            fetchRoute(lat: lat, lon: lon, destinationName: destinationName, destLat: destLat,
                       destLon: destLon, apiKey: apiKey, dataGoKrKey: dataGoKrKey,
                       exDataKey: exDataKey, originAngle: angle, key: key, detailPlan: detailPlan,
                       naver: naver)
        }
        if !detailOnly || detailVisible || guide == nil {
            publish(lat: lat, lon: lon, resync: positionResync)
        } else if detailProjectionDue, !polyline.isEmpty {
            // No full timeline reconstruction while hidden. Keep only distance current.
            let projected = detailProjection ?? projectPosition(lat: lat, lon: lon)
            lastHiddenProjectionAt = now
            detailRemainingM = max(0, baseRemainingM - max(0, projected.alongM - baseAlongM))
        }
    }

    /// TBT for the actual selected full remaining route, not a separate SDK
    /// destination-only route that can turn back to reach a synthetic pin.
    /// Use the existing cached provider response; no new route requests.
    func selectedDrivingGuide(plan: AppModel.AutoSwitchDetailPlan, location: CLLocation?) -> RouteGuide? {
        guard detailOnly, detailPlanID == plan.id, detailState.isEmpty,
              !polyline.isEmpty, let location,
              location.horizontalAccuracy > 0, location.horizontalAccuracy <= 25,
              Date().timeIntervalSince(location.timestamp) >= -0.5,
              Date().timeIntervalSince(location.timestamp) <= 5,
              legEndsM.count == plan.waypoints.count + 1,
              let firstEnd = legEndsM.first, firstEnd > 0 else { return nil }
        let position = projectPosition(lat: location.coordinate.latitude, lon: location.coordinate.longitude)
        guard position.offsetM + location.horizontalAccuracy <= 45,
              position.alongM <= firstEnd + 25 else { return nil }
        let upcoming = Array(steps.enumerated().lazy.filter {
            $0.element.alongM - position.alongM > 15 && Self.isMeaningful($0.element)
        }.prefix(2).map { index, step in
            RouteStep(id: index + 1, name: step.name, guidance: step.guidance,
                      guideType: step.guideType, distanceM: step.alongM - position.alongM,
                      latitude: step.latitude, longitude: step.longitude, symbol: step.symbol)
        })
        let next = upcoming.first, second = upcoming.dropFirst().first
        let remaining = max(0, baseRemainingM - max(0, position.alongM - baseAlongM))
        let duration = baseRemainingM > 1 ? baseDurationSec * (remaining / baseRemainingM) : 0
        return RouteGuide(destinationName: destinationName,
            nextGuidance: Self.text(of: next, fallback: "선택 경로 계속 진행"),
            nextGuideType: next?.guideType, secondGuideType: second?.guideType,
            nextDistanceM: next?.distanceM ?? remaining,
            remainingM: remaining, durationSec: duration, nextName: next?.name ?? "",
            secondGuidance: Self.text(of: second, fallback: ""),
            secondDistanceM: next.map { max(0, (second?.distanceM ?? 0) - $0.distanceM) } ?? 0,
            upcomingSteps: Array(upcoming), nextSymbol: next?.symbol, secondSymbol: second?.symbol)
    }

    func revalidatedRestInsertionIndex(facilityID: String, plan: AppModel.AutoSwitchDetailPlan, place: DestinationPlace) -> Int? {
        guard let rest = guide?.restAreas.first(where: { $0.id == facilityID }),
              GeoMath.distanceM(lat1: rest.latitude, lon1: rest.longitude, lat2: place.latitude, lon2: place.longitude) <= 25 else { return nil }
        return restInsertionIndex(rest, plan: plan)
    }

    /// A rest card is insertable only into its exact live full-route snapshot.
    /// Measure by ordered provider legs, not latitude/longitude sorting. Reject
    /// ambiguous crossings, parallel legs and stale cards rather than guessing.
    func restInsertionIndex(_ rest: RouteRestArea, plan: AppModel.AutoSwitchDetailPlan) -> Int? {
        guard detailOnly, detailPlanID == plan.id, detailState.isEmpty, rest.hasVerifiedEntry, !detailFetchInFlight,
              !detailRestNeedsLoad, !restNote.contains("찾는 중"),
              !polyline.isEmpty, legEndsM.count == plan.waypoints.count + 1,
              let position = lastPosition, let card = guide?.restAreas.first(where: { $0.id == rest.id }),
              card.latitude == rest.latitude, card.longitude == rest.longitude else { return nil }
        let current = polyline.project(lat: position.lat, lon: position.lon)
        guard current.offsetM < 100, let firstEnd = legEndsM.first,
              current.alongM <= firstEnd + 30 else { return nil }
        var offsets: [(leg: Int, offsetM: Double, alongM: Double)] = []
        var start = 0.0
        for (index, end) in legEndsM.enumerated() {
            guard end.isFinite, end > start else { return nil }
            let p = polyline.project(lat: rest.latitude, lon: rest.longitude, within: start...end)
            offsets.append((leg: index, offsetM: p.offsetM, alongM: p.alongM))
            start = end
        }
        return RouteDetailSupport.insertionLeg(candidateOffsets: offsets, currentAlongM: current.alongM, legEndsM: legEndsM)
    }

    /// Visibility controls only rest/charger enrichment and painting, never the
    /// route cache or its in-flight request. Closing/reopening has no API cost.
    func setDetailVisible(_ visible: Bool, apiKey: String, dataGoKrKey: String, exDataKey: String) {
        guard detailOnly else { return }
        let changed = visible != detailVisible
        detailVisible = visible
        guard visible else { return }
        if changed {
            if let position = lastPosition { publish(lat: position.lat, lon: position.lon) }
            loadDetailRestIfNeeded(apiKey: apiKey, dataGoKrKey: dataGoKrKey, exDataKey: exDataKey)
            restService.refreshStatusesIfNeeded(dataGoKrKey: dataGoKrKey)
        }
    }

    private func loadDetailRestIfNeeded(apiKey: String, dataGoKrKey: String, exDataKey: String) {
        guard detailOnly, detailVisible, detailRestNeedsLoad,
              let parsed = detailRestSnapshot, let key = detailPlanID else { return }
        detailRestNeedsLoad = false
        restService.load(routeKey: key, polyline: parsed.polyline, roadSegments: parsed.roadSegments,
                         guideRestPoints: parsed.restPoints, kakaoKey: apiKey,
                         dataGoKrKey: dataGoKrKey, exDataKey: exDataKey)
    }

    /// 경로 상세를 펼칠 때 휴게소 충전 상태를 새로 받아 온다 (1분에 한 번).
    func refreshRestStatus(dataGoKrKey: String) {
        restService.refreshStatusesIfNeeded(dataGoKrKey: dataGoKrKey)
    }

    func clear() {
        fetchGeneration += 1
        detailFetchInFlight = false
        normalFetchInFlight = false
        detailFetchTask?.cancel()
        detailFetchTask = nil
        detailPlanID = nil
        detailRemainingM = nil
        lastHiddenProjectionAt = .distantPast
        detailRestSnapshot = nil
        detailRestNeedsLoad = false
        if detailOnly { detailState = "최종 목적지까지 경로 조회 중…" }
        sdkActive = false
        guide = nil
        stopGuideTicker()
        lastResyncPosition = nil
        lastCourse = nil
        lastCourseAt = nil
        courseAnchor = nil
        publishedKey = ""
        restVersion += 1
        destinationKey = ""
        requestedKey = ""
        polyline = RoutePolyline()
        projectedPosition = nil
        steps = []
        legEndsM = []
        restSeeds = []
        restNote = ""
        lastPosition = nil
        restService.clear()
        // 목적지 안내가 끝났으니 카카오 단속 안내도 안전운행 모드로 복귀한다.
        if !detailOnly { KakaoSafetyService.shared.clearTripDestination() }
    }

    // MARK: 경로 받기

    private func fetchRoute(lat: Double, lon: Double, destinationName: String, destLat: Double,
                            destLon: Double, apiKey: String, dataGoKrKey: String,
                            exDataKey: String, originAngle: Int?, key: String,
                            detailPlan: AppModel.AutoSwitchDetailPlan?,
                            naver: NaverMapsCredentials? = nil) {
        requestedKey = key
        fetchGeneration += 1
        let generation = fetchGeneration
        if detailOnly { detailFetchInFlight = true } else { normalFetchInFlight = true }
        let task = Task {
            let parsed: ParsedRoute?
            var actualProvider: RouteEngine?
            if let detailPlan, detailOnly {
                var candidate: ParsedRoute?
                let providers = RouteProviderPolicy.candidates(preferred: detailPlan.provider,
                    alternate: detailPlan.provider == .naver ? .kakao : .naver,
                    allowFallback: detailPlan.allowProviderFallback) {
                        $0 == .naver ? (naver?.ready == true) : !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    }
                for provider in providers {
                    guard !Task.isCancelled else { return }
                    candidate = await Self.requestFullDetail(lat: lat, lon: lon,
                        stops: detailPlan.waypoints + [detailPlan.destination],
                        apiKey: apiKey, priority: detailPlan.priority, originAngle: originAngle,
                        provider: provider, naver: naver)
                    if candidate != nil { actualProvider = provider; break }
                }
                parsed = candidate
            } else {
                parsed = await Self.requestRoute(lat: lat, lon: lon, destLat: destLat,
                    destLon: destLon, apiKey: apiKey, originAngle: originAngle)
            }
            guard !Task.isCancelled, self.requestedKey == key, self.fetchGeneration == generation else { return }
            normalFetchInFlight = false
            detailFetchTask = nil
            if detailOnly {
                detailFetchInFlight = false
                detailState = parsed == nil
                    ? (guide == nil ? "최종 목적지 경로를 불러오지 못했어요 · 다시 조회할게요"
                       : "경로 갱신 실패 · 마지막 조회 정보")
                    : ""
                if let detailPlan {
                    if let parsed {
                        onLog?("진단: 최종 경로 상세 · 남은 경유지 \(detailPlan.waypoints.count)개 · 안내 지점 \(parsed.steps.count)개 · \(Int(parsed.remainingM))m")
                    } else {
                        onLog?("진단: 최종 경로 상세 조회 실패 · 남은 경유지 \(detailPlan.waypoints.count)개")
                    }
                }
            }
            guard let parsed else { return }
            self.polyline = parsed.polyline
            self.projectedPosition = nil
            self.steps = parsed.steps
            self.legEndsM = parsed.legEndsM
            self.destinationName = destinationName
            self.baseAlongM = parsed.polyline.project(lat: lat, lon: lon).alongM
            self.baseRemainingM = parsed.remainingM
            self.baseDurationSec = parsed.durationSec
            // 주행 중 재탐색으로 경로선이 현위치 기준으로 바뀌면(0.7.130) 예전 경로선에서 계산한
            // 휴게소 alongM은 새 경로선 기준과 어긋나 거리가 뻥튀기된다. 남은 휴게소를 새 경로선에
            // 즉시 재투영하고(700m 넘게 벗어난 휴게소는 제외) alongM 순으로 다시 정렬한다.
            if !self.restSeeds.isEmpty {
                self.restSeeds = self.restSeeds.compactMap { seed in
                    let projection = parsed.polyline.project(lat: seed.latitude, lon: seed.longitude)
                    guard projection.offsetM < 700 else { return nil }
                    var updated = seed
                    updated.alongM = projection.alongM
                    return updated
                }.sorted { $0.alongM < $1.alongM }
                self.restVersion += 1
            }
            if self.detailOnly, let position = self.lastPosition {
                self.publish(lat: position.lat, lon: position.lon)
            } else {
                self.publish(lat: lat, lon: lon)
            }
            if self.detailOnly {
                self.detailRestSnapshot = parsed
                self.detailRestNeedsLoad = true
                if let actualProvider {
                    self.onDetailResult?(key, actualProvider, parsed.durationSec, parsed.remainingM, parsed.afterFirstStop)
                }
                self.loadDetailRestIfNeeded(apiKey: apiKey, dataGoKrKey: dataGoKrKey, exDataKey: exDataKey)
            } else if RouteGuideService.finalDetail.detailPlanID == nil {
                // The full-route service owns rest enrichment during an automatic journey.
                // Keep current-leg TBT and safety geometry independent, without duplicate station queries.
                self.restService.load(routeKey: key, polyline: parsed.polyline,
                                      roadSegments: parsed.roadSegments,
                                      guideRestPoints: parsed.restPoints, kakaoKey: apiKey,
                                      dataGoKrKey: dataGoKrKey, exDataKey: exDataKey)
            }
        }
        detailFetchTask = task
    }

    nonisolated private static func requestRoute(lat: Double, lon: Double, destLat: Double, destLon: Double,
                                                 apiKey: String, originAngle: Int? = nil,
                                                 waypoints: [DestinationPlace] = [],
                                                 priority: String = "RECOMMEND",
                                                 provider: RouteEngine = .kakao,
                                                 naver: NaverMapsCredentials? = nil) async -> ParsedRoute? {
        if provider == .naver {
            return await requestNaverRoute(lat: lat, lon: lon, destLat: destLat, destLon: destLon,
                                           waypoints: waypoints, priority: priority, naver: naver)
        }
        let options = RouteDetailSupport.requestOptions(priority: priority)
        var request: URLRequest
        if waypoints.count > 5 {
            guard waypoints.count <= 30,
                  let url = URL(string: "https://apis-navi.kakaomobility.com/v1/waypoints/directions") else { return nil }
            var body: [String: Any] = [
                "origin": ["x": lon, "y": lat],
                "destination": ["x": destLon, "y": destLat],
                "waypoints": waypoints.map { ["name": $0.name, "x": $0.longitude, "y": $0.latitude] },
                "priority": options.priority, "summary": false
            ]
            if let avoid = options.avoid { body["avoid"] = [avoid] }
            guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
            request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = payload
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else {
            var components = URLComponents(string: "https://apis-navi.kakaomobility.com/v1/directions")!
            // GET origin supports vehicle heading.
            var originValue = "\(lon),\(lat)"
            if let originAngle { originValue += ",angle=\(originAngle)" }
            var items = [
                URLQueryItem(name: "origin", value: originValue),
                URLQueryItem(name: "destination", value: "\(destLon),\(destLat)"),
                URLQueryItem(name: "priority", value: options.priority),
                URLQueryItem(name: "summary", value: "false")
            ]
            if !waypoints.isEmpty {
                items.append(URLQueryItem(name: "waypoints",
                    value: waypoints.map { "\($0.longitude),\($0.latitude)" }.joined(separator: "|")))
            }
            if let avoid = options.avoid { items.append(URLQueryItem(name: "avoid", value: avoid)) }
            components.queryItems = items
            guard let url = components.url else { return nil }
            request = URLRequest(url: url)
        }
        request.setValue("KakaoAK \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let routes = json["routes"] as? [[String: Any]],
              let route = routes.first,
              (route["result_code"] as? Int) == 0,
              let summary = route["summary"] as? [String: Any],
              let sections = route["sections"] as? [[String: Any]],
              sections.count >= waypoints.count + 1 else { return nil }

        var polyline = RoutePolyline()
        var steps: [RoutePlannedStep] = []
        var restPoints: [RouteRestPoint] = []
        var roadSegments: [RouteRoadSegment] = []
        var runningAlongM = 0.0
        var sectionEnds: [Double] = []
        var lastPoint: RoutePoint?

        for section in sections {
            if let roads = section["roads"] as? [[String: Any]] {
                for road in roads {
                    guard let vertexes = road["vertexes"] as? [Any] else { continue }
                    let segmentStart = runningAlongM
                    var index = 0
                    while index + 1 < vertexes.count {
                        if let x = (vertexes[index] as? NSNumber)?.doubleValue,
                           let y = (vertexes[index + 1] as? NSNumber)?.doubleValue {
                            let point = RoutePoint(lat: y, lon: x)
                            if let previous = lastPoint {
                                let step = GeoMath.distanceM(lat1: previous.lat, lon1: previous.lon,
                                                             lat2: point.lat, lon2: point.lon)
                                if step >= 1.0 {
                                    runningAlongM += step
                                    lastPoint = point
                                }
                            } else {
                                lastPoint = point
                            }
                            polyline.append(point)
                        }
                        index += 2
                    }
                    roadSegments.append(RouteRoadSegment(
                        name: road["name"] as? String ?? "",
                        startAlongM: segmentStart, endAlongM: runningAlongM))
                }
            }
            sectionEnds.append(runningAlongM)
            guard let guides = section["guides"] as? [[String: Any]] else { continue }
            for guide in guides {
                let guidance = guide["guidance"] as? String ?? ""
                let name = guide["name"] as? String ?? ""
                guard let gx = (guide["x"] as? NSNumber)?.doubleValue,
                      let gy = (guide["y"] as? NSNumber)?.doubleValue else { continue }
                if (name.contains("휴게소") || name.contains("졸음쉼터"))
                    && !["방면", "출구", "진출", "지나서", "교차로"].contains(where: { name.contains($0) }) {
                    restPoints.append(RouteRestPoint(name: name,
                                                     latitude: gy, longitude: gx))
                }
                let guideType = (guide["type"] as? NSNumber)?.intValue
                steps.append(RoutePlannedStep(name: name, guidance: guidance, guideType: guideType,
                                              latitude: gy, longitude: gx))
            }
        }
        polyline.rebuild()
        guard !polyline.isEmpty else { return nil }

        var resolved: [RoutePlannedStep] = []
        for step in steps {
            var step = step
            step.alongM = polyline.project(lat: step.latitude, lon: step.longitude).alongM
            resolved.append(step)
        }
        let remaining = (summary["distance"] as? NSNumber)?.doubleValue ?? polyline.totalM
        let duration = (summary["duration"] as? NSNumber)?.doubleValue ?? 0
        guard remaining.isFinite, remaining >= 0, duration.isFinite, duration >= 0 else { return nil }
        let sectionMetrics = sections.compactMap { section -> FinalETASupport.Amount? in
            guard let seconds = (section["duration"] as? NSNumber)?.doubleValue,
                  let meters = (section["distance"] as? NSNumber)?.doubleValue else { return nil }
            return FinalETASupport.Amount(seconds: seconds, meters: meters)
        }
        let tail = sectionMetrics.count == sections.count
            ? FinalETASupport.tail(sections: sectionMetrics, expectedCount: waypoints.count + 1,
                total: .init(seconds: duration, meters: remaining)) : nil
        return ParsedRoute(polyline: polyline, steps: resolved, restPoints: restPoints,
                           roadSegments: roadSegments,
                           legEndsM: sectionEnds.count == waypoints.count + 1 ? sectionEnds : [],
                           afterFirstStop: tail, remainingM: remaining, durationSec: duration)
    }

    /// 네이버 경로 상세(0.8.30). ETA와 같은 제공자로 조회해 두 화면 경로가 어긋나지 않게 한다.
    nonisolated private static func requestNaverRoute(lat: Double, lon: Double, destLat: Double, destLon: Double,
                                                      waypoints: [DestinationPlace], priority: String,
                                                      naver: NaverMapsCredentials?) async -> ParsedRoute? {
        guard let naver, naver.ready else { return nil }
        let options = RouteDetailSupport.requestOptions(priority: priority)
        let final = DestinationPlace(name: "", roadAddress: "", lotAddress: "",
                                     latitude: destLat, longitude: destLon)
        guard let route = try? await NaverMapsService.direction(
            originLat: lat, originLon: lon, waypoints: waypoints, final: final,
            credentials: naver, priority: options.priority, avoid: options.avoid),
              route.path.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) else { return nil }
        var polyline = RoutePolyline()
        var alongByIndex: [Double] = []
        var running = 0.0
        var last: RoutePoint?
        for pair in route.path where pair.count == 2 {
            let point = RoutePoint(lat: pair[1], lon: pair[0])
            if let last {
                running += GeoMath.distanceM(lat1: last.lat, lon1: last.lon, lat2: point.lat, lon2: point.lon)
            }
            last = point
            polyline.append(point)
            alongByIndex.append(running)
        }
        polyline.rebuild()
        guard !polyline.isEmpty else { return nil }
        var startIndex = 0
        var orderedEnds: [Double] = []
        var ambiguousBoundary = false
        for stop in waypoints {
            guard let nearest = polyline.points.indices.dropFirst(startIndex).min(by: {
                let a = polyline.points[$0], b = polyline.points[$1]
                return pow(a.lat - stop.latitude, 2) + pow(a.lon - stop.longitude, 2)
                    < pow(b.lat - stop.latitude, 2) + pow(b.lon - stop.longitude, 2)
            }) else { return nil }
            let point = polyline.points[nearest]
            guard GeoMath.distanceM(lat1: point.lat, lon1: point.lon,
                                    lat2: stop.latitude, lon2: stop.longitude) < 250 else { return nil }
            let nearestM = polyline.cumulative[nearest]
            let nearestOffset = GeoMath.distanceM(lat1: point.lat, lon1: point.lon, lat2: stop.latitude, lon2: stop.longitude)
            if polyline.points.indices.dropFirst(startIndex).contains(where: { index in
                guard abs(polyline.cumulative[index] - nearestM) > 250 else { return false }
                let p = polyline.points[index]
                return GeoMath.distanceM(lat1: p.lat, lon1: p.lon, lat2: stop.latitude, lon2: stop.longitude) <= nearestOffset + 40
            }) { ambiguousBoundary = true }
            orderedEnds.append(nearestM)
            startIndex = nearest
        }
        orderedEnds.append(polyline.totalM)
        var steps: [RoutePlannedStep] = []
        var restPoints: [RouteRestPoint] = []
        for guide in route.guide ?? [] where alongByIndex.indices.contains(guide.pointIndex) && route.path.indices.contains(guide.pointIndex) && route.path[guide.pointIndex].count == 2 {
            let pair = route.path[guide.pointIndex]
            let maneuver = NaverGuideManeuver.resolve(guide.type)
            let instructions = guide.instructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // NAVER instructions are not authoritative entrance coordinates. Only exact
            // facility-name-like labels can supplement the directory; they remain unverified.
            if instructions.count <= 40,
               (instructions.hasSuffix("휴게소") || instructions.hasSuffix("졸음쉼터")),
               !["방면", "출구", "진출", "지나서", "진입", "교차로", "회전"].contains(where: { instructions.contains($0) }) {
                restPoints.append(RouteRestPoint(name: instructions, latitude: pair[1], longitude: pair[0]))
            }
            var step = RoutePlannedStep(name: "",
                                        guidance: instructions.isEmpty ? maneuver.fallbackText : instructions,
                                        guideType: nil, latitude: pair[1], longitude: pair[0])
            step.alongM = alongByIndex[guide.pointIndex]
            step.symbol = maneuver.symbol(uturn: TurnSymbol.uturn, roundabout: TurnSymbol.roundabout(hour:))
            step.includeInTimeline = maneuver.includeInTimeline
            steps.append(step)
        }
        var roadSegments: [RouteRoadSegment] = []
        for section in route.section ?? [] where alongByIndex.indices.contains(section.pointIndex) {
            let endIndex = min(alongByIndex.count - 1, section.pointIndex + max(0, section.pointCount - 1))
            roadSegments.append(RouteRoadSegment(name: section.name,
                startAlongM: alongByIndex[section.pointIndex], endAlongM: alongByIndex[endIndex]))
        }
        let total = FinalETASupport.Amount(seconds: route.summary.duration / 1000,
                                           meters: route.summary.distance)
        let rawGuides = route.guide ?? []
        let metricGuides = rawGuides.compactMap { guide -> (alongM: Double, amount: FinalETASupport.Amount)? in
            guard alongByIndex.indices.contains(guide.pointIndex),
                  let duration = guide.duration, let distance = guide.distance else { return nil }
            return (alongByIndex[guide.pointIndex], .init(seconds: duration / 1000, meters: distance))
        }
        let tail: FinalETASupport.Amount?
        if waypoints.isEmpty { tail = .zero }
        else if !ambiguousBoundary, metricGuides.count == rawGuides.count, let boundary = orderedEnds.first {
            tail = FinalETASupport.guideTail(guides: metricGuides, boundaryM: boundary,
                routeEndM: polyline.totalM, total: total)
        } else { tail = nil }
        return ParsedRoute(polyline: polyline, steps: steps, restPoints: restPoints,
                           roadSegments: roadSegments,
                           legEndsM: ambiguousBoundary ? [] : orderedEnds,
                           afterFirstStop: tail, remainingM: total.meters, durationSec: total.seconds)
    }

    /// Include all remaining stops in order, using the provider's multi-waypoint
    /// endpoint first. Chunk only beyond that provider's native maximum.
    nonisolated private static func requestFullDetail(lat: Double, lon: Double,
        stops: [DestinationPlace], apiKey: String, priority: String,
        originAngle: Int?, provider: RouteEngine = .kakao,
        naver: NaverMapsCredentials? = nil) async -> ParsedRoute? {
        guard !stops.isEmpty else { return nil }
        var origin = (lat: lat, lon: lon)
        var combined = RoutePolyline()
        var combinedSteps: [RoutePlannedStep] = []
        var combinedRest: [RouteRestPoint] = []
        var combinedRoads: [RouteRoadSegment] = []
        var combinedEnds: [Double] = []
        var validLegs = true
        var afterFirstStop: FinalETASupport.Amount?
        var remaining = 0.0
        var duration = 0.0
        var offset = 0.0
        let maxWaypoints = provider == .naver ? 15 : 30
        for (index, chunk) in RouteDetailSupport.chunks(stops, maxWaypoints: maxWaypoints).enumerated() {
            guard !Task.isCancelled, let end = chunk.last,
                  let leg = await requestRoute(lat: origin.lat, lon: origin.lon,
                    destLat: end.latitude, destLon: end.longitude, apiKey: apiKey,
                    originAngle: index == 0 ? originAngle : nil,
                    waypoints: Array(chunk.dropLast()), priority: priority,
                    provider: provider, naver: naver),
                  !Task.isCancelled else { return nil }
            if let previous = combined.points.last, let first = leg.polyline.points.first {
                let gap = GeoMath.distanceM(lat1: previous.lat, lon1: previous.lon,
                                            lat2: first.lat, lon2: first.lon)
                if gap >= 1 { offset += gap }
                if gap > 100 { validLegs = false }
            }
            for point in leg.polyline.points { combined.append(point) }
            for var step in leg.steps {
                step.alongM += offset
                combinedSteps.append(step)
            }
            combinedRest.append(contentsOf: leg.restPoints)
            for var road in leg.roadSegments {
                road.startAlongM += offset
                road.endAlongM += offset
                combinedRoads.append(road)
            }
            if leg.legEndsM.count == chunk.count {
                combinedEnds.append(contentsOf: leg.legEndsM.map { $0 + offset })
            } else { validLegs = false }
            offset += leg.polyline.totalM
            remaining += leg.remainingM
            duration += leg.durationSec
            if index == 0 { afterFirstStop = leg.afterFirstStop }
            else if let tail = afterFirstStop {
                afterFirstStop = tail.adding(.init(seconds: leg.durationSec, meters: leg.remainingM))
            }
            origin = (lat: end.latitude, lon: end.longitude)
        }
        combined.rebuild()
        guard !combined.isEmpty, remaining.isFinite, remaining >= 0,
              duration.isFinite, duration >= 0 else { return nil }
        return ParsedRoute(polyline: combined, steps: combinedSteps, restPoints: combinedRest,
            roadSegments: combinedRoads, legEndsM: validLegs ? combinedEnds : [],
            afterFirstStop: afterFirstStop, remainingM: remaining, durationSec: duration)
    }

    // MARK: 화면용 값 만들기

    private func publish(lat: Double, lon: Double, resync: Bool = true) {
        guard !polyline.isEmpty else { return }
        let alongM = projectPosition(lat: lat, lon: lon).alongM

        var upcoming: [RouteStep] = []
        var index = 0
        for step in steps {
            index += 1
            let remaining = step.alongM - alongM
            guard remaining > 15 else { continue }
            guard Self.isMeaningful(step) else { continue }
            upcoming.append(RouteStep(id: index, name: step.name, guidance: step.guidance,
                                      guideType: step.guideType,
                                      distanceM: remaining, latitude: step.latitude,
                                      longitude: step.longitude, symbol: step.symbol))
            if !detailOnly && upcoming.count >= 40 { break }
        }

        let consumed = max(0, alongM - baseAlongM)
        let remaining = max(0, baseRemainingM - consumed)
        if detailOnly { detailRemainingM = remaining }
        let duration = baseRemainingM > 1 ? baseDurationSec * (remaining / baseRemainingM) : 0

        var areas: [RouteRestArea] = []
        for seed in restSeeds {
            let distance = seed.alongM - alongM
            // 경로선 기준 남은 거리다(0.7.130). 지나간 휴게소(-400m 이하)와 목적지보다 먼
            // 지점(남은 거리 + 500m 초과)은 타임라인에 끼어들지 않게 막는다.
            guard distance > -400, distance <= remaining + 500 else { continue }
            areas.append(RouteRestArea(id: seed.id, name: seed.name, latitude: seed.latitude,
                                       longitude: seed.longitude, distanceM: max(0, distance),
                                       subtitle: seed.subtitle,
                                       chargers: seed.chargers, hasVerifiedEntry: seed.hasVerifiedEntry))
        }
        areas.sort { $0.distanceM < $1.distanceM }

        let next = upcoming.first
        let second = upcoming.dropFirst().first
        // 안내 문구·거리(10m 단위)·남은 거리(100m 단위)가 그대로면 다시 그리지 않는다.
        let key = [
            next.map { "\($0.name)|\($0.guidance)|\($0.guideType.map(String.init) ?? "-")|\($0.symbol ?? "-")|\(Int($0.distanceM / 10))" } ?? "-",
            second.map { "\($0.guidance)|\($0.guideType.map(String.init) ?? "-")|\($0.symbol ?? "-")|\(Int($0.distanceM / 10))" } ?? "-",
            "\(Int(remaining / 100))",
            "\(upcoming.count)",
            "\(polyline.points.count)",
            "\(restVersion)",
            restNote
        ].joined(separator: "#")
        // 실제 위치가 새로 갱신되면 10m/100m 칸이 그대로라도 실제 경로 거리로 기준을 맞춘다.
        guard key != publishedKey || guide == nil || resync else { return }
        publishedKey = key

        // 두 번째 TBT 거리는 SDK·내비 모드처럼 '첫 번째 회전 지점 → 두 번째 회전 지점' 구간 거리로 맞춘다(0.7.123).
        let secondDistance: Double
        if let next {
            secondDistance = max(0, (second?.distanceM ?? 0) - next.distanceM)
        } else {
            secondDistance = second?.distanceM ?? 0
        }
        var built = RouteGuide(
            destinationName: destinationName,
            nextGuidance: Self.text(of: next, fallback: "목적지까지 직진"),
            nextGuideType: next?.guideType,
            secondGuideType: second?.guideType,
            nextDistanceM: next?.distanceM ?? remaining,
            remainingM: remaining,
            durationSec: duration,
            nextName: next?.name ?? "",
            secondGuidance: Self.text(of: second, fallback: ""),
            secondDistanceM: secondDistance,
            upcomingSteps: upcoming,
            restAreas: detailOnly ? areas : Array(areas.prefix(30)),
            restInfoNote: restNote,
            routePoints: polyline.points,
            nextSymbol: next?.symbol,
            secondSymbol: second?.symbol)
        // 카카오내비 SDK 경로 안내 중이면 TBT·남은 거리·도착 시간·주요 회전 목록을 SDK 값으로 덮어쓴다.
        // REST 길찾기는 휴게소·충전기와 안전운행 경로선(routePoints)을 채우는 용도로만 쓰고,
        // SDK 경로가 시작된 뒤에는 REST 재탐색 결과가 화면 안내를 덮지 못한다(0.7.117).
        if sdkActive, let sdk = KakaoSafetyService.shared.sdkGuide {
            built = built.applying(sdk: sdk)
        }
        guide = built
        // 새 기준 거리로 다시 맞췄으니 5Hz 보간 시각도 지금부터 센다.
        guideTickAt = Date()
        if !detailOnly { startGuideTickerIfNeeded() }
    }

    // MARK: TBT 거리 0.2초(5Hz) 표시 보간

    /// 경로 안내가 떠 있는 동안 0.2초마다 TBT 거리를 줄이는 타이머를 시작한다.
    /// 0.7.144: 메인 런루프 타이머는 항상 메인 스레드에서 돌므로 매 틱 새 Task를 만들지 않고
    /// MainActor 작업을 바로 호출한다(5Hz Task 생성·컨텍스트 스위치 제거).
    private func startGuideTickerIfNeeded() {
        guard guideTicker == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.tickGuideDisplay() }
            } else {
                Task { @MainActor in self?.tickGuideDisplay() }
            }
        }
        // 허용 오차를 줘서 시스템이 웨이크업을 합칠 수 있게 한다(차감량은 실제 경과 시간으로 계산).
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        guideTicker = timer
    }

    private func stopGuideTicker() {
        guideTicker?.invalidate()
        guideTicker = nil
    }

    /// 최신 속도(테슬라 BLE 연결 시 차량 실시간 속도 우선, 미연결 시 폰 GPS 속도)로
    /// 0.2초 동안 이동한 거리만큼 다음 안내 거리·총 남은 거리를 줄인다.
    /// 주행 중(1km/h 초과)일 때만 줄이고 정차 중에는 그대로 둔다.
    private func tickGuideDisplay() {
        // SDK 경로 안내 중에는 KNSDK가 주는 실시간 거리를 그대로 보여 준다(0.7.117).
        guard !sdkActive else {
            stopGuideTicker()
            return
        }
        let now = Date()
        let dt = min(max(now.timeIntervalSince(guideTickAt), 0), 0.5)
        guideTickAt = now
        guard var current = guide else {
            stopGuideTicker()
            return
        }
        let speed = DriveLiveState.shared.interpolationSpeedKmh ?? 0
        guard speed > 1 else { return }
        let delta = dt * speed / 3.6
        guard delta > 0 else { return }
        current.nextDistanceM = max(0, current.nextDistanceM - delta)
        current.remainingM = max(0, current.remainingM - delta)
        guide = current
    }

    private static func text(of step: RouteStep?, fallback: String) -> String {
        guard let step else { return fallback }
        let guidance = step.guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        if !guidance.isEmpty { return guidance }
        let name = step.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? fallback : name
    }

    /// 안내 목록에 올릴 만한 지점인지. 출발·도착과 '직진'뿐인 지점은 뺀다.
    private static func isMeaningful(_ step: RoutePlannedStep) -> Bool {
        if let included = step.includeInTimeline { return included }
        let name = step.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let guidance = step.guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty && guidance.isEmpty { return false }
        if guidance.contains("목적지") || guidance.contains("도착") { return false }
        if name.contains("출발") { return false }
        if name.isEmpty {
            let turnWords = ["좌회전", "우회전", "유턴", "진출", "분기", "교차로", "나들목",
                             "IC", "JC", "방면", "출구", "고속도로", "휴게소", "로터리"]
            if !turnWords.contains(where: { guidance.contains($0) }) { return false }
        }
        return true
    }

}
