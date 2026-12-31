@preconcurrency import CoreBluetooth
import Foundation
#if !COCOAPODS
import TeslaBLEKeyKitCore
#endif

public final class BLEConnection: NSObject, VehicleConnector, @unchecked Sendable {
    public static let vehicleServiceUUID = CBUUID(string: "00000211-b2d1-43f0-9b88-960cebf8b91e")
    public static let toVehicleCharacteristicUUID = CBUUID(string: "00000212-b2d1-43f0-9b88-960cebf8b91e")
    public static let fromVehicleCharacteristicUUID = CBUUID(string: "00000213-b2d1-43f0-9b88-960cebf8b91e")

    public var vin: String
    public let localName: String
    public let retryInterval: TimeInterval
    public let allowedLatency: TimeInterval
    // 공식 vehicle-command: BLE에서는 VCSEC/인포테인먼트 모두 AES-GCM 암호화 사용.
    // HMAC은 Fleet API용 평문 인증이라 BLE 데이터 조회가 fault 28로 거부될 수 있다.
    public let preferredAuthMethod: ConnectorAuthMethod = .aesGCM

    private let queue = DispatchQueue(label: "TeslaBLEKeyKit.BLEConnection")
    private var central: CBCentralManager?
    private var targetLocalName: String
    private var peripheral: CBPeripheral?
    private var txCharacteristic: CBCharacteristic?
    private var rxCharacteristic: CBCharacteristic?
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var connectID: UUID?
    private var writeID: UUID?
    private var sendInProgress = false
    private var writeContinuations: [CheckedContinuation<Void, Error>] = []
    private var framer = BLEFramer()
    private var blockLength = 20
    private var receiveContinuation: AsyncStream<Data>.Continuation?
    private var receiveStreamStorage: AsyncStream<Data>!
    /// 저장해 둔 페리페럴 UUID로 바로 연결을 시도하는 중인지와 세대 번호.
    /// 세대 번호가 바뀌면 이전 캐시 시도의 지연 폴백 타이머는 아무 일도 하지 않는다.
    private var cachedConnectActive = false
    private var cachedConnectGeneration = 0

    public init(
        vin: String,
        retryInterval: TimeInterval = 1,
        allowedLatency: TimeInterval = 4
    ) throws {
        self.vin = vin
        self.targetLocalName = try vehicleLocalName(forVIN: vin)
        self.localName = self.targetLocalName
        self.retryInterval = retryInterval
        self.allowedLatency = allowedLatency
        super.init()
        self.receiveStreamStorage = AsyncStream { [weak self] continuation in
            self?.queue.async {
                self?.receiveContinuation = continuation
            }
        }
    }

    public init(
        advertisement: VehicleAdvertisement,
        retryInterval: TimeInterval = 1,
        allowedLatency: TimeInterval = 4
    ) {
        self.vin = advertisement.localName
        self.localName = advertisement.localName
        self.targetLocalName = advertisement.localName
        self.retryInterval = retryInterval
        self.allowedLatency = allowedLatency
        super.init()
        self.receiveStreamStorage = AsyncStream { [weak self] continuation in
            self?.queue.async {
                self?.receiveContinuation = continuation
            }
        }
    }

    public init(
        localName: String,
        retryInterval: TimeInterval = 1,
        allowedLatency: TimeInterval = 4
    ) throws {
        guard localName.count == 18,
              localName.hasPrefix("S"),
              localName.hasSuffix("C") else {
            throw TeslaError.invalidVIN
        }
        self.vin = localName
        self.localName = localName
        self.targetLocalName = localName
        self.retryInterval = retryInterval
        self.allowedLatency = allowedLatency
        super.init()
        self.receiveStreamStorage = AsyncStream { [weak self] continuation in
            self?.queue.async {
                self?.receiveContinuation = continuation
            }
        }
    }

    public func connect(timeout: TimeInterval = 20) async throws {
        Log.info("Connecting to \(targetLocalName), timeout=\(timeout)s")
        let id = UUID()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                    self.queue.async {
                        guard self.connectContinuation == nil else {
                            continuation.resume(throwing: TeslaError.vehicleBusy); return
                        }
                        self.connectID = id
                        self.connectContinuation = continuation
                        self.queue.asyncAfter(deadline: .now() + max(0.1, timeout)) {
                            guard self.connectID == id else { return }
                            self.abortTransport(TeslaError.timeout)
                        }
                        if self.central == nil {
                            self.central = CBCentralManager(delegate: self, queue: self.queue)
                        } else if self.central?.state == .poweredOn {
                            self.beginConnect()
                        } else if let central = self.central {
                            self.handleCentralState(central.state)
                        }
                    }
                }
            } onCancel: {
                self.queue.async {
                    guard self.connectID == id else { return }
                    self.abortTransport(CancellationError())
                }
            }
            Log.info("Connected to \(targetLocalName)")
        } catch {
            Log.error("Connect failed for \(targetLocalName):", Log.errorSummary(error))
            throw error
        }
    }

    public func receiveMessages() -> AsyncStream<Data> {
        receiveStreamStorage
    }

    public func send(_ message: Data) async throws {
        Log.debug("TX \(Log.dataSummary(message)), blockLength=\(blockLength)")
        // Prevent interleaving chunks from two concurrent logical messages.
        let acquired = queue.sync { () -> Bool in
            guard !sendInProgress else { return false }
            sendInProgress = true
            return true
        }
        guard acquired else { throw TeslaError.vehicleBusy }
        defer { queue.sync { sendInProgress = false } }
        let framed = try BLEFramer.encode(message)
        var chunks: [Data] = []
        var offset = 0
        while offset < framed.count {
            let end = min(offset + blockLength, framed.count)
            chunks.append(Data(framed[framed.index(framed.startIndex, offsetBy: offset)..<framed.index(framed.startIndex, offsetBy: end)]))
            offset = end
        }

        for chunk in chunks {
            try await write(chunk)
        }
    }

    public func close() {
        Log.info("Closing BLE connection to \(targetLocalName)")
        queue.async {
            self.cachedConnectActive = false
            self.cachedConnectGeneration &+= 1
            self.central?.stopScan()
            if let peripheral = self.peripheral {
                self.central?.cancelPeripheralConnection(peripheral)
            }
            self.receiveContinuation?.finish()
            self.receiveContinuation = nil
            self.resumeConnect(with: TeslaError.notConnected)
            for continuation in self.writeContinuations {
                continuation.resume(throwing: TeslaError.notConnected)
            }
            self.writeContinuations.removeAll()
            self.writeID = nil
            self.peripheral = nil
            self.txCharacteristic = nil
            self.rxCharacteristic = nil
        }
    }

    /// A missing write acknowledgement must not leave a checked continuation hung.
    /// Retire the transport on timeout: CoreBluetooth callbacks have no request ID.
    private func write(_ chunk: Data) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                queue.async {
                    guard let peripheral = self.peripheral, let tx = self.txCharacteristic,
                          peripheral.state == .connected, self.writeContinuations.isEmpty else {
                        continuation.resume(throwing: TeslaError.notConnected)
                        return
                    }
                    self.writeID = id
                    self.writeContinuations.append(continuation)
                    self.queue.asyncAfter(deadline: .now() + max(1, self.allowedLatency)) {
                        guard self.writeID == id else { return }
                        Log.error("BLE write acknowledgement timeout; retiring transport")
                        self.abortTransport(TeslaError.notConnected)
                    }
                    peripheral.writeValue(chunk, for: tx, type: .withResponse)
                }
            }
        } onCancel: {
            self.queue.async {
                guard self.writeID == id else { return }
                self.abortTransport(CancellationError())
            }
        }
    }

    // Must execute on queue.
    private func abortTransport(_ error: Error) {
        cachedConnectActive = false
        cachedConnectGeneration &+= 1
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        framer = BLEFramer()
        writeID = nil
        resumeConnect(with: error)
        for continuation in writeContinuations { continuation.resume(throwing: error) }
        writeContinuations.removeAll()
        receiveContinuation?.finish()
        receiveContinuation = nil
    }

    private func startScan() {
        central?.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    /// 캐시한 페리페럴 UUID가 있으면 스캔을 기다리지 않고 바로 연결을 시도한다.
    /// 2.5초 안에 연결·특성이 준비되지 않거나 페리페럴을 못 찾으면 기존 스캔으로 폴백한다.
    private func beginConnect() {
        guard let central = self.central else { startScan(); return }
        guard let cached = Self.cachedPeripheralUUID(vin: vin),
              let uuid = UUID(uuidString: cached) else {
            startScan()
            return
        }
        var found = central.retrievePeripherals(withIdentifiers: [uuid]).first
        if found == nil {
            found = central.retrieveConnectedPeripherals(withServices: [Self.vehicleServiceUUID])
                .first { $0.identifier == uuid }
        }
        guard let peripheral = found else {
            Log.debug("Cached peripheral not found, scanning")
            startScan()
            return
        }
        Log.debug("Connecting directly to cached peripheral \(uuid.uuidString)")
        cachedConnectGeneration &+= 1
        let generation = cachedConnectGeneration
        cachedConnectActive = true
        self.peripheral = peripheral
        peripheral.delegate = self
        if peripheral.state == .connected {
            peripheral.discoverServices([Self.vehicleServiceUUID])
        } else {
            central.connect(peripheral, options: nil)
        }
        queue.asyncAfter(deadline: .now() + Self.cachedConnectTimeout) { [weak self] in
            guard let self, self.cachedConnectActive,
                  self.cachedConnectGeneration == generation,
                  self.connectContinuation != nil,
                  self.peripheral === peripheral else { return }
            Log.debug("Cached connect timed out, falling back to scan")
            self.cachedConnectActive = false
            self.central?.cancelPeripheralConnection(peripheral)
            self.peripheral = nil
            self.txCharacteristic = nil
            self.rxCharacteristic = nil
            self.framer = BLEFramer()
            self.startScan()
        }
    }

    /// 연결 핸드셰이크 중 실패를 처리한다. 캐시 연결 시도 중이면 오류로 끝내지 않고
    /// 스캔으로 폴백해 안정성을 유지한다.
    private func failConnect(with error: Error) {
        if cachedConnectActive {
            Log.debug("Cached connect failed, falling back to scan:", Log.errorSummary(error))
            cachedConnectActive = false
            cachedConnectGeneration &+= 1
            if let peripheral = self.peripheral {
                central?.cancelPeripheralConnection(peripheral)
            }
            peripheral = nil
            txCharacteristic = nil
            rxCharacteristic = nil
            framer = BLEFramer()
            startScan()
            return
        }
        resumeConnect(with: error)
    }

    /// 캐시 연결을 기다려 주는 시간. 지나면 즉시 스캔으로 폴백한다.
    private static let cachedConnectTimeout: TimeInterval = 2.5

    /// vin별로 마지막으로 연결에 성공한 페리페럴 UUID를 저장·조회한다.
    private static func peripheralUUIDKey(vin: String) -> String {
        "TeslaBLEKeyKit.peripheralUUID.\(vin.uppercased())"
    }

    private static func cachedPeripheralUUID(vin: String) -> String? {
        UserDefaults.standard.string(forKey: peripheralUUIDKey(vin: vin))
    }

    private func rememberPeripheral(_ peripheral: CBPeripheral) {
        UserDefaults.standard.set(peripheral.identifier.uuidString,
                                  forKey: Self.peripheralUUIDKey(vin: vin))
    }

    private func handleCentralState(_ state: CBManagerState) {
        Log.debug("Central state: \(state.rawValue)")
        switch state {
        case .poweredOn:
            beginConnect()
        case .unauthorized:
            resumeConnect(with: TeslaError.bluetoothUnauthorized)
        case .poweredOff:
            resumeConnect(with: TeslaError.bluetoothPoweredOff)
        case .unsupported:
            resumeConnect(with: TeslaError.bluetoothUnsupported)
        case .resetting, .unknown:
            break
        @unknown default:
            resumeConnect(with: TeslaError.bluetoothUnavailable)
        }
    }

    private func resumeConnect() {
        guard let continuation = connectContinuation else { return }
        connectContinuation = nil
        connectID = nil
        continuation.resume()
    }

    private func resumeConnect(with error: Error) {
        guard let continuation = connectContinuation else { return }
        connectContinuation = nil
        connectID = nil
        continuation.resume(throwing: error)
    }
}

extension BLEConnection: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        queue.async {
            guard self.connectContinuation != nil else { return }
            self.handleCentralState(central.state)
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        queue.async {
            let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
            guard self.connectContinuation != nil, self.peripheral == nil, localName == self.targetLocalName else { return }

            let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue ?? true
            Log.debug("Discovered \(localName ?? "nil"), RSSI=\(RSSI), connectable=\(connectable)")
            guard connectable else {
                Log.error("Device not connectable (max BLE connections exceeded)")
                self.resumeConnect(with: TeslaError.maxBLEConnectionsExceeded)
                return
            }

            central.stopScan()
            self.peripheral = peripheral
            peripheral.delegate = self
            central.connect(peripheral, options: nil)
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Log.debug("Peripheral connected, discovering services")
        queue.async {
            guard peripheral === self.peripheral else { return }
            // 연결에 성공한 페리페럴 UUID를 기억해 다음부터는 스캔을 건너뛴다.
            self.rememberPeripheral(peripheral)
            peripheral.discoverServices([Self.vehicleServiceUUID])
        }
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Log.error("Failed to connect peripheral:", error.map { Log.errorSummary($0) } ?? "unknown")
        queue.async {
            guard peripheral === self.peripheral else { return }
            self.failConnect(with: error ?? TeslaError.notConnected)
        }
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Log.info("Peripheral disconnected:", error.map { Log.errorSummary($0) } ?? "clean")
        queue.async {
            guard peripheral === self.peripheral else { return }
            for continuation in self.writeContinuations {
                continuation.resume(throwing: error ?? TeslaError.notConnected)
            }
            self.writeContinuations.removeAll()
            self.writeID = nil
            self.receiveContinuation?.finish()
            self.resumeConnect(with: error ?? TeslaError.notConnected)
        }
    }
}

extension BLEConnection: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        queue.async {
            guard peripheral === self.peripheral, self.connectContinuation != nil else { return }
            if let error {
                self.failConnect(with: error)
                return
            }
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.vehicleServiceUUID }) else {
                self.failConnect(with: TeslaError.missingCharacteristic)
                return
            }
            peripheral.discoverCharacteristics(
                [Self.toVehicleCharacteristicUUID, Self.fromVehicleCharacteristicUUID],
                for: service
            )
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        queue.async {
            guard peripheral === self.peripheral, self.connectContinuation != nil else { return }
            if let error {
                Log.error("Characteristic discovery failed:", Log.errorSummary(error))
                self.failConnect(with: error)
                return
            }
            for characteristic in service.characteristics ?? [] {
                if characteristic.uuid == Self.toVehicleCharacteristicUUID {
                    self.txCharacteristic = characteristic
                } else if characteristic.uuid == Self.fromVehicleCharacteristicUUID {
                    self.rxCharacteristic = characteristic
                }
            }
            guard let rx = self.rxCharacteristic, self.txCharacteristic != nil else {
                Log.error("Missing TX/RX characteristics")
                self.failConnect(with: TeslaError.missingCharacteristic)
                return
            }
            self.blockLength = max(1, min(peripheral.maximumWriteValueLength(for: .withResponse), BLEFramer.maximumMessageSize))
            Log.debug("Characteristics ready, blockLength=\(self.blockLength)")
            peripheral.setNotifyValue(true, for: rx)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        queue.async {
            guard peripheral === self.peripheral, self.connectContinuation != nil else { return }
            if let error {
                self.failConnect(with: error)
                return
            }
            guard characteristic.uuid == Self.fromVehicleCharacteristicUUID, characteristic.isNotifying else {
                self.failConnect(with: TeslaError.missingCharacteristic)
                return
            }
            // 캐시 연결이든 스캔 연결이든 핸드셰이크가 끝났으면 이제 정상 상태다.
            self.cachedConnectActive = false
            self.cachedConnectGeneration &+= 1
            self.rememberPeripheral(peripheral)
            self.resumeConnect()
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        queue.async {
            guard peripheral === self.peripheral, characteristic === self.txCharacteristic, !self.writeContinuations.isEmpty else { return }
            self.writeID = nil
            let continuation = self.writeContinuations.removeFirst()
            if let error {
                continuation.resume(throwing: error)
            } else {
                continuation.resume()
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        // CoreBluetooth reuses CBCharacteristic and may update its value before a
        // queued closure runs. Capture each notification immediately to preserve order.
        let notifiedValue = characteristic.value
        let notifiedAt = Date()
        let isRX = characteristic.uuid == Self.fromVehicleCharacteristicUUID
        queue.async {
            guard peripheral === self.peripheral, isRX else { return }
            guard error == nil, let value = notifiedValue else {
                if let error { Log.error("RX notification error:", Log.errorSummary(error)) }
                // A missing chunk may invalidate a partial frame; never splice it to the next message.
                self.framer = BLEFramer()
                return
            }
            do {
                let messages = try self.framer.receive(value, now: notifiedAt)
                for message in messages {
                    Log.debug("RX \(Log.dataSummary(message))")
                    self.receiveContinuation?.yield(message)
                }
            } catch {
                // 프레이밍 오류 하나로 수신 스트림을 끝내면 이후 모든 응답이 사라진다.
                // 버퍼만 리셋하고 다음 메시지를 계속 받는다.
                Log.error("Framer error (buffer reset, continuing):", Log.errorSummary(error))
                self.framer = BLEFramer()
            }
        }
    }
}
