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
    private var pollGeneration = UUID()
    private var shouldStayConnected = false

    private var logObserver: NSObjectProtocol?

    init() {
        // 라이브러리 내부 오류(복호화 실패, 응답 버려짐, 프레이밍 오류 등)를 앱 로그로 끌어온다.
        // 이전에는 이 오류들이 조용히 삼켜져서 타임아웃으로만 보였다.
        logObserver = NotificationCenter.default.addObserver(
            forName: .teslaBLEKeyLog, object: nil, queue: .main
        ) { [weak self] note in
            guard let message = note.userInfo?["message"] as? String else { return }
            // Keep faults and frame/auth diagnostics, not 5 high-volume lines per sample.
            // The summary records actual compressed/plain replies without packet bytes.
            Task { @MainActor in
                guard let self else { return }
                if message.contains("Inbound domain=infotainment"), message.contains("fault=0") {
                    // Normal inbound packets are counted after authentication only.
                } else if ["Process response failed", "dropped", "dropping", "parse inbound",
                           "Replayed", "Framer error", "Session info", "fault="].contains(where: { message.contains($0) }) {
                    self.log("[라이브러리] \(message)")
                }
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
            compressionRetryAt = .distantPast
            lastCompressionRequested = nil
            verifiedCompression = false
            lastDriveFailureAt = .distantPast
        }
        shouldStayConnected = true
        isIdleSleepPaused = false
        idleSleepPausedVIN = nil
        pollTask?.cancel()
        vehicle?.disconnect(); connection?.close()
        vehicle = nil; connection = nil
        pollGeneration = UUID()
        let generation = pollGeneration
        pollTask = Task { [weak self] in
            await self?.connectionLoop(vin: vin.uppercased(), generation: generation)
        }
    }

    func stopLogging() {
        shouldStayConnected = false
        isIdleSleepPaused = false
        idleSleepPausedVIN = nil
        pollGeneration = UUID()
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
        pollGeneration = UUID()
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
        pollGeneration = UUID()
        let generation = pollGeneration
        pollTask = Task { [weak self] in
            await self?.connectionLoop(vin: vin, generation: generation)
        }
    }

    /// 차를 깨운 뒤 다시 요청하기까지 기다리는 시간(예전 3초 → 1.5초).
    private static let wakeWaitNanoseconds: UInt64 = 1_500_000_000
    /// 차가 잠들어 있을 수 있는 첫 인포테인먼트 세션 시도는 짧게 끊는다.
    /// (차가 이미 깨워져 있으면 바로 성공하고, 아니면 빨리 wake로 넘어간다)
    private static let firstSessionAttemptTimeout: TimeInterval = 4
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

    private func connectionLoop(vin: String, generation: UUID) async {
        while pollGeneration == generation, shouldStayConnected, !Task.isCancelled, !isIdleSleepPaused {
            do {
                status = .connecting
                let connection = try BLEConnection(vin: vin)
                self.connection = connection
                try await connection.connect(timeout: 20)
                guard pollGeneration == generation, !Task.isCancelled else { connection.close(); return }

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
                guard pollGeneration == generation, !Task.isCancelled else { vehicle.disconnect(); connection.close(); return }
                status = .info("1/5 블루투스 연결됨, 보안 세션 시작 중"); log("BLE 연결 성공, VCSEC 세션 시작")
                try await vehicle.startVCSECSession()
                try Task.checkCancellation()
                status = .info("2/5 보안 세션 됨, 차량 상태 확인 중"); log("VCSEC 세션 성공, 차량 상태 요청")
                do { _ = try await vehicle.vehicleStatus(); log("차량 상태 응답 성공") }
                catch { log("차량 상태 응답 실패(계속 진행): \(error.localizedDescription)") }

                try Task.checkCancellation()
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
                try Task.checkCancellation()
                status = .info("4/5 세션 됨, 데이터 요청 중")
                log("인포테인먼트 세션 성공")
                do { _ = try await vehicle.ping(); log("ping 성공") }
                catch { log("ping 실패: \(error.localizedDescription)") }
                try Task.checkCancellation()
                status = .connected

                // 새 세션은 전체 카테고리를 한 번씩 읽으며 시작한다(캐시 초기화).
                isDrivingPoll = false
                hasCachedChargeState = false
                fieldProbe.reset()
                resetKnownBatteryCache()
                lastChargeFetchAt = .distantPast
                lastLocationFetchAt = .distantPast
                pendingLocation = nil
                selectedLocationDate = nil
                lastExtraProbeAt = .distantPast
                lastExtraGUIProbeAt = .distantPast
                lastExtraConfigProbeAt = .distantPast
                extraProbeWasEnabled = false
                extraProbeFailures.removeAll()
                extraProbeRetryAt.removeAll()
                // Keep a plain-response cooldown across reconnects for the same car.
                compressionFailures = 0
                driveTiming = BLERecoveryPolicy.DriveTiming()
                driveResponseSeconds = 0
                driveResponseMax = 0
                driveTimeouts = 0
                pollingCooldownUntil = .distantPast
                compressedReplies = 0
                plainReplies = 0
                driveSuccesses = 0
                driveFailures = 0
                priorityRetrySuccesses = 0
                priorityRetryFailures = 0
                suppressedDuplicateRequests = 0
                fieldCompareGapCount = 0
                driveTimeoutStreak = 0
                lastPollSummaryAt = Date()

                var failures = 0
                var receivedDrive = false
                var consecutiveDriveSuccesses = 0
                while pollGeneration == generation, shouldStayConnected, !Task.isCancelled, !isIdleSleepPaused {
                    if destinationCommandPending {
                        try await Task.sleep(nanoseconds: 100_000_000)
                        continue
                    }
                    let turnStartedAt = Date()
                    do {
                        let fetched = try await fetchDrive(vehicle)
                        receivedDrive = true
                        if failures > 0 { log("데이터 조회 성공 (재시도 \(failures)회 후)") }
                        failures = 0
                        consecutiveDriveSuccesses = min(2, consecutiveDriveSuccesses + 1)
                        status = .connected
                        // 응답에서 기어·누적거리가 빠졌거나 주행 요청이 한 턴 실패해도
                        // 직전에 확인한 값이 화면에서 사라지지 않게 캐시로 채운다.
                        let sample = sampleWithKnownDriveCache(from: fetched.data,
                                                               driveStateFresh: fetched.driveStateFresh)
                        // 다음 턴부터는 이번에 읽은 기어 상태에 맞춰 요청 묶음과 간격을 고른다.
                        // N단·속도가 있는 unknown도 빠르게 읽어 기어 전환을 놓치지 않는다.
                        isDrivingPoll = sample.gear.isDriving || sample.gear == .neutral
                            || (sample.gear == .unknown && (sample.speedKmh ?? 0) > 1)
                        guard !Task.isCancelled, shouldStayConnected, self.vehicle === vehicle else { break }
                        onSample?(sample)
                        // The sample has already reached UI/recorder before the optional query.
                        // Do not run a secondary query if navigation is waiting.
                        if !destinationCommandPending, BLERecoveryPolicy.auxiliaryAllowed(
                            consecutiveDriveSuccesses: consecutiveDriveSuccesses) {
                            try await fetchOneAuxiliary(vehicle, sample: sample, turnStartedAt: turnStartedAt,
                                                        consecutiveDriveSuccesses: consecutiveDriveSuccesses)
                        }
                        logPollSummaryIfNeeded()
                        // 주행 기본 0.65초, 오류 후 0.85초. 응답 직후에도 최소 0.12초
                        // 간격을 보장해 연속 요청이 차량 수신부를 밀어붙이지 않도록 한다.
                        let turnElapsed = Date().timeIntervalSince(turnStartedAt)
                        if isDrivingPoll, turnElapsed > 1,
                           lastSlowTurnLogAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
                            lastSlowTurnLogAt = Date()
                            log("진단: BLE 폴링 턴이 느림 \(String(format: "%.1f", turnElapsed))초 (주행 목표 0.65~0.85초)")
                        }
                        let remaining = BLERecoveryPolicy.remainingDelay(turnSeconds: turnElapsed,
                            driving: isDrivingPoll, recovering: Date() < pollingCooldownUntil)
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
                        consecutiveDriveSuccesses = 0
                        lastDriveFailureAt = Date()
                        pollingCooldownUntil = Date().addingTimeInterval(30)
                        logPollSummaryIfNeeded()
                        // Maintain last verified driving context across retries; do not let
                        // timeouts masquerade as a gear change or slow recovery to parking cadence.
                        let limit = BLERecoveryPolicy.failureLimit(hadDriveSample: receivedDrive, driving: isDrivingPoll)
                        // 첫 데이터 요청이 슬립/무응답으로 실패했으면 이때 한 번 깨운다.
                        if !receivedDrive, !wakeRetried, Self.isWakeRetryableError(error) {
                            wakeRetried = true
                            log("첫 데이터 요청 실패(슬립 추정): \(error.localizedDescription) · wake 후 재시도")
                            try? await vehicle.wakeVehicle()
                            try await Task.sleep(nanoseconds: Self.wakeWaitNanoseconds)
                            failures = 0
                            continue
                        }
                        if failures >= limit {
                            logPollSummaryIfNeeded(force: true)
                            log("진단: BLE 연속 조회 실패 \(failures)/\(limit) · 세션 복구")
                            throw error
                        }
                        log("데이터 조회 실패 \(failures)/\(limit): \(error.localizedDescription)")
                        status = .failed("데이터 조회 재시도 중 (\(failures)/\(limit)): \(error.localizedDescription)")
                        let retryDelay = BLERecoveryPolicy.retryDelay(driving: isDrivingPoll,
                            timeout: (error as? TeslaError) == .timeout, failures: failures)
                        try await Task.sleep(nanoseconds: UInt64(retryDelay * 1_000_000_000))
                    }
                }
            } catch {
                guard pollGeneration == generation else { return }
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
        guard pollGeneration == generation else { return }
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
    private var lastKnownGearAt: Date?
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
    /// fault 25(응답 MTU 초과 등)로 `주행` 카테고리 요청만 실패한 턴에는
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
        lastKnownGearAt = nil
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
        sample.locationDate = selectedLocationDate
        sample.driveStateFresh = driveStateFresh
        sample.gearFresh = driveStateFresh && sample.gear != .unknown
        let now = Date()
        if driveStateFresh {
            if sample.speedKmh != nil || sample.gear != .unknown { lastValidDriveAt = now }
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
        // Some responses carry energy-at-arrival even after the destination
        // disappears. Do not expose that orphan value as an active prediction.
        if (sample.routeDestination ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sample.routeEnergyAtArrival = nil
        }
        if sample.gear == .unknown {
            if let lastKnownGearAt, now.timeIntervalSince(lastKnownGearAt) <= 3 { sample.gear = lastKnownGear }
        } else {
            lastKnownGear = sample.gear
            lastKnownGearAt = now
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
    func sendDestination(vin: String, place: DestinationPlace, requireConnected: Bool = false) async throws {
        let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = NavigationActionEncoder.waypointsLocation(
            name: name, latitude: place.latitude, longitude: place.longitude)
        let label = "location:위도|경도|이름(field 90)"
        // 어떤 주소가 실제로 나갔는지 로그에 남긴다. 저장된 주소가 엉뚱한 값이면 여기서 보인다.
        log("목적지 BLE 전송 시작: \(place.name) · \(place.address) · \(label), payload \(payload.count)B")
        try await transmitDestination(payload: payload, label: label, vin: vin,
                                      requireConnected: requireConnected)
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
    private func transmitDestination(payload: Data, label: String, vin: String,
                                     requireConnected: Bool = false) async throws {
        try Task.checkCancellation()
        if requireConnected, status != .connected { throw TeslaError.notConnected }
        if let vehicle {
            guard !destinationCommandPending else { throw TeslaError.vehicleBusy }
            destinationCommandPending = true
            defer { destinationCommandPending = false }
            // Do not interleave chunks of two BLE messages or misroute responses.
            while pollingRequestInFlight {
                try Task.checkCancellation()
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            try Task.checkCancellation()
            guard self.vehicle === vehicle else { throw TeslaError.notConnected }
            if requireConnected, status != .connected { throw TeslaError.notConnected }
            vehicle.flags = TeslaVehicle.defaultFlags
            try await send(payload, label: label, using: vehicle)
            return
        }
        if requireConnected { throw TeslaError.notConnected }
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

    private var fieldProbe = BLEFieldProbe()
    func markProfileObservation(_ label: String) {
        log(fieldProbe.markProfile(label))
    }
    private var isDrivingPoll = false
    private var cachedChargeState = CarServer_ChargeState()
    private var hasCachedChargeState = false
    private var lastChargeFetchAt: Date = .distantPast
    private var lastLocationFetchAt: Date = .distantPast
    private var selectedLocationDate: Date?
    private var pendingLocation: (state: CarServer_LocationState, date: Date)?
    private var destinationCommandPending = false
    private var pollingVehicle: TeslaVehicle?
    private var pollingRequestInFlight: Bool { pollingVehicle != nil && pollingVehicle === vehicle }
    private var driveTiming = BLERecoveryPolicy.DriveTiming()
    private var driveTimeout: TimeInterval { driveTiming.timeout }
    private var driveResponseSeconds: TimeInterval = 0
    private var driveResponseMax: TimeInterval = 0
    private var driveTimeouts = 0
    private var verifiedCompression = false
    private var pollingCooldownUntil = Date.distantPast
    private var lastDriveFailureAt = Date.distantPast
    private var compressionRetryAt: Date = .distantPast
    private var compressionFailures = 0
    private var compressedReplies = 0
    private var plainReplies = 0
    private var driveSuccesses = 0
    private var driveFailures = 0
    private var lastPollSummaryAt = Date()
    private var lastCompressionRequested: Bool?
    /// Single in-flight gate for vehicle data reads (0.8.51).
    private var readGate = BLERecoveryPolicy.ReadGate()
    private var suppressedDuplicateRequests = 0
    private var priorityRetrySuccesses = 0
    private var priorityRetryFailures = 0
    private var driveTimeoutStreak = 0
    private var fieldCompareGapCount = 0

    private var compressionEnabled: Bool {
        UserDefaults.standard.object(forKey: "bleTelemetryCompression") as? Bool ?? true
    }

    private func logPollSummaryIfNeeded(force: Bool = false) {
        let now = Date()
        guard driveSuccesses + driveFailures > 0,
              force || now.timeIntervalSince(lastPollSummaryAt) >= 30 else { return }
        let label = force ? "세션 복구 직전" : "30초"
        let avg = driveSuccesses > 0 ? driveResponseSeconds / Double(driveSuccesses) : 0
        log("진단: BLE \(label) · 요청 성공 \(driveSuccesses) / 실패 \(driveFailures)(timeout \(driveTimeouts)) · 응답 평균/최대 \(String(format: "%.2f", avg))/\(String(format: "%.2f", driveResponseMax))초 · 우선 재시도 성공 \(priorityRetrySuccesses) / 실패 \(priorityRetryFailures) · 중복 억제 \(suppressedDuplicateRequests)회 · zlib \(compressedReplies) / 일반 \(plainReplies) · 주행 timeout \(String(format: "%.1f", driveTimeout))초 · 탐색 필드 비교 불가 \(fieldCompareGapCount)건(BLE 요청 실패 아님)")
        driveSuccesses = 0; driveFailures = 0
        compressedReplies = 0; plainReplies = 0
        driveResponseSeconds = 0; driveResponseMax = 0; driveTimeouts = 0
        priorityRetrySuccesses = 0; priorityRetryFailures = 0
        suppressedDuplicateRequests = 0; fieldCompareGapCount = 0
        lastPollSummaryAt = now
    }

    /// Read drive data first. A secondary category can never masquerade as a fresh driving sample.
    /// A single timeout gets one immediate DriveState retry on the same session,
    /// without tearing down the connection or widening the deadline.
    private func fetchDrive(_ vehicle: TeslaVehicle) async throws -> (data: CarServer_VehicleData, driveStateFresh: Bool) {
        let enabled = compressionEnabled
        if lastCompressionRequested != enabled {
            lastCompressionRequested = enabled
            compressionRetryAt = .distantPast
            compressionFailures = 0
            verifiedCompression = false
            log("진단: BLE zlib 압축 요청 \(enabled ? "ON" : "OFF")")
        }
        var attempt = 0
        while true {
            attempt += 1
            let compress = enabled && Date() >= compressionRetryAt
            let started = ProcessInfo.processInfo.systemUptime
            do {
                let reply = try await vehicleData(vehicle, charge: false, drive: true, location: false,
                                                 compress: compress, timeout: driveTimeout)
                var data = reply.data
                // From a recent, successful auxiliary query only; never re-use old coordinates.
                if hasCachedChargeState { data.chargeState = cachedChargeState }
                selectedLocationDate = data.hasLocationState ? Date() : nil
                if let pendingLocation, Date().timeIntervalSince(pendingLocation.date) < 2.5 {
                    data.locationState = pendingLocation.state
                    selectedLocationDate = pendingLocation.date
                }
                pendingLocation = nil
                driveSuccesses += 1
                let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started)
                driveResponseSeconds += elapsed
                driveResponseMax = max(driveResponseMax, elapsed)
                driveTiming.succeeded(seconds: elapsed, driving: isDrivingPoll)
                driveTimeoutStreak = 0
                if attempt > 1 {
                    priorityRetrySuccesses += 1
                    log("데이터 요청 우선 재시도 성공: DriveState · 경과 \(String(format: "%.2f", elapsed))초")
                }
                if compress {
                    compressionFailures = 0
                    if reply.compressed { verifiedCompression = true }
                }
                return (data, true)
            } catch {
                guard !Task.isCancelled else { throw CancellationError() }
                driveFailures += 1
                let timedOut = (error as? TeslaError) == .timeout
                driveTimeoutStreak = timedOut ? driveTimeoutStreak + 1 : 0
                driveTiming.failed(isTimeout: timedOut, consecutiveFailures: driveTimeoutStreak)
                if timedOut { driveTimeouts += 1 }
                if let line = fieldProbe.failed(category: "DriveState") {
                    log(line)
                    fieldCompareGapCount += 1
                }
                if let teslaError = error as? TeslaError {
                    if compress {
                        // Older firmware can reject experimental flags or silently ignore a request.
                        // Explicit unsupported faults switch to plain; after two consecutive timeouts
                        // try plain for 30s only if compression has not already been verified.
                        // A generic timeout on a known-working format does not imply rejection.
                        let rejected: Bool
                        if case .protocolFault(let code) = teslaError { rejected = [9, 10, 13].contains(code) }
                        else { rejected = false }
                        if teslaError == .timeout { compressionFailures += 1 } else { compressionFailures = 0 }
                        let decodeFailed: Bool
                        if case .malformedResponse(let details) = teslaError { decodeFailed = details.contains("zlib decode failed") }
                        else { decodeFailed = false }
                        if BLERecoveryPolicy.shouldUsePlain(rejected: rejected, decodeFailed: decodeFailed,
                                                            consecutiveCompressedTimeouts: compressionFailures,
                                                            verifiedCompression: verifiedCompression) {
                            verifiedCompression = false
                            compressionRetryAt = Date().addingTimeInterval(30)
                            compressionFailures = 0
                            log("진단: BLE 압축 응답 미확인/해석 실패 · 30초간 일반 응답으로 전환")
                        }
                    }
                }
                let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started)
                if attempt == 1, BLERecoveryPolicy.immediateDriveRetry(isTimeout: timedOut,
                                                                        consecutiveTimeouts: driveTimeoutStreak) {
                    log("데이터 요청 실패: 주행만(DriveState) · timeout=\(timedOut) · 경과 \(String(format: "%.2f", elapsed))초 · 같은 세션 우선 재시도 1회")
                    continue
                }
                if attempt > 1 {
                    priorityRetryFailures += 1
                    log("데이터 요청 우선 재시도 실패: DriveState · timeout=\(timedOut) · 연속 timeout \(driveTimeoutStreak)회 · 경과 \(String(format: "%.2f", elapsed))초")
                } else {
                    log("데이터 요청 실패: 주행만(DriveState) · timeout=\(timedOut) · 연속 timeout \(driveTimeoutStreak)회 · 경과 \(String(format: "%.2f", elapsed))초")
                }
                throw error
            }
        }
    }

    /// Serial secondary read after publishing drive, at most one per turn.
    /// A failure is not a failed drive sample; do not retry it before its next interval.
    private var lastExtraProbeAt = Date.distantPast
    private var lastExtraGUIProbeAt = Date.distantPast
    private var lastExtraConfigProbeAt = Date.distantPast
    private var extraProbeWasEnabled = false
    private var extraProbeFailures: [String: Int] = [:]
    private var extraProbeRetryAt: [String: Date] = [:]

    private func fetchOneAuxiliary(_ vehicle: TeslaVehicle, sample: VehicleSample, turnStartedAt: Date,
                                   consecutiveDriveSuccesses: Int) async throws {
        let now = Date()
        let probeEnabled = UserDefaults.standard.bool(forKey: "bleExtendedProbe")
        if probeEnabled != extraProbeWasEnabled {
            extraProbeWasEnabled = probeEnabled
            extraProbeFailures.removeAll()
            extraProbeRetryAt.removeAll()
            lastExtraProbeAt = .distantPast
            lastExtraGUIProbeAt = .distantPast
            lastExtraConfigProbeAt = .distantPast
            log("진단: BLE 프로필 자동 탐색 \(probeEnabled ? "ON" : "OFF")")
        }
        let chargeInterval: TimeInterval = isDrivingPoll ? 15 : 10
        let locationInterval: TimeInterval = isDrivingPoll ? 8 : 30
        let chargeDue = now.timeIntervalSince(lastChargeFetchAt) >= chargeInterval
        let locationDue = now.timeIntervalSince(lastLocationFetchAt) >= locationInterval
        // DriveState is always read first in a turn; one auxiliary follows,
        // oldest overdue first, so charge and location are scheduled fairly.
        let chargeAge = now.timeIntervalSince(lastChargeFetchAt)
        let locationAge = now.timeIntervalSince(lastLocationFetchAt)
        let plan = BLERecoveryPolicy.turnReadPlan(chargeDue: chargeDue, locationDue: locationDue,
                                                  chargeAge: chargeAge, locationAge: locationAge)
        guard let auxiliary = plan.dropFirst().first else {
            // Opt-in read-only probe: fresh P or D; never compete with overdue charge/location.
            let parked = sample.gear == .park && sample.speedKmh.map { $0 >= 0 && $0 < 1 } == true
            let driving = sample.gear == .drive
            if probeEnabled, sample.driveStateFresh, sample.gearFresh, parked || driving,
               lastKnownGearAt.map({ now.timeIntervalSince($0) >= 0 && now.timeIntervalSince($0) < 1 }) == true,
               !destinationCommandPending,
               BLERecoveryPolicy.optionalProbeAllowed(secondsSinceFailure: now.timeIntervalSince(lastDriveFailureAt),
                                                     driveTurnSeconds: now.timeIntervalSince(turnStartedAt), driving: driving),
               now.timeIntervalSince(lastExtraProbeAt) >= (driving ? 6 : 8) {
                try await fetchExtraProbe(vehicle, now: now, driving: driving)
            }
            return
        }
        // Oldest overdue wins, with a bounded defer during primary recovery.
        let charge = auxiliary == .charge
        let age = charge ? chargeAge : locationAge
        let interval = charge ? chargeInterval : locationInterval
        guard BLERecoveryPolicy.auxiliaryAllowed(consecutiveDriveSuccesses: consecutiveDriveSuccesses,
            secondsSinceFailure: now.timeIntervalSince(lastDriveFailureAt),
            driveTurnSeconds: now.timeIntervalSince(turnStartedAt), driving: isDrivingPoll,
            overdue: age >= interval * 2) else { return }
        if isDrivingPoll {
            try await Task.sleep(nanoseconds: UInt64(BLERecoveryPolicy.auxiliaryQuietSeconds * 1_000_000_000))
        }
        guard !destinationCommandPending, self.vehicle === vehicle else { return }
        if charge { lastChargeFetchAt = Date() } else { lastLocationFetchAt = Date() }
        let category = auxiliary.rawValue
        do {
            let reply = try await vehicleData(vehicle, charge: charge, drive: false, location: !charge,
                                             compress: compressionEnabled && now >= compressionRetryAt,
                                             timeout: 1.8)
            let data = reply.data
            if charge {
                cachedChargeState = data.chargeState
                hasCachedChargeState = true
            } else {
                pendingLocation = (data.locationState, Date())
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if Self.isSessionLossError(error) { throw error }
            if let line = fieldProbe.failed(category: category) {
                log(line)
                fieldCompareGapCount += 1
            }
            log("보조 데이터 요청 실패(주행 반영 완료): \(category) · \(error.localizedDescription)")
        }
    }

    private func fetchExtraProbe(_ vehicle: TeslaVehicle, now: Date, driving: Bool) async throws {
        guard !destinationCommandPending, self.vehicle === vehicle else { return }
        // Each allowlisted category has its own backoff; a GUI timeout cannot
        // permanently suppress configuration observations. No extra command retries.
        let guiDue = now.timeIntervalSince(lastExtraGUIProbeAt) >= 8 && now >= (extraProbeRetryAt["GuiSettings"] ?? .distantPast)
        let configDue = now.timeIntervalSince(lastExtraConfigProbeAt) >= 20 && now >= (extraProbeRetryAt["VehicleConfig"] ?? .distantPast)
        guard guiDue || configDue else { return }
        let field: UInt8 = configDue && (!guiDue || lastExtraGUIProbeAt != .distantPast) ? 6 : 1
        if driving {
            try await Task.sleep(nanoseconds: UInt64(BLERecoveryPolicy.auxiliaryQuietSeconds * 1_000_000_000))
        }
        guard !destinationCommandPending, self.vehicle === vehicle else { return }
        guard readGate.begin(.probe) else {
            suppressedDuplicateRequests += 1
            return
        }
        lastExtraProbeAt = now
        if field == 6 { lastExtraConfigProbeAt = now } else { lastExtraGUIProbeAt = now }
        let category = field == 1 ? "GuiSettings" : "VehicleConfig"
        pollingVehicle = vehicle
        defer {
            readGate.end(.probe)
            if pollingVehicle === vehicle { pollingVehicle = nil }
        }
        do {
            let reply = try await vehicle.probeVehicleDataCategory(field,
                responseFlags: compressionEnabled && now >= compressionRetryAt
                    ? TeslaVehicle.compressedTelemetryFlags : TeslaVehicle.defaultFlags, timeout: driving ? 1.2 : 1.8)
            try Task.checkCancellation()
            guard case .vehicleData(let data) = reply.response.responseMsg else {
                throw TeslaError.malformedResponse("missing probe data")
            }
            // Decode only the shape and changes of unknown nested blocks. No raw config values.
            let outer = BLEWireFields.decode(data.unknownFields.data) ?? []
            var blocks: [(String, Data)] = [("response", reply.response.unknownFields.data),
                                              ("vehicleData", data.unknownFields.data)]
            for f in outer {
                if case .bytes(let bytes) = f.value { blocks.append(("extra" + String(f.number), bytes)) }
            }
            guard blocks.count > 2 || outer.contains(where: { $0.number != 999 }) ||
                    !reply.response.unknownFields.data.isEmpty else {
                throw TeslaError.malformedResponse("probe response without additional fields")
            }
            extraProbeFailures[category] = 0
            extraProbeRetryAt.removeValue(forKey: category)
            if let line = fieldProbe.observe(category: category, blocks: blocks, speedKmh: nil, camera: KakaoSafetyService.shared.alert, profileTracking: true) { log(line) }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if Self.isSessionLossError(error) { throw error }
            let failures = min(3, (extraProbeFailures[category] ?? 0) + 1)
            extraProbeFailures[category] = failures
            let delay = BLERecoveryPolicy.optionalProbeRetryDelay(failures: failures)
            extraProbeRetryAt[category] = Date().addingTimeInterval(delay)
            if fieldProbe.failed(category: category, now: now) != nil { fieldCompareGapCount += 1 }
            log("진단: BLE 추가 탐색 " + category + " 응답 미확인 · " + String(Int(delay)) + "초 후 재탐색")
        }
    }

    /// 카테고리 하나만 요청한다. 여러 개를 한 번에 실으면 응답 MTU 초과(fault 25).
    /// Reads are serialized by `readGate` (single in-flight) and each attempt
    /// logs latency and a timeout flag.
    private func vehicleData(_ vehicle: TeslaVehicle, charge: Bool, drive: Bool, location: Bool,
                             compress: Bool, timeout: TimeInterval) async throws -> (data: CarServer_VehicleData, compressed: Bool) {
        try Task.checkCancellation()
        guard self.vehicle === vehicle else { throw TeslaError.notConnected }
        let category: BLERecoveryPolicy.ReadCategory = drive ? .drive : (location ? .location : .charge)
        try await waitForReadSlot(vehicle, category: category)
        guard readGate.begin(category) else {
            suppressedDuplicateRequests += 1
            log("진단: BLE 중복 요청 억제 · \(category.rawValue) · 집계 \(suppressedDuplicateRequests)회")
            throw TeslaError.vehicleBusy
        }
        pollingVehicle = vehicle
        defer {
            readGate.end(category)
            if pollingVehicle === vehicle { pollingVehicle = nil }
        }
        var action = CarServer_VehicleAction()
        var getData = CarServer_GetVehicleData()
        if charge { getData.getChargeState = CarServer_GetChargeState() }
        if drive { getData.getDriveState = CarServer_GetDriveState() }
        if location { getData.getLocationState = CarServer_GetLocationState() }
        action.getVehicleData = getData
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let reply = try await vehicle.sendTelemetryAction(action,
                responseFlags: compress ? TeslaVehicle.compressedTelemetryFlags : TeslaVehicle.defaultFlags,
                timeout: timeout)
            let response = reply.response
            try Task.checkCancellation()
            guard case .vehicleData(let data) = response.responseMsg else {
                throw NSError(domain: "TeslaBLELogger", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "차량 데이터 응답 형식이 다릅니다"])
            }
            // 응답을 병합하기 전, 실제 수신한 데이터만 진단한다. 캐시값·인증 데이터·좌표·목적지는 기록하지 않는다.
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
            // Reuse the lightweight speed read; do not decode the FSD payload twice per poll.
            let speed = drive && data.hasDriveState ? Self.driveSpeedKmh(data.driveState) : nil
            guard receivedRequestedState else {
                throw TeslaError.malformedResponse("missing requested \(category.rawValue)")
            }
            if let line = fieldProbe.observe(category: category.rawValue,
                                             blocks: blocks, speedKmh: speed,
                                             camera: KakaoSafetyService.shared.alert,
                                             profileTracking: drive && UserDefaults.standard.bool(forKey: "bleExtendedProbe")) {
                log(line)
            }
            if reply.compressed { compressedReplies += 1 } else { plainReplies += 1 }
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started)
            log("[BLE 요청] \(category.rawValue) 성공 latency=\(String(format: "%.2f", elapsed))초 timeout=false")
            return (data, reply.compressed)
        } catch {
            if error is CancellationError { throw error }
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started)
            let timedOut = (error as? TeslaError) == .timeout
            log("[BLE 요청] \(category.rawValue) 실패 latency=\(String(format: "%.2f", elapsed))초 timeout=\(timedOut)")
            throw error
        }
    }

    /// Single in-flight serialization: wait for an existing read (the serial
    /// polling loop should never overlap) instead of overlapping requests.
    private func waitForReadSlot(_ vehicle: TeslaVehicle, category: BLERecoveryPolicy.ReadCategory) async throws {
        guard pollingRequestInFlight, pollingVehicle === vehicle else { return }
        suppressedDuplicateRequests += 1
        let waitedAt = ProcessInfo.processInfo.systemUptime
        while pollingRequestInFlight, pollingVehicle === vehicle {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        let waited = max(0, ProcessInfo.processInfo.systemUptime - waitedAt)
        log("진단: BLE 중복 요청 대기 \(String(format: "%.2f", waited))초 · \(category.rawValue) · 집계 \(suppressedDuplicateRequests)회")
    }

    private static func gear(from data: CarServer_VehicleData) -> Gear {
        let type = data.driveState.shiftState.type
        if case .p? = type { return .park }
        if case .r? = type { return .reverse }
        if case .n? = type { return .neutral }
        if case .d? = type { return .drive }
        return .unknown
    }

    private static func driveSpeedKmh(_ drive: CarServer_DriveState) -> Double? {
        if drive.optionalSpeedFloat != nil { return Double(drive.speedFloat) * 1.609344 }
        if drive.optionalSpeed != nil { return Double(drive.speed) * 1.609344 }
        return nil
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
        let speedKmh = driveSpeedKmh(drive)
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

        let highPrecision = data.hasLocationState ? BLELocationFix.decode(location.unknownFields.data) : nil
        if let highPrecision {
            latitude = highPrecision.latitude
            longitude = highPrecision.longitude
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
            locationAccuracyM: highPrecision?.accuracyM,
            locationSource: highPrecision?.source,
            tirePressureFLPsi: tireFL,
            tirePressureFRPsi: tireFR,
            tirePressureRLPsi: tireRL,
            tirePressureRRPsi: tireRR,
            insideTempC: insideTempC,
            outsideTempC: outsideTempC,
            fsd: data.hasDriveState
                ? FSDBLEState.decode(drive.unknownFields.data) : nil
        )
    }
}

