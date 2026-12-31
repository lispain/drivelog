import CoreLocation
import Foundation

/// 기어 전환으로 구간을 나누는 기록 상태 기계.
/// P -> D/R : 구간 시작, D/R -> P : 60초 이상 주차가 이어지면 구간 종료.
/// 주차 후 60초 안에 다시 출발하면 같은 구간으로 이어 붙인다(주차 기동 중 P를 거치는 경우).
final class TripRecorder {
    private(set) var legs: [TripLeg] = []
    private(set) var isRecording = false

    var vehicleName: String = "모델Y"
    /// 사용 에너지(kWh) 추정에 쓰는 배터리 용량. 0이면 에너지를 비워 둔다.
    var batteryCapacityKwh: Double = 0

    private var lastParkedSample: VehicleSample?
    private var tripStart: VehicleSample?
    private var parkedSince: Date?
    private var lastSample: VehicleSample?
    private var gpsDistanceKm: Double = 0
    /// 이번 구간에서 실시간 적분한 에너지(Wh). powerKw(kW) × dt를 Wh로 바꿔 누적한다.
    private var energyWh: Double = 0
    /// 이번 구간에서 powerKw 샘플을 한 번이라도 받았는지. 없으면 평균 전비를 계산하지 않는다.
    private var hasPowerData = false
    private var lastLocation: CLLocation?
    /// 폰 GPS만으로 누적한 이번 구간 거리. BLE 샘플이 멈춰도 구간 거리가 이어지게 한다.
    private var phoneGpsDistanceKm: Double = 0
    private var lastPhoneLocation: CLLocation?
    private var rapidAccel = 0
    private var rapidDecel = 0
    private var speeding = 0
    private var fsdAccumulator = FSDTripAccumulator()
    private var fsdAnalysis = FSDAnalysisAccumulator()
    private var lastAccelEventAt: Date?
    private var lastSpeedingEventAt: Date?

    private let legsFileURL: URL
    private let inProgressFileURL: URL
    /// 진행 중 구간 저장(5초 간격 atomic write)을 메인 스레드에서 빼기 위한 직렬 큐(0.7.144).
    /// 저장 순서를 지키기 위해 삭제도 같은 큐로 보낸다.
    private let persistQueue = DispatchQueue(label: "com.lispain.teslablelogger.triprecorder.persist",
                                             qos: .utility)
    /// 기어를 못 받을 때 위치 이동으로 판정하기 위한 정지 기준점/시각.
    private var stationaryAnchor: VehicleSample?
    private var stationarySince: Date?
    private var lastInProgressSavedAt: Date?
    var onLog: ((String) -> Void)?

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        legsFileURL = documents.appendingPathComponent("trip-legs.json")
        inProgressFileURL = documents.appendingPathComponent("trip-in-progress.json")
        loadLegs()
        restoreInProgressTrip()
    }

    /// 샘플 하나를 처리한다. 구간이 새로 확정되면 그 구간을 반환한다.
    /// 기어 데이터를 못 받는 경우(fault 25 등 gear=unknown)에는 위치 이동/속도로
    /// 시작·종료를 판정하는 폴백을 쓴다. 기어만 믿으면 구간이 통째로 사라진다.
    @discardableResult
    func handle(_ sample: VehicleSample) -> TripLeg? {
        defer { lastSample = sample }

        if sample.gear == .park {
            stationaryAnchor = sample
            if isRecording {
                if parkedSince == nil {
                    parkedSince = sample.date
                    breakFSDContinuity()
                    saveInProgressTrip(sample: sample, force: true)
                }
                if let parkedSince, sample.date.timeIntervalSince(parkedSince) >= 60 {
                    return finishTrip(endSample: sample, endDate: parkedSince)
                }
            } else {
                lastParkedSample = sample
            }
            return nil
        }

        if sample.gear.isDriving {
            stationaryAnchor = nil
            stationarySince = nil
            if !isRecording {
                startTrip(firstDrivingSample: sample)
            } else {
                parkedSince = nil
            }
            accumulate(sample)
            saveInProgressTrip(sample: sample)
            return nil
        }

        // gear unknown/neutral: 위치 이동 폴백.
        let speed = derivedSpeedKmh(sample)
        if !isRecording {
            if stationaryAnchor == nil { stationaryAnchor = sample }
            let movedM = distanceMeters(from: stationaryAnchor, to: sample) ?? 0
            if (speed ?? 0) >= 5 || movedM >= 100 {
                onLog?("구간 기록 폴백: 기어 없이 위치 이동으로 구간 시작 (이동 \(Int(movedM))m)")
                startTrip(firstDrivingSample: sample)
                gpsDistanceKm += movedM / 1000.0
                accumulate(sample)
                saveInProgressTrip(sample: sample, force: true)
            } else if movedM < 30 {
                // 정지 상태가 이어지면 기준점을 최신 위치로 갱신한다.
                stationaryAnchor = sample
                lastParkedSample = sample
            }
            return nil
        }
        accumulate(sample)
        saveInProgressTrip(sample: sample)
        let movedFromAnchor = distanceMeters(from: stationaryAnchor, to: sample) ?? 999
        if (speed ?? 0) < 1 {
            if stationarySince == nil || movedFromAnchor > 50 {
                stationarySince = sample.date
                stationaryAnchor = sample
            }
            if let stationarySince, sample.date.timeIntervalSince(stationarySince) >= 60 {
                onLog?("구간 기록 폴백: 기어 없이 60초 정지로 구간 종료")
                return finishTrip(endSample: sample, endDate: stationarySince)
            }
        } else {
            stationarySince = nil
            stationaryAnchor = nil
        }
        return nil
    }

    /// 샘플 속도, 없으면 직전 샘플과의 위치 차이로 속도를 추정한다.
    private func derivedSpeedKmh(_ sample: VehicleSample) -> Double? {
        if let speed = sample.speedKmh { return speed }
        guard let previous = lastSample,
              let meters = distanceMeters(from: previous, to: sample) else { return nil }
        let dt = sample.date.timeIntervalSince(previous.date)
        guard dt > 0.5, dt < 60 else { return nil }
        return meters / dt * 3.6
    }

    private func distanceMeters(from a: VehicleSample?, to b: VehicleSample) -> Double? {
        guard let a, let la = location(from: a), let lb = location(from: b) else { return nil }
        return lb.distance(from: la)
    }

    /// 연결이 끊기거나 앱이 종료될 때 진행 중 구간을 확정한다.
    @discardableResult
    func finishCurrentTrip() -> TripLeg? {
        guard isRecording, let lastSample else { return nil }
        return finishTrip(endSample: lastSample)
    }

    /// 새 BLE 샘플 없이도 진행 중 구간을 마감해야 하는지 1초 타이머에서 확인한다.
    /// - 기어 P 샘플 뒤 60초가 지났으면 새 샘플 없이도 주차 시작 시각으로 마감(기존 규칙과 동일).
    /// - 마지막 BLE 샘플이 60초 이상 끊겼고 폰 GPS가 정지/도보 수준(< 1.5 m/s 또는 nil)이면
    ///   마지막 샘플 시각으로 마감한다.
    /// (기어 P 후 60초가 되기 전에 차에서 내려 BLE가 끊기면 handle이 다시 불리지 않아
    ///  기록이 끝나지 않고 주행 시간만 계속 올라가던 문제)
    @discardableResult
    func finishIfParkedOrStale(now: Date = Date(), phoneSpeedMps: Double?) -> TripLeg? {
        guard isRecording, let lastSample else { return nil }
        if let parkedSince, now.timeIntervalSince(parkedSince) >= 60 {
            onLog?("구간 기록: 주차 60초 경과로 구간 종료(타이머)")
            return finishTrip(endSample: lastSample, endDate: parkedSince)
        }
        let gap = now.timeIntervalSince(lastSample.date)
        guard gap >= 60 else { return nil }
        // 폰 GPS 속도가 살아 있고 움직이는 중(≥ 1.5 m/s ≈ 5.4 km/h)이면 운전 중으로 보고 계속 기록한다.
        if let speed = phoneSpeedMps, speed.isFinite, speed >= 1.5 { return nil }
        onLog?("구간 기록: BLE \(Int(gap))초 공백·폰 정지 상태로 구간 종료(타이머)")
        return finishTrip(endSample: lastSample, endDate: lastSample.date)
    }

    // MARK: - 진행 중 구간 실시간 값

    /// 진행 중인 구간의 지금까지 거리(km).
    /// 확정(finishTrip)과 같은 규칙으로 누적거리(odometer) 차이를 우선 쓰고,
    /// 누적거리를 못 받을 때는 GPS 누적거리를 쓴다.
    var currentTripDistanceKm: Double {
        guard isRecording, let start = tripStart else { return 0 }
        let gpsKm = max(gpsDistanceKm, phoneGpsDistanceKm)
        if let startOdo = start.odometerKm, let lastOdo = lastSample?.odometerKm,
           lastOdo >= startOdo {
            // 누적거리가 한동안 안 늘어도 폰 GPS 누적분이 더 크면 그쪽을 보여 준다.
            return max(0, lastOdo - startOdo, gpsKm)
        }
        return max(0, gpsKm)
    }

    /// 진행 중인 구간의 경과 시간(초). 시작 시각은 확정 때와 같은 tripStart를 쓴다.
    var currentTripDurationSeconds: TimeInterval {
        liveTripDurationSeconds(now: Date())
    }

    /// BLE 샘플이 끊겨도 주행 시간이 멈추지 않게 벽시계로 계산한다.
    /// P에 들어간 뒤에는 주차 시작 시각에서 멈춘다(구간 확정 규칙과 동일).
    func liveTripDurationSeconds(now: Date) -> TimeInterval {
        guard isRecording, let start = tripStart else { return 0 }
        let end = parkedSince ?? max(now, lastSample?.date ?? start.date)
        return max(0, end.timeIntervalSince(start.date))
    }

    /// 폰 GPS 위치를 구간 거리 누적에 반영한다. BLE 샘플 경로와 앵커를 분리해
    /// 같은 이동이 두 번 세어지지 않게 하고, currentTripDistanceKm에서 큰 쪽을 쓴다.
    func accumulatePhoneLocation(_ location: CLLocation) {
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100 else { return }
        defer { lastPhoneLocation = location }
        if isRecording, parkedSince == nil {
            fsdAnalysis.phoneFix(lat: location.coordinate.latitude, lon: location.coordinate.longitude, date: location.timestamp, accuracy: location.horizontalAccuracy)
        }
        guard isRecording, parkedSince == nil, let last = lastPhoneLocation else { return }
        let dt = location.timestamp.timeIntervalSince(last.timestamp)
        guard dt > 0, dt < 30 else { return }
        let deltaKm = location.distance(from: last) / 1000.0
        // GPS 튐(1km 이상 점프)과 정지 중 흔들림은 버린다.
        guard deltaKm < 1.0, deltaKm * 1000 > 3 else { return }
        phoneGpsDistanceKm += deltaKm
    }

    /// 진행 중인 구간의 실시간 평균 전비(Wh/km).
    /// 거리가 0.05km 미만이거나 power 데이터를 아직 받지 못했으면 nil(화면은 "- Wh/km").
    /// 양방향 적분(회생 제동은 빼기)이라 내리막에서 회생이 크면 0 밑으로 내려가지 않게 0으로 막는다.
    var currentTripAverageWhPerKm: Double? {
        guard isRecording, hasPowerData else { return nil }
        let km = currentTripDistanceKm
        guard km >= 0.05 else { return nil }
        return max(0, energyWh / km)
    }

    func deleteLegs(at offsets: IndexSet, sortedDescending: [TripLeg]) {
        let ids = Set(offsets.map { sortedDescending[$0].id })
        legs.removeAll { ids.contains($0.id) }
        saveLegs()
    }

    // MARK: - 내부

    private func startTrip(firstDrivingSample sample: VehicleSample) {
        isRecording = true
        parkedSince = nil
        gpsDistanceKm = 0
        phoneGpsDistanceKm = 0
        lastPhoneLocation = location(from: sample)
        energyWh = 0
        hasPowerData = false
        rapidAccel = 0
        rapidDecel = 0
        speeding = 0
        fsdAccumulator = FSDTripAccumulator()
        fsdAnalysis = FSDAnalysisAccumulator()
        lastAccelEventAt = nil
        lastSpeedingEventAt = nil
        lastLocation = location(from: sample)
        // 출발 직전 주차 샘플이 있으면 그 시각/누적거리/배터리를 시작점으로 쓴다.
        if let parked = lastParkedSample,
           sample.date.timeIntervalSince(parked.date) < 300 {
            tripStart = parked
        } else {
            tripStart = sample
        }
    }

    /// Invoked for explicit BLE loss/reconnect; ordinary trip/GPS recording continues.
    func breakFSDContinuity() {
        fsdAnalysis.breakContinuity()
        fsdAccumulator.breakContinuity()
    }

    private func accumulate(_ sample: VehicleSample) {
        fsdAnalysis.observe(sample)
        fsdAccumulator.observe(sample)
        if let location = location(from: sample) {
            if let lastLocation {
                let delta = location.distance(from: lastLocation) / 1000.0
                // GPS 튐으로 보이는 큰 점프는 버린다.
                let dt = location.timestamp.timeIntervalSince(lastLocation.timestamp)
                if dt > 0, dt <= 30, delta < min(1.0, dt * 0.075 + 0.02) {
                    gpsDistanceKm += delta
                }
            }
            if lastLocation.map({ location.timestamp > $0.timestamp }) ?? true { lastLocation = location }
        }

        // 평균 전비용 에너지 적분: 예전 샘플과의 시간 간격 동안 powerKw(kW)를 그대로 적분한다.
        // 1kW·1s = 1kJ = 1/3.6 Wh. 주행 중 샘플이 0.2초 간격이므로 충분히 촘촘하다.
        if let power = sample.powerKw {
            hasPowerData = true
            if let previous = lastSample {
                let dt = sample.date.timeIntervalSince(previous.date)
                if dt > 0.02, dt < 10 {
                    // 구간 시작과 끝 파워의 평균(사다리꼴 적분). 1kW·1s = 1/3.6 Wh.
                    let prevPower = previous.powerKw ?? power
                    energyWh += Double(prevPower + power) / 2 * dt / 3.6
                }
            }
        }

        guard let speed = sample.speedKmh else { return }
        if let previous = lastSample, let previousSpeed = previous.speedKmh {
            let dt = sample.date.timeIntervalSince(previous.date)
            if dt > 0.2, dt < 10 {
                let accel = (speed - previousSpeed) / dt // km/h per second
                let cooledDown = lastAccelEventAt.map { sample.date.timeIntervalSince($0) > 3 } ?? true
                if cooledDown, accel >= 10 {
                    rapidAccel += 1
                    lastAccelEventAt = sample.date
                } else if cooledDown, accel <= -12 {
                    rapidDecel += 1
                    lastAccelEventAt = sample.date
                }
            }
        }
        if speed > 110 {
            let cooledDown = lastSpeedingEventAt.map { sample.date.timeIntervalSince($0) > 30 } ?? true
            if cooledDown {
                speeding += 1
                lastSpeedingEventAt = sample.date
            }
        }
    }

    private func finishTrip(endSample: VehicleSample, endDate: Date? = nil) -> TripLeg? {
        guard let start = tripStart else {
            isRecording = false
            return nil
        }
        isRecording = false
        parkedSince = nil
        tripStart = nil
        stationarySince = nil
        persistQueue.async { [inProgressFileURL] in
            try? FileManager.default.removeItem(at: inProgressFileURL)
        }
        lastParkedSample = endSample

        let endAt = endDate ?? endSample.date
        let duration = endAt.timeIntervalSince(start.date)
        var distanceKm = gpsDistanceKm
        if let startOdo = start.odometerKm, let endOdo = endSample.odometerKm,
           endOdo >= startOdo {
            distanceKm = endOdo - startOdo
        }
        // 주차 기동 같은 짧은 이동은 구간으로 남기지 않는다.
        guard duration >= 30, distanceKm >= 0.1 else { return nil }

        var energy: Double?
        if batteryCapacityKwh > 0,
           let startBattery = start.batteryPercent,
           let endBattery = endSample.batteryPercent,
           startBattery > endBattery {
            energy = Double(startBattery - endBattery) / 100.0 * batteryCapacityKwh
        }

        let leg = TripLeg(
            id: UUID(),
            vehicleName: vehicleName,
            startAt: start.date,
            endAt: endAt,
            startLatitude: start.latitude,
            startLongitude: start.longitude,
            endLatitude: endSample.latitude,
            endLongitude: endSample.longitude,
            distanceKm: distanceKm,
            startBattery: start.batteryPercent,
            endBattery: endSample.batteryPercent,
            energyKwh: energy,
            rapidAccelCount: rapidAccel,
            rapidDecelCount: rapidDecel,
            speedingCount: speeding,
            fsdStats: fsdAccumulator.result, fsdAnalysis: fsdAnalysis.result
        )
        legs.append(leg)
        saveLegs()
        return leg
    }

    private func location(from sample: VehicleSample) -> CLLocation? {
        guard let latitude = sample.latitude, let longitude = sample.longitude else { return nil }
        return CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                          altitude: 0, horizontalAccuracy: sample.locationAccuracyM ?? -1,
                          verticalAccuracy: -1, timestamp: sample.locationDate ?? sample.date)
    }

    // MARK: - 진행 중 구간 저장/복원 (앱이 죽어도 구간이 사라지지 않게)

    private struct InProgressTrip: Codable {
        var startAt: Date
        var startLatitude: Double?
        var startLongitude: Double?
        var startOdometerKm: Double?
        var startBattery: Int?
        var lastAt: Date
        var lastLatitude: Double?
        var lastLongitude: Double?
        var lastOdometerKm: Double?
        var lastBattery: Int?
        var gpsDistanceKm: Double
        var fsdStats: FSDTripStats? = nil
        var fsdAnalysis: FSDTripAnalysis? = nil
    }

    private func saveInProgressTrip(sample: VehicleSample, force: Bool = false) {
        guard isRecording, let start = tripStart else { return }
        if !force, let last = lastInProgressSavedAt,
           sample.date.timeIntervalSince(last) < 5 { return }
        lastInProgressSavedAt = sample.date
        let state = InProgressTrip(
            startAt: start.date, startLatitude: start.latitude,
            startLongitude: start.longitude, startOdometerKm: start.odometerKm,
            startBattery: start.batteryPercent, lastAt: sample.date,
            lastLatitude: sample.latitude, lastLongitude: sample.longitude,
            lastOdometerKm: sample.odometerKm, lastBattery: sample.batteryPercent,
            gpsDistanceKm: gpsDistanceKm, fsdStats: fsdAccumulator.result, fsdAnalysis: fsdAnalysis.result)
        if let data = try? JSONEncoder().encode(state) {
            let url = inProgressFileURL
            persistQueue.async {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// 앱 재시작 시 진행 중이던 구간이 남아 있으면 마지막 샘플 기준으로 확정한다.
    private func restoreInProgressTrip() {
        guard let data = try? Data(contentsOf: inProgressFileURL),
              let state = try? JSONDecoder().decode(InProgressTrip.self, from: data)
        else { return }
        try? FileManager.default.removeItem(at: inProgressFileURL)
        let duration = state.lastAt.timeIntervalSince(state.startAt)
        var distanceKm = state.gpsDistanceKm
        if let startOdo = state.startOdometerKm, let endOdo = state.lastOdometerKm,
           endOdo >= startOdo {
            distanceKm = endOdo - startOdo
        }
        guard duration >= 30, distanceKm >= 0.1 else { return }
        legs.append(TripLeg(
            id: UUID(), vehicleName: vehicleName,
            startAt: state.startAt, endAt: state.lastAt,
            startLatitude: state.startLatitude, startLongitude: state.startLongitude,
            endLatitude: state.lastLatitude, endLongitude: state.lastLongitude,
            distanceKm: distanceKm, startBattery: state.startBattery,
            endBattery: state.lastBattery, energyKwh: nil,
            rapidAccelCount: 0, rapidDecelCount: 0, speedingCount: 0, fsdStats: state.fsdStats, fsdAnalysis: state.fsdAnalysis))
        saveLegs()
    }

    private func loadLegs() {
        guard let data = try? Data(contentsOf: legsFileURL),
              let decoded = try? JSONDecoder().decode([TripLeg].self, from: data) else { return }
        legs = decoded
    }

    private func saveLegs() {
        guard let data = try? JSONEncoder().encode(legs) else { return }
        try? data.write(to: legsFileURL, options: .atomic)
    }
}

