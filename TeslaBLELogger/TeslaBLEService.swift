import Foundation
import TeslaBLEKeyKit

/// TeslaBLEKeyKit(misakatao/TeslaBLEKeyKit 0.1.0) 어댑터.
/// 확인한 실제 API:
/// - TeslaPrivateKey.generate() / init(rawRepresentation:) / rawRepresentation / publicKey
/// - BLEConnection(vin:) throws, connect(timeout:) async throws, close()
/// - TeslaPairing(connector:).requestPairing(publicKey:role:formFactor:) async throws (미인증 whitelist 요청)
/// - TeslaVehicle(connector:privateKey:configuration:) throws, connect(), disconnect(),
///   startVCSECSession(), startInfotainmentSession(), getVehicleData() async throws -> CarServer_VehicleData
/// - CarServer_VehicleData.chargeState.batteryLevel (Int32, %),
///   driveState.shiftState.type (.p/.r/.n/.d), driveState.speed (UInt32),
///   driveState.odometerInHundredthsOfAMile (Int32),
///   locationState.latitude/longitude (Float)
/// 라이브러리에 없는 것: 연결 끊김 콜백, CoreBluetooth 상태 복원, 데이터 구독(폴링만 가능).
@MainActor
final class TeslaBLEService {
    enum Status: Equatable {
        case idle
        case connecting
        case pairing
        case connected
        case paired
        case info(String)
        case failed(String)
    }

    private(set) var status: Status = .idle {
        didSet {
            // 폴링 매 턴 같은 .connected를 다시 대입해도 상태 문구 @Published가
            // 전파돼 화면 전체가 다시 그려지지 않게, 실제로 바뀔 때만 알린다(0.7.164).
            guard oldValue != status else { return }
            onStatusChange?(status)
        }
    }
    var onStatusChange: ((Status) -> Void)?
    var onSample: ((VehicleSample) -> Void)?
    var onLog: ((String) -> Void)?
    private func log(_ message: String) { onLog?(message) }

    private var connection: BLEConnection?
    private var vehicle: TeslaVehicle?
    private var pollTask: Task<Void, Never>?
    private var shouldStayConnected = false

    private var logObserver: NSObjectProtocol?

    init() {
        // 라이브러리 내부 오류(복호화 실패, 응답 버려짐, 프레이밍 오류 등)를 앱 로그로 끌어온다.
        // 이전에는 이 오류들이 조용히 삼켜져서 타임아웃으로만 보였다.
        logObserver = NotificationCenter.default.addObserver(
            forName: .teslaBLEKeyLog, object: nil, queue: .main
        ) { [weak self] note in
            guard let message = note.userInfo?["message"] as? String else { return }
            let keywords = ["RX ", "TX ", "Decrypting", "Process response", "Framer",
                            "dropping", "dropped", "parse inbound", "Replayed",
                            "Session info", "Sending to domain", "Framer error", "Inbound"]
            if keywords.contains(where: { message.contains($0) }) {
                Task { @MainActor in self?.log("[라이브러리] \(message)") }
            }
        }
    }

    private let keyAccount = "tesla-ble-private-key"
    private let vinAccount = "tesla-vin"

    var savedVIN: String? {
        guard let data = KeychainStore.load(account: vinAccount) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveVIN(_ vin: String) {
        let normalized = vin.uppercased()
        guard savedVIN != normalized else { return }
        KeychainStore.save(Data(normalized.utf8), account: vinAccount)
    }

    /// 저장된 개인키를 불러오거나, 없으면 새로 만들어 Keychain에 저장한다.
    func loadOrCreateKey() -> TeslaPrivateKey {
        if let data = KeychainStore.load(account: keyAccount),
           let key = try? TeslaPrivateKey(rawRepresentation: data) {
            return key
        }
        let key = TeslaPrivateKey.generate()
        KeychainStore.save(key.rawRepresentation, account: keyAccount)
        return key
    }

    func resetKey() {
        KeychainStore.delete(account: keyAccount)
    }

    /// 차량에 키 등록을 요청한다. 요청 후 차량 화면에서 카드키를 콘솔에 대고 승인해야 한다.
    /// 라이브러리 내부 타임아웃이 10초라 카드키를 미리 준비해 두는 게 좋다.
    func requestPairing(vin: String, asOwner: Bool = false) async {
        status = .pairing
        let key = loadOrCreateKey()
        do {
            let connection = try BLEConnection(vin: vin.uppercased())
            try await connection.connect(timeout: 20)
            let pairing = TeslaPairing(connector: connection)
            try await pairing.requestPairing(
                publicKey: key.publicKey,
                role: asOwner ? .owner : .driver,
                formFactor: .iosDevice
            )
            connection.close()
            log("키 등록 성공 (권한: \(asOwner ? "소유자" : "운전자"))")
            status = .paired
        } catch {
            log("키 등록 실패: \(error.localizedDescription)")
            status = .failed("페어링 요청 실패: \(error.localizedDescription)")
        }
    }

    func startLogging(vin: String) {
        // 기어·누적거리 캐시는 같은 차인 한 재연결·세션 재시작에도 유지한다.
        // 차(VIN)가 바뀔 때만 지워 다른 차 값을 보여 주지 않는다.
        if driveCacheVin != vin.uppercased() {
            driveCacheVin = vin.uppercased()
            resetKnownDriveCache()
        }
        shouldStayConnected = true
        isIdleSleepPaused = false
        idleSleepPausedVIN = nil
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.connectionLoop(vin: vin.uppercased())
        }
    }

    func stopLogging() {
        shouldStayConnected = false
        isIdleSleepPaused = false
        idleSleepPausedVIN = nil
        pollTask?.cancel()
        pollTask = nil
        vehicle?.disconnect()
        connection?.close()
        vehicle = nil
        connection = nil
        isDrivingPoll = false
        hasCachedChargeState = false
        resetKnownBatteryCache()
        status = .idle
    }

    /// 백그라운드 유휴 자동 절전 상태(0.8.15). 기록 의도(shouldStayConnected)와 캐시는 그대로 두고
    /// 폴링·재연결 루프와 BLE 연결만 멈춘다. 복귀 시 resumeFromIdleSleep()이 같은 VIN으로 재개한다.
    private(set) var isIdleSleepPaused = false
    private var idleSleepPausedVIN: String?

    /// 백그라운드 유휴 자동 절전: BLE 폴링·재연결 시도를 멈추고 남은 BLE 연결을 닫는다.
    /// 기록 중이 아니면(shouldStayConnected == false) 할 일이 없어 아무것도 하지 않는다.
    func pauseForIdleSleep() {
        guard shouldStayConnected, !isIdleSleepPaused else { return }
        isIdleSleepPaused = true
        idleSleepPausedVIN = driveCacheVin
        pollTask?.cancel()
        pollTask = nil
        vehicle?.disconnect()
        connection?.close()
        vehicle = nil
        connection = nil
        isDrivingPoll = false
        hasCachedChargeState = false
        resetKnownBatteryCache()
        status = .info("백그라운드 절전 중")
    }

    /// 자동 절전 해제: 멈춰 둔 기록 세션을 같은 VIN으로 즉시 다시 시작한다.
    func resumeFromIdleSleep() {
        guard isIdleSleepPaused else { return }
        isIdleSleepPaused = false
        guard shouldStayConnected, let vin = idleSleepPausedVIN else {
            idleSleepPausedVIN = nil
            return
        }
        idleSleepPausedVIN = nil
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.connectionLoop(vin: vin)
        }
    }

    /// 차를 깨운 뒤 다시 요청하기까지 기다리는 시간(예전 3초 → 1.5초).
    private static let wakeWaitNanoseconds: UInt64 = 1_500_000_000
    /// 차가 잠들어 있을 수 있는 첫 인포테인먼트 세션 시도는 짧게 끊는다.
    /// (차가 이미 깨워져 있으면 바로 성공하고, 아니면 빨리 wake로 넘어간다)
    private static let firstSessionAttemptTimeout: TimeInterval = 4
    /// 데이터 조회 실패 후 다음 시도까지 기다리는 시간(예전 5초 → 1초).
    private static let dataRetryDelayNanoseconds: UInt64 = 500_000_000
    /// 연결이 끊긴 뒤 재연결까지 기다리는 시간(예전 10초 → 2초).
    private static let reconnectDelayNanoseconds: UInt64 = 2_000_000_000

    /// 차가 잠들어 있을 때 첫 요청이 돌려주는 무응답·시간 초과 계열 오류.
    /// 이 경우에만 wakeVehicle을 한 번 보내고 재시도한다.
    private static func isWakeRetryableError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        guard let tesla = error as? TeslaError else { return false }
        switch tesla {
        case .timeout, .vehicleBusy, .notConnected, .noSession, .replayedResponse:
            return true
        default:
            return false
        }
    }

    /// 세션이 끊겨 더 이상 요청을 보낼 수 없는 오류(0.7.125).
    /// `TeslaError.notConnected`/`noSession` 또는 그 설명("Vehicle is not connected.")을 잡는다.
    /// 재시도·wake로 회복되지 않으므로 즉시 던져 세션을 닫고 2초 뒤 재연결한다.
    private static func isSessionLossError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let tesla = error as? TeslaError {
            switch tesla {
            case .notConnected, .noSession:
                return true
            default:
                break
            }
        }
        return error.localizedDescription.lowercased().contains("not connected")
    }

    private func connectionLoop(vin: String) async {
        while shouldStayConnected, !Task.isCancelled, !isIdleSleepPaused {
            do {
                status = .connecting
                let connection = try BLEConnection(vin: vin)
                self.connection = connection
                try await connection.connect(timeout: 20)

                var configuration = TeslaVehicleConfiguration.standard
                configuration.commandTimeout = 10
                configuration.sessionTimeout = 30
                let vehicle = try TeslaVehicle(
                    connector: connection,
                    privateKey: loadOrCreateKey(),
                    configuration: configuration
                )
                self.vehicle = vehicle
                try await vehicle.connect()
                status = .info("1/5 블루투스 연결됨, 보안 세션 시작 중"); log("BLE 연결 성공, VCSEC 세션 시작")
                try await vehicle.startVCSECSession()
                status = .info("2/5 보안 세션 됨, 차량 상태 확인 중"); log("VCSEC 세션 성공, 차량 상태 요청")
                do { _ = try await vehicle.vehicleStatus(); log("차량 상태 응답 성공") }
                catch { log("차량 상태 응답 실패(계속 진행): \(error.localizedDescription)") }

                // 예전에는 연결 직후 무조건 wake + 3초를 기다렸다. 차가 이미 깨어 있으면
                // 그 3초가 그대로 버려지므로, 먼저 인포테인먼트 세션과 주행 데이터 요청을
                // 바로 시도하고 슬립/무응답으로 실패했을 때만 한 번 깨우고 재시도한다.
                var wakeRetried = false
                status = .info("3/5 인포테인먼트 세션 시작 중"); log("인포테인먼트 세션 시작 (표준 nonce, wake 생략)")
                do {
                    try await vehicle.startInfotainmentSession(timeout: Self.firstSessionAttemptTimeout)
                } catch {
                    guard !wakeRetried, Self.isWakeRetryableError(error) else { throw error }
                    wakeRetried = true
                    log("세션 첫 시도 실패(슬립 추정): \(error.localizedDescription) · wake 후 재시도")
                    try? await vehicle.wakeVehicle()
                    try await Task.sleep(nanoseconds: Self.wakeWaitNanoseconds)
                    try await vehicle.startInfotainmentSession()
                }
                status = .info("4/5 세션 됨, 데이터 요청 중")
                log("인포테인먼트 세션 성공")
                do { _ = try await vehicle.ping(); log("ping 성공") }
                catch { log("ping 실패: \(error.localizedDescription)") }
                status = .connected

                // 새 세션은 전체 카테고리를 한 번씩 읽으며 시작한다(캐시 초기화).
                isDrivingPoll = false
                hasCachedChargeState = false
                fieldProbe.reset()
                resetKnownBatteryCache()
                lastChargeFetchAt = .distantPast
                lastLocationFetchAt = .distantPast

                var failures = 0
                while shouldStayConnected, !Task.isCancelled, !isIdleSleepPaused {
                    let turnStartedAt = Date()
                    do {
                        let fetched = try await fetchDataWithFallbacks(vehicle, attempt: failures)
                        if failures > 0 { log("데이터 조회 성공 (재시도 \(failures)회 후)") }
                        failures = 0
                        status = .connected
                        // 응답에서 기어·누적거리가 빠졌거나 주행 요청이 한 턴 실패해도
                        // 직전에 확인한 값이 화면에서 사라지지 않게 캐시로 채운다.
                        let sample = sampleWithKnownDriveCache(from: fetched.data,
                                                               driveStateFresh: fetched.driveStateFresh)
                        // 다음 턴부터는 이번에 읽은 기어 상태에 맞춰 요청 묶음과 간격을 고른다.
                        // N단·속도가 있는 unknown도 빠르게 읽어 기어 전환을 놓치지 않는다.
                        isDrivingPoll = sample.gear.isDriving || sample.gear == .neutral
                            || (sample.gear == .unknown && (sample.speedKmh ?? 0) > 1)
                        onSample?(sample)
                        // 목표 주기: 주행 0.2초(5Hz), 주차 2초. 응답이 온 뒤 추가로 자는 게
                        // 아니라 턴 시작부터 재서 남은 시간만 쉰다. BLE 응답 자체가 목표보다
                        // 오래 걸리면 쉬지 않고 바로 다음 턴으로 가므로, 실제 주기는
                        // max(목표, BLE 응답 시간)이 된다. 더 짧게 잡으면 요청만 쌓이고
                        // vehicleBusy·실패가 늘어 오히려 갱신이 끊긴다.
                        let turnElapsed = Date().timeIntervalSince(turnStartedAt)
                        if isDrivingPoll, turnElapsed > 1,
                           lastSlowTurnLogAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
                            lastSlowTurnLogAt = Date()
                            log("진단: BLE 폴링 턴이 느림 \(String(format: "%.1f", turnElapsed))초 (목표 0.2초)")
                        }
                        let targetInterval: TimeInterval = isDrivingPoll ? 0.2 : 2.0
                        let remaining = targetInterval - turnElapsed
                        if remaining > 0 {
                            try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                        }
                    } catch {
                        // 자동 절전·중지로 폴링을 멈춘 취소는 실패로 세지 않고 루프만 끝낸다(0.8.15).
                        if Task.isCancelled || isIdleSleepPaused { break }
                        // 세션 단절 오류는 재시도·wake로 회복되지 않는다. 5회를 기다리지 않고
                        // 바로 외부 catch로 빠져 세션을 닫고 2초 뒤 재연결한다(0.7.125).
                        if Self.isSessionLossError(error) { throw error }
                        failures += 1
                        // 주행 중 연속 실패는 초고속 폴링을 잠시 접고, 다음 턴에
                        // 전체 카테고리를 한 번 읽어 상태를 되찾게 한다.
                        if failures >= 2 { isDrivingPoll = false }
                        // 첫 데이터 요청이 슬립/무응답으로 실패했으면 이때 한 번 깨운다.
                        if !wakeRetried, Self.isWakeRetryableError(error) {
                            wakeRetried = true
                            log("첫 데이터 요청 실패(슬립 추정): \(error.localizedDescription) · wake 후 재시도")
                            try? await vehicle.wakeVehicle()
                            try await Task.sleep(nanoseconds: Self.wakeWaitNanoseconds)
                            failures = 0
                            continue
                        }
                        if failures >= 5 { throw error }
                        log("데이터 조회 실패 \(failures)/5: \(error.localizedDescription)")
                        status = .failed("데이터 조회 재시도 중 (\(failures)/5): \(error.localizedDescription)")
                        try await Task.sleep(nanoseconds: Self.dataRetryDelayNanoseconds)
                    }
                }
            } catch {
                if shouldStayConnected, !Task.isCancelled, !isIdleSleepPaused {
                    log("연결/조회 실패: \(error.localizedDescription)")
                    status = .failed("연결/조회 실패: \(error.localizedDescription). 2초 뒤 재시도")
                }
                vehicle?.disconnect()
                // vehicle 생성 전·연결 도중에 실패했거나 끊김 처리 중이어도 BLE 연결은 확실히 닫는다.
                connection?.close()
                vehicle = nil
                connection = nil
                isDrivingPoll = false
                hasCachedChargeState = false
                resetKnownBatteryCache()
                if shouldStayConnected, !Task.isCancelled, !isIdleSleepPaused {
                    try? await Task.sleep(nanoseconds: Self.reconnectDelayNanoseconds)
                }
            }
        }
        // 루프가 끝날 때(중지·취소·비정상 종료)도 남은 BLE 연결을 확실히 닫는다.
        vehicle?.disconnect()
        connection?.close()
        vehicle = nil
        connection = nil
        isDrivingPoll = false
        hasCachedChargeState = false
        resetKnownBatteryCache()
    }

    /// 기어·누적거리 캐시. BLE 응답에 driveState 필드가 하나 빠지거나 주행 요청이
    /// 한 턴 실패해도 직전 유효 값을 유지해 화면의 기어·누적거리가 사라지지 않게 한다.
    /// 재연결·세션 재시작에도 유지하고, 차(VIN)가 바뀔 때만 초기화한다. 예전에는
    /// 연결이 끊길 때마다 지워서, 재연결 직후 주행 응답이 빠진 첫 샘플이
    /// 기어 '-'·누적거리 '-'로 화면을 덮었다.
    private var lastKnownGear: Gear = .unknown
    private var lastKnownOdometerKm: Double?
    private var driveCacheVin: String?
    private var lastSlowTurnLogAt: Date?

    /// 배터리 잔량·주행가능 거리 캐시(0.7.111).
    /// 주행 중 폴링에서 chargeState(또는 usableBatteryLevel·batteryRange 필드)가 빠진
    /// 패킷이 한 턴 들어오면 sample.batteryPercent/rangeKm가 nil이 돼 계기판이 '-'로
    /// 깜빡였다(실차 캡처 25 km/h). 연결 유지 중에는 직전 유효값을 그대로 유지하고,
    /// 세션 종료·재연결 초기화 때만 지운다.
    private var lastKnownBatteryPercent: Int?
    private var lastKnownRangeKm: Double?

    /// 주행 응답 일시 실패 캐시(0.7.119).
    /// fault 25(AES-GCM 복호화 실패 등)로 `주행` 카테고리 요청만 실패한 턴에는
    /// driveState가 빈 응답으로 합쳐져 속도·파워·차량 목적지(routeDestination)·
    /// 남은 거리·남은 시간이 nil이 됐다. 그러면 계기판 목적지 안내가 사라졌다가
    /// 다음 성공 샘플에 다시 살아나는 깜빡임이 생기고 도착 판정도 흔들린다.
    /// 주행 요청이 실패한 턴에는 직전 유효 주행 상태를 짧은 유예(6초) 동안 유지하고,
    /// 유예가 지나거나 실제로 응답이 온 턴에서 차가 목적지를 비웠으면 정상적으로 비운다.
    private var lastValidDriveAt: Date?
    private var lastKnownSpeedKmh: Double?
    private var lastKnownPowerKw: Int?
    private var lastKnownRouteDestination: String?
    private var lastKnownRouteMinutes: Double?
    private var lastKnownRouteKm: Double?
    private var lastKnownRouteEnergy: Double?
    /// 주행 요청이 실패한 턴에도 직전 유효 주행 상태를 유지하는 최대 시간(초).
    private static let driveCarryOverGrace: TimeInterval = 6

    private func resetKnownBatteryCache() {
        lastKnownBatteryPercent = nil
        lastKnownRangeKm = nil
    }

    private func resetKnownDriveCache() {
        lastKnownGear = .unknown
        lastKnownOdometerKm = nil
        lastValidDriveAt = nil
        lastKnownSpeedKmh = nil
        lastKnownPowerKw = nil
        lastKnownRouteDestination = nil
        lastKnownRouteMinutes = nil
        lastKnownRouteKm = nil
        lastKnownRouteEnergy = nil
        // 차(VIN)가 바뀌면 배터리 캐시도 다른 차 값이므로 지운다.
        resetKnownBatteryCache()
    }

    private func sampleWithKnownDriveCache(from data: CarServer_VehicleData,
                                           driveStateFresh: Bool) -> VehicleSample {
        var sample = Self.sample(from: data)
        sample.driveStateFresh = driveStateFresh
        let now = Date()
        if driveStateFresh {
            lastValidDriveAt = now
            if let speed = sample.speedKmh { lastKnownSpeedKmh = speed }
            if let power = sample.powerKw { lastKnownPowerKw = power }
            if let route = sample.routeDestination {
                lastKnownRouteDestination = route
                lastKnownRouteMinutes = sample.routeMinutesToArrival
                lastKnownRouteKm = sample.routeKmToArrival
                lastKnownRouteEnergy = sample.routeEnergyAtArrival
            } else {
                // 차가 목적지를 실제로 비운 응답이다: 캐시도 비워 다음 실패 턴에 되살리지 않는다.
                lastKnownRouteDestination = nil
                lastKnownRouteMinutes = nil
                lastKnownRouteKm = nil
                lastKnownRouteEnergy = nil
            }
        } else if let lastAt = lastValidDriveAt,
                  now.timeIntervalSince(lastAt) <= Self.driveCarryOverGrace {
            // 주행 요청만 잠깐 실패한 턴: 직전 유효 주행 상태를 유예 동안 유지한다.
            if sample.speedKmh == nil { sample.speedKmh = lastKnownSpeedKmh }
            if sample.powerKw == nil { sample.powerKw = lastKnownPowerKw }
            if sample.routeDestination == nil {
                sample.routeDestination = lastKnownRouteDestination
                sample.routeMinutesToArrival = lastKnownRouteMinutes
                sample.routeKmToArrival = lastKnownRouteKm
                sample.routeEnergyAtArrival = lastKnownRouteEnergy
            }
        }
        if sample.gear == .unknown {
            sample.gear = lastKnownGear
        } else {
            lastKnownGear = sample.gear
        }
        // 배터리 잔량은 값이 온 턴에만 캐시를 갱신하고, 빠진 턴은 직전 유효값을 유지한다.
        if let battery = sample.batteryPercent {
            lastKnownBatteryPercent = battery
        } else {
            sample.batteryPercent = lastKnownBatteryPercent
        }
        if let range = sample.rangeKm {
            lastKnownRangeKm = range
        } else {
            sample.rangeKm = lastKnownRangeKm
        }
        // 누적거리는 0 이하이거나 직전 값보다 눈에 띄게 줄면 옛/깨진 응답으로 보고
        // 캐시를 덮지 않는다. 그대로 받으면 캐시가 오염돼 이후 샘플까지 버려진다.
        if let odometerKm = sample.odometerKm, odometerKm > 0,
           odometerKm >= (lastKnownOdometerKm ?? 0) - 0.05 {
            lastKnownOdometerKm = max(odometerKm, lastKnownOdometerKm ?? odometerKm)
            sample.odometerKm = lastKnownOdometerKm
        } else {
            sample.odometerKm = lastKnownOdometerKm
        }
        return sample
    }

    /// 목적지 BLE 직접 전송: Infotainment 세션 + AES-GCM 암호화 RoutableMessage.
    /// 기록 중이면 기존 연결을 쓰고, 아니면 일회성으로 연결해 보낸다.
    /// 실차 검증된 field 90 `location:위도|경도|encodeURIComponent(이름)` 형식 하나만 보낸다(2026-12-18).
    func sendDestination(vin: String, place: DestinationPlace) async throws {
        let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = NavigationActionEncoder.waypointsLocation(
            name: name, latitude: place.latitude, longitude: place.longitude)
        let label = "location:위도|경도|이름(field 90)"
        // 어떤 주소가 실제로 나갔는지 로그에 남긴다. 저장된 주소가 엉뚱한 값이면 여기서 보인다.
        log("목적지 BLE 전송 시작: \(place.name) · \(place.address) · \(label), payload \(payload.count)B")
        try await transmitDestination(payload: payload, label: label, vin: vin)
    }

    /// 경유지 + 최종 목적지 일괄 전송(0.7.111). 경유지 자동 전환이 꺼져 있을 때
    /// routeStops 전체를 field 90 `waypoints` 한 문자열에 쉼표로 이어 한 번에 보낸다.
    /// 항목 순서는 `locationString` 그대로 — 앞이 경유지, 마지막이 최종 목적지.
    func sendDestinations(vin: String, places: [DestinationPlace]) async throws {
        guard !places.isEmpty else { return }
        let entries = places.map { place in
            NavigationActionEncoder.locationString(
                name: place.name.trimmingCharacters(in: .whitespacesAndNewlines),
                latitude: place.latitude, longitude: place.longitude)
        }
        let payload = NavigationActionEncoder.waypoints(entries)
        let label = "\(places.count)곳 일괄(field 90)"
        let names = places.map { $0.name }.joined(separator: " → ")
        log("목적지 BLE 일괄 전송 시작: \(names) · \(label), payload \(payload.count)B")
        try await transmitDestination(payload: payload, label: label, vin: vin)
    }

    /// 만든 Action payload를 지금 연결이 있으면 그대로, 없으면 일회성 연결로 보낸다.
    private func transmitDestination(payload: Data, label: String, vin: String) async throws {
        if let vehicle {
            vehicle.flags = TeslaVehicle.defaultFlags
            try await send(payload, label: label, using: vehicle)
            return
        }
        let connection = try BLEConnection(vin: vin.uppercased())
        try await connection.connect(timeout: 20)
        defer { connection.close() }
        var configuration = TeslaVehicleConfiguration.standard
        configuration.commandTimeout = 10
        configuration.sessionTimeout = 30
        let vehicle = try TeslaVehicle(
            connector: connection, privateKey: loadOrCreateKey(), configuration: configuration)
        try await vehicle.connect()
        defer { vehicle.disconnect() }
        log("BLE 연결 성공, VCSEC 세션 시작")
        try await vehicle.startVCSECSession()
        log("VCSEC 세션 성공, wake 전송")
        try? await vehicle.wakeVehicle()
        try await Task.sleep(nanoseconds: 2_000_000_000)
        log("인포테인먼트 세션 시작 (표준 nonce)")
        try await vehicle.startInfotainmentSession()
        log("인포테인먼트 세션 성공")
        do { _ = try await vehicle.ping(); log("ping 성공") }
        catch { log("ping 실패: \(error.localizedDescription)") }
        vehicle.flags = TeslaVehicle.defaultFlags
        try await send(payload, label: label, using: vehicle)
    }

    /// Infotainment 세션으로 만든 Action payload 하나를 AES-GCM으로 실어 보낸다.
    private func send(_ payload: Data, label: String, using vehicle: TeslaVehicle) async throws {
        let response = try await vehicle.sendRawInfotainmentAction(payload)
        log("목적지 BLE 전송 응답 \(label) · payload \(payload.count)B · \(response.actionStatus.result)")
    }

    /// 카테고리를 하나씩 나눠 순차 요청하고 결과를 합친다.
    ///
    /// fault 25는 MESSAGEFAULT_ERROR_RESPONSE_MTU_EXCEEDED, 즉 응답이 BLE MTU를
    /// 넘는다는 뜻이다. 충전+주행+위치를 한 번에 요청하면 응답이 커서 차가
    /// fault 25로 거부하고, 위치만 요청하면 성공하는 것이 실차 로그로 확인됐다.
    /// 그래서 한 요청에는 카테고리 하나만 싣는다. 한 카테고리가 실패해도
    /// 나머지는 살려서 속도·기어·배터리·위치가 가능한 만큼 갱신되게 한다.
    /// flags는 항상 2(응답 암호화 비트)다. 0/1은 차가 fault 28로 거부한다.
    private var lastDataCompositionLog = ""
    private var fieldProbe = BLEFieldProbe()

    /// 주행 중 초고속 폴링 상태. true면 driveState만 0.2초 간격으로 읽고
    /// 충전·위치는 15초에 한 번만 새로 읽는다.
    private var isDrivingPoll = false
    /// 주행 중에는 매 턴 배터리를 읽지 않으므로 마지막 값을 들고 있다가 합쳐,
    /// 화면의 배터리 %가 깜빡이거나 사라지지 않게 한다.
    /// 위치는 이렇게 캐시하지 않는다(낡은 좌표가 폰 GPS를 덮어쓰면 안 됨).
    private var cachedChargeState = CarServer_ChargeState()
    private var hasCachedChargeState = false
    private var lastChargeFetchAt: Date = .distantPast
    private var lastLocationFetchAt: Date = .distantPast
    /// 주행 중 충전·위치를 새로 읽는 간격(초).
    private let slowCategoryInterval: TimeInterval = 15
    // 실내외 온도(climateState)·TPMS(tirePressureState)는 표시하는 화면이 없어 요청하지 않는다.
    // 기어·누적거리(lastKnownGear·lastKnownOdometerKm)는 주행 응답이 빠진 턴에도 유지한다.

    private func fetchDataWithFallbacks(_ vehicle: TeslaVehicle, attempt: Int) async throws -> (data: CarServer_VehicleData, driveStateFresh: Bool) {
        vehicle.flags = TeslaVehicle.defaultFlags
        var merged = CarServer_VehicleData()
        var succeeded: [String] = []
        // 이번 턴에 실제 BLE 응답을 받은 카테고리만(캐시 재사용 '유지' 제외, 0.7.125).
        // 캐시만으로 성공 처리하면 세션이 끊겨도 재연결이 돌지 않는다.
        var liveSucceeded: [String] = []
        var failed: [String] = []
        var lastError: Error?
        // 이번 턴에 차량의 driveState 응답이 실제로 왔는지(0.7.119).
        // 실패한 턴에서는 직전 유효 주행 상태를 유예 동안만 유지하고, 목적지 유무 판정에는 쓰지 않는다.
        var driveStateFresh = false

        // 주행 중에는 충전을 15초에 한 번만 새로 읽고, 그 사이에는 캐시를 쓴다.
        // 위치는 캐시하지 않는다. 15초 전 좌표를 매 턴 다시 싣으면 AppModel에서 폰 GPS를
        // 덮어써 단속카메라·경로 안내가 15초마다 끊기므로, 실제로 받아온 턴에만 싣고
        // 나머지 턴은 비워 AppModel이 폰 GPS로 채우게 한다.
        // 0.7.144: 주차(비주행) 중에는 예전처럼 매 턴(2초)마다 충전·위치까지 3종을 요청하지 않고
        // 기어 확인용 driveState만 2초마다, 충전은 10초·위치는 30초 간격으로 낮춘다.
        // (기어가 D/R로 바뀌면 isDrivingPoll이 바로 true가 돼 기존 주행 주기로 돌아간다)
        let now = Date()
        var refreshCharge: Bool
        var refreshLocation: Bool
        if isDrivingPoll {
            refreshCharge = !hasCachedChargeState || now.timeIntervalSince(lastChargeFetchAt) >= slowCategoryInterval
            refreshLocation = now.timeIntervalSince(lastLocationFetchAt) >= slowCategoryInterval
        } else {
            refreshCharge = !hasCachedChargeState || now.timeIntervalSince(lastChargeFetchAt) >= 10
            refreshLocation = now.timeIntervalSince(lastLocationFetchAt) >= 30
        }
        // 주행 중에는 느린 카테고리를 한 턴에 하나만 새로 읽는다. 충전+위치가 같은
        // 턴에 겹치면 순차 요청 2번만큼 주행 샘플이 늦어진다. 미뤄진 카테고리는
        // 다음 턴(0.2초 뒤)에 읽으므로 15초 간격은 사실상 그대로다.
        if isDrivingPoll, refreshCharge, refreshLocation {
            refreshLocation = false
        }

        // 주행(속도·기어·누적거리)을 먼저 읽어 주행 기록이 끊기지 않게 한다.
        do {
            let data = try await vehicleData(vehicle, charge: false, drive: true, location: false)
            if data.hasDriveState {
                merged.driveState = data.driveState
                driveStateFresh = true
            }
            succeeded.append("주행")
            liveSucceeded.append("주행")
        } catch {
            failed.append("주행")
            if let line = fieldProbe.failed(category: "DriveState") { log(line) }
            lastError = error
            log("데이터 요청 실패: 주행만, \(error.localizedDescription)")
            if Self.isSessionLossError(error) { throw error }
        }
        if refreshCharge {
            // 실패해도 다음 15초까지는 다시 밀어붙이지 않는다.
            lastChargeFetchAt = now
            do {
                let data = try await vehicleData(vehicle, charge: true, drive: false, location: false)
                if data.hasChargeState {
                    merged.chargeState = data.chargeState
                    cachedChargeState = data.chargeState
                    hasCachedChargeState = true
                } else if hasCachedChargeState {
                    // chargeState가 비어 온 턴에도 직전 충전 상태로 배터리·주행가능을 채운다.
                    merged.chargeState = cachedChargeState
                }
                succeeded.append("충전")
                liveSucceeded.append("충전")
            } catch {
                failed.append("충전")
                if let line = fieldProbe.failed(category: "ChargeState") { log(line) }
                lastError = error
                log("데이터 요청 실패: 충전만, \(error.localizedDescription)")
                if Self.isSessionLossError(error) { throw error }
            }
        } else if hasCachedChargeState {
            merged.chargeState = cachedChargeState
            succeeded.append("충전(유지)")
        }
        if refreshLocation {
            lastLocationFetchAt = now
            do {
                let data = try await vehicleData(vehicle, charge: false, drive: false, location: true)
                // 받아온 턴에만 위치를 싣는다(캐시 유지 없음). 나머지 턴은 폰 GPS가 채운다.
                if data.hasLocationState { merged.locationState = data.locationState }
                succeeded.append("위치")
                liveSucceeded.append("위치")
            } catch {
                failed.append("위치")
                if let line = fieldProbe.failed(category: "LocationState") { log(line) }
                lastError = error
                log("데이터 요청 실패: 위치만, \(error.localizedDescription)")
                if Self.isSessionLossError(error) { throw error }
            }
        }
        // 캐시('유지')만 남아 있어도 실제 BLE 응답이 하나도 없으면 실패로 던진다(0.7.125).
        // 그래야 connectionLoop의 failures가 누적되고 5회 후(또는 세션 단절 시 즉시) 재연결된다.
        guard !liveSucceeded.isEmpty else {
            throw lastError ?? NSError(domain: "TeslaBLELogger", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "차량 데이터 요청이 모두 실패했습니다"])
        }

        // 어떤 카테고리가 실제로 왔는지, 핵심 값이 있는지를 구성 변화 때만 남긴다.
        let sample = Self.sample(from: merged)
        let composition = "성공[\(succeeded.joined(separator: "+"))]"
            + (failed.isEmpty ? "" : " 실패[\(failed.joined(separator: "+"))]")
            + " 기어=\(sample.gear.label)"
            + " 속도=\(sample.speedKmh == nil ? "없음" : "있음")"
            + " 배터리=\(sample.batteryPercent == nil ? "없음" : "있음")"
            + " 누적거리=\(sample.odometerKm == nil ? "없음" : "있음")"
            + " 위치=\(sample.latitude == nil ? "없음" : "있음")"
        if composition != lastDataCompositionLog {
            lastDataCompositionLog = composition
            log("데이터 요청(카테고리 분리): \(composition)")
        }
        return (merged, driveStateFresh)
    }

    /// 카테고리 하나만 요청한다. 여러 개를 한 번에 실으면 응답 MTU 초과(fault 25).
    private func vehicleData(_ vehicle: TeslaVehicle, charge: Bool, drive: Bool, location: Bool) async throws -> CarServer_VehicleData {
        var action = CarServer_VehicleAction()
        var getData = CarServer_GetVehicleData()
        if charge { getData.getChargeState = CarServer_GetChargeState() }
        if drive { getData.getDriveState = CarServer_GetDriveState() }
        if location { getData.getLocationState = CarServer_GetLocationState() }
        action.getVehicleData = getData
        let response = try await vehicle.sendVehicleAction(action)
        guard case .vehicleData(let data) = response.responseMsg else {
            throw NSError(domain: "TeslaBLELogger", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "차량 데이터 응답 형식이 다릅니다"])
        }
        // 응답을 병합하기 전, 실제 수신한 데이터만 진단한다. 캐시값·인증 데이터·좌표·목적지는 기록하지 않는다.
        let category = drive ? "DriveState" : (location ? "LocationState" : "ChargeState")
        var blocks: [(String, Data)] = [
            ("response", response.unknownFields.data),
            ("vehicleData", data.unknownFields.data)
        ]
        if data.hasDriveState {
            blocks.append(("drive", data.driveState.unknownFields.data))
            blocks.append(("shift", data.driveState.shiftState.unknownFields.data))
        }
        if data.hasLocationState { blocks.append(("location", data.locationState.unknownFields.data)) }
        if data.hasChargeState { blocks.append(("charge", data.chargeState.unknownFields.data)) }
        let receivedRequestedState = drive ? data.hasDriveState : (location ? data.hasLocationState : data.hasChargeState)
        let speed = drive && data.hasDriveState ? Self.sample(from: data).speedKmh : nil
        if !receivedRequestedState, let line = fieldProbe.failed(category: category) { log(line) }
        if let line = fieldProbe.observe(category: receivedRequestedState ? category : category + "/partial",
                                         blocks: blocks, speedKmh: speed,
                                         camera: KakaoSafetyService.shared.alert) {
            log(line)
        }
        return data
    }

    private static func gear(from data: CarServer_VehicleData) -> Gear {
        let type = data.driveState.shiftState.type
        if case .p? = type { return .park }
        if case .r? = type { return .reverse }
        if case .n? = type { return .neutral }
        if case .d? = type { return .drive }
        return .unknown
    }

    private static func sample(from data: CarServer_VehicleData) -> VehicleSample {
        let drive = data.driveState
        let charge = data.chargeState
        let location = data.locationState

        // odometer는 1/100 마일 단위. km로 변환한다.
        var odometerKm: Double?
        if drive.optionalOdometerInHundredthsOfAMile != nil {
            odometerKm = Double(drive.odometerInHundredthsOfAMile) / 100.0 * 1.609344
        }
        // speed 단위는 proto에 명시가 없어 mph로 가정한다. TODO: 실차 확인.
        var speedKmh: Double?
        if drive.optionalSpeedFloat != nil {
            speedKmh = Double(drive.speedFloat) * 1.609344
        } else if drive.optionalSpeed != nil {
            speedKmh = Double(drive.speed) * 1.609344
        }
        // 차량 화면은 사용 가능 잔량(usableBatteryLevel)을 표시한다. 한파 등에 batteryLevel과
        // usableBatteryLevel이 2% 안팎 다를 수 있어, 오면 사용 가능 잔량을 우선한다(앱 28% vs 차량 26% 불일치).
        var battery: Int?
        if charge.optionalUsableBatteryLevel != nil {
            battery = Int(charge.usableBatteryLevel)
        } else if charge.optionalBatteryLevel != nil {
            battery = Int(charge.batteryLevel)
        }
        var latitude: Double?
        var longitude: Double?
        if location.optionalLatitude != nil, location.optionalLongitude != nil,
           location.latitude != 0 || location.longitude != 0 {
            latitude = Double(location.latitude)
            longitude = Double(location.longitude)
        }

        var rangeKm: Double?
        if charge.optionalBatteryRange != nil, charge.batteryRange > 0 {
            rangeKm = Double(charge.batteryRange) * 1.609344
        }

        // 실내·실외 온도 (°C). proto oneof라 optional이 nil이면 값이 오지 않은 것이다.
        var insideTempC: Double?
        var outsideTempC: Double?
        if data.hasClimateState {
            let climate = data.climateState
            if climate.optionalInsideTempCelsius != nil {
                insideTempC = Double(climate.insideTempCelsius)
            }
            if climate.optionalOutsideTempCelsius != nil {
                outsideTempC = Double(climate.outsideTempCelsius)
            }
        }
        // TPMS 4바퀴. proto 주석대로 bar 단위라 ×14.5037738 하여 psi 정수로 반올림한다.
        let barToPsi = 14.5037738
        var tireFL: Int?
        var tireFR: Int?
        var tireRL: Int?
        var tireRR: Int?
        if data.hasTirePressureState {
            let tire = data.tirePressureState
            if tire.optionalTpmsPressureFl != nil, tire.tpmsPressureFl > 0 {
                tireFL = Int((Double(tire.tpmsPressureFl) * barToPsi).rounded())
            }
            if tire.optionalTpmsPressureFr != nil, tire.tpmsPressureFr > 0 {
                tireFR = Int((Double(tire.tpmsPressureFr) * barToPsi).rounded())
            }
            if tire.optionalTpmsPressureRl != nil, tire.tpmsPressureRl > 0 {
                tireRL = Int((Double(tire.tpmsPressureRl) * barToPsi).rounded())
            }
            if tire.optionalTpmsPressureRr != nil, tire.tpmsPressureRr > 0 {
                tireRR = Int((Double(tire.tpmsPressureRr) * barToPsi).rounded())
            }
        }
        return VehicleSample(
            date: Date(),
            gear: gear(from: data),
            speedKmh: speedKmh,
            odometerKm: odometerKm,
            batteryPercent: battery,
            rangeKm: rangeKm,
            powerKw: drive.optionalPower != nil ? Int(drive.power) : nil,
            routeDestination: drive.optionalActiveRouteDestination != nil && !drive.activeRouteDestination.isEmpty ? drive.activeRouteDestination : nil,
            routeMinutesToArrival: drive.optionalActiveRouteMinutesToArrival != nil ? Double(drive.activeRouteMinutesToArrival) : nil,
            routeKmToArrival: drive.optionalActiveRouteMilesToArrival != nil ? Double(drive.activeRouteMilesToArrival) * 1.609344 : nil,
            routeEnergyAtArrival: drive.optionalActiveRouteEnergyAtArrival != nil ? Double(drive.activeRouteEnergyAtArrival) : nil,
            latitude: latitude,
            longitude: longitude,
            tirePressureFLPsi: tireFL,
            tirePressureFRPsi: tireFR,
            tirePressureRLPsi: tireRL,
            tirePressureRRPsi: tireRR,
            insideTempC: insideTempC,
            outsideTempC: outsideTempC
        )
    }
}
