import Foundation

/// NAVER Directions 5 and 15 use a distinct code table. Never pass these
/// numeric types to Kakao REST or Kakao Navigation SDK symbol selection.
/// Sources: https://api.ncloud-docs.com/docs/application-maps-directions5
///          https://api.ncloud-docs.com/docs/application-maps-directions15
enum NaverGuideManeuver: Equatable {
    case straight, forwardRoad, leftTurn, rightTurn, leftBranch, rightBranch
    case uTurn, roundabout(Int), merge, rest, ferry, waypoint, arrival, toll, unknown

    static func resolve(_ type: Int?) -> Self {
        guard let type else { return .unknown }
        switch type {
        case 1: return .straight
        case 2, 8, 11, 12: return .leftTurn
        case 3, 15, 16: return .rightTurn
        case 4, 13, 41, 57, 58, 59, 60, 62, 63, 64, 65, 76, 79:
            return .leftBranch
        case 5, 14, 42, 66, 67, 68, 69, 71, 72, 73, 74, 77, 80:
            return .rightBranch
        case 6: return .uTurn
        case 21, 28, 91, 98: return .roundabout(12)
        case 22, 34, 92, 104: return .roundabout(6)
        case 23...27: return .roundabout(type - 16)
        case 29...33: return .roundabout(type - 28)
        case 93...97: return .roundabout(type - 86)
        case 99...103: return .roundabout(type - 98)
        case 47: return .rest
        case 48, 49: return .ferry
        case 50...56, 75, 78: return .forwardRoad
        case 81, 82: return .merge
        case 87: return .waypoint
        case 88: return .arrival
        case 121...123: return .toll
        default: return .unknown
        }
    }

    /// Inject the app's existing custom U-turn/roundabout tokens. All other
    /// symbols are standard SF Symbols, shared with the existing route UI.
    func symbol(uturn: String, roundabout: (Int) -> String) -> String {
        switch self {
        case .straight, .forwardRoad: return "arrow.up"
        case .leftTurn: return "arrow.turn.up.left"
        case .rightTurn: return "arrow.turn.up.right"
        case .leftBranch: return "arrow.up.left"
        case .rightBranch: return "arrow.up.right"
        case .uTurn: return uturn
        case .roundabout(let hour): return roundabout(hour)
        case .merge: return "arrow.merge"
        case .rest: return "cup.and.saucer.fill"
        case .ferry: return "ferry.fill"
        case .waypoint, .arrival: return "mappin.and.ellipse"
        case .toll: return "creditcard"
        case .unknown: return "questionmark.circle"
        }
    }

    /// The previous detail list intentionally omitted plain straight,
    /// waypoint and destination rows. A forward road entry is not plain straight.
    var includeInTimeline: Bool {
        switch self {
        case .straight, .waypoint, .arrival: return false
        default: return true
        }
    }

    var fallbackText: String {
        switch self {
        case .straight: return "직진"
        case .forwardRoad: return "전방 도로 진입·진출 안내"
        case .leftTurn: return "좌회전"
        case .rightTurn: return "우회전"
        case .leftBranch: return "왼쪽 방향"
        case .rightBranch: return "오른쪽 방향"
        case .uTurn: return "유턴"
        case .roundabout(let hour): return "회전교차로 \(hour)시 방향"
        case .merge: return "본선 합류"
        case .rest: return "휴게소 진입"
        case .ferry: return "페리 항로"
        case .waypoint: return "경유지"
        case .arrival: return "목적지 도착"
        case .toll: return "요금소"
        case .unknown: return "안내 유형 미확인"
        }
    }
}
