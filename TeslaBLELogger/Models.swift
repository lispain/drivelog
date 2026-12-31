import Foundation

enum Gear: String, Codable {
    case park
    case reverse
    case neutral
    case drive
    case unknown

    var label: String {
        switch self {
        case .park: return "P"
        case .reverse: return "R"
        case .neutral: return "N"
        case .drive: return "D"
        case .unknown: return "-"
        }
    }

    var isDriving: Bool { self == .drive || self == .reverse }
}

/// 차량에서 한 번 읽은 값. 위치는 차량 위치가 있으면 그걸, 없으면 폰 GPS를 쓴다.
struct VehicleSample {
    var date: Date
    var gear: Gear
    /// km/h. BLE drive_state의 speed 단위는 proto에 명시가 없어 mph로 가정해 변환한다.
    /// TODO: 실차에서 계기판/GPS 속도와 비교해 단위를 확인할 것.
    var speedKmh: Double?
    var odometerKm: Double?
    var batteryPercent: Int?
    var rangeKm: Double?
    var powerKw: Int?
    var routeDestination: String?
    var routeMinutesToArrival: Double?
    var routeKmToArrival: Double?
    var routeEnergyAtArrival: Double?
    var latitude: Double?
    var longitude: Double?
    var locationDate: Date? = nil
    var locationAccuracyM: Double? = nil
    var locationSource: String? = nil
    /// 이번 샘플의 주행 데이터(driveState)가 이번 턴 차량 응답에서 실제로 온 것인지(0.7.119).
    /// false면 주행 요청이 일시 실패(fault 25 등)해 직전 캐시로 채운 샘플이라
    /// 차 목적지 유무·속도·남은 거리를 '지금 차의 상태'로 판정하면 안 된다.
    var driveStateFresh: Bool = true
    /// 이번 응답에 실제 기어가 있었는지. 화면용 캐시 기어를 FSD 관측·기록과 구분한다.
    var gearFresh: Bool = true
    /// TPMS 4바퀴 공기압 (psi). proto는 bar 단위라 ×14.5037738 후 반올림한 정수.
    var tirePressureFLPsi: Int? = nil
    var tirePressureFRPsi: Int? = nil
    var tirePressureRLPsi: Int? = nil
    var tirePressureRRPsi: Int? = nil
    /// 실내·실외 온도 (°C). climateState에서 저빈도로 읽는다.
    var insideTempC: Double? = nil
    var outsideTempC: Double? = nil
    /// Never restored from cached samples; nil means not reported.
    var fsd: FSDBLEState? = nil
}

struct TripLeg: Identifiable, Codable {
    var id: UUID
    var vehicleName: String
    var startAt: Date
    var endAt: Date
    var startLatitude: Double?
    var startLongitude: Double?
    var endLatitude: Double?
    var endLongitude: Double?
    var distanceKm: Double
    var startBattery: Int?
    var endBattery: Int?
    var energyKwh: Double?
    var rapidAccelCount: Int
    var rapidDecelCount: Int
    var speedingCount: Int
    var fsdStats: FSDTripStats? = nil
    var fsdAnalysis: FSDTripAnalysis? = nil
}

