import CoreBluetooth
import Foundation

struct DiscoveredDevice: Identifiable, Hashable {
    let id: UUID
    var name: String
    var rssi: Int
    var likelyOBD: Bool
    var hasName: Bool
    var lastSeen: Date
}

enum BLEEvent {
    case poweredOff
    case unauthorized
    case unsupported
    case poweredOn
    case disconnected(String?)
}

enum BLEError: LocalizedError {
    case bluetoothOff
    case notFound
    case connectTimeout
    case connectFailed(String)
    case noSerialService

    var errorDescription: String? {
        switch self {
        case .bluetoothOff: return "Bluetooth is off or not allowed for Redline."
        case .notFound: return "That adapter is no longer in range."
        case .connectTimeout: return "Timed out connecting. Make sure the adapter is plugged in, the ignition is ON, and no other app (e.g. RepairSolutions2) is connected to it."
        case .connectFailed(let s): return "Connection failed: \(s)"
        case .noSerialService: return "Connected, but this device has no serial (OBD) data channel. It may not be an ELM327 adapter."
        }
    }
}

/// Bluetooth LE serial transport for ELM327-style adapters (FFF0, FFE0, 18F0, Vgate and generic notify/write pairs).
final class BLETransport: NSObject, OBDTransport, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
    var receiveHandler: ((Data) -> Void)?
    /// Called on the main queue.
    var onDevices: (([DiscoveredDevice]) -> Void)?
    /// Called on the main queue.
    var onEvent: ((BLEEvent) -> Void)?

    private let queue = DispatchQueue(label: "redline.ble", qos: .userInitiated)
    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var devices: [UUID: DiscoveredDevice] = [:]
    private var wantsScan = false

    private var target: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withResponse
    private var pendingServices = 0
    private var connectCont: CheckedContinuation<String, Error>?
    private var connectToken = 0

    static let knownServices: [CBUUID] = ["FFF0", "FFE0", "18F0", "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2"].map { CBUUID(string: $0) }

    /// (service, notify characteristic, write characteristic), most common first. FFF0 is used by Innova/Hyper Tough dongles.
    static let preferredPairs: [(String, String, String)] = [
        ("FFF0", "FFF1", "FFF2"),
        ("FFE0", "FFE1", "FFE1"),
        ("18F0", "2AF0", "2AF1"),
        ("E7810A71-73AE-499D-8C15-FAA9AEF0C3F2", "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F", "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"),
    ]
    static let ignoredServices: Set<String> = ["1800", "1801", "180A", "180F", "1805", "FE59", "FEE7"]
    static let obdNameHints = ["DONGLE", "OBD", "ELM", "HT500", "HYPER", "INNOVA", "VLINK", "V-LINK", "VEEPEAK", "VGATE",
                               "ICAR", "KIWI", "CARISTA", "LELINK", "IOS-", "BLE", "SCAN", "CAR", "FIXD", "OBDLINK", "BLCKTEC"]

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: queue, options: [CBCentralManagerOptionShowPowerAlertKey: true])
    }

    var connectedName: String? { target?.name }

    // MARK: Scanning

    func startScan() {
        queue.async { [self] in
            wantsScan = true
            devices = devices.filter { Date().timeIntervalSince($0.value.lastSeen) < 30 }
            guard central.state == .poweredOn else { return }
            // Adapters already connected to iOS (but not to us) don't advertise.
            for p in central.retrieveConnectedPeripherals(withServices: BLETransport.knownServices) {
                peripherals[p.identifier] = p
                record(p, name: p.name, rssi: -50, services: BLETransport.knownServices)
            }
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
    }

    func stopScan() {
        queue.async { [self] in
            wantsScan = false
            if central.state == .poweredOn { central.stopScan() }
        }
    }

    private func record(_ p: CBPeripheral, name: String?, rssi: Int, services: [CBUUID]) {
        let n = name ?? p.name
        let upper = (n ?? "").uppercased()
        let likely = BLETransport.obdNameHints.contains { upper.contains($0) }
            || services.contains { BLETransport.knownServices.contains($0) }
        let prev = devices[p.identifier]
        let d = DiscoveredDevice(id: p.identifier, name: n ?? prev?.name ?? "Unnamed device",
                                 rssi: rssi == 127 ? (prev?.rssi ?? -100) : rssi,
                                 likelyOBD: likely || (prev?.likelyOBD ?? false), hasName: n != nil || (prev?.hasName ?? false),
                                 lastSeen: Date())
        // Throttle UI updates: only publish on meaningful change.
        let changed = prev == nil || prev!.name != d.name || abs(prev!.rssi - d.rssi) >= 6 || prev!.likelyOBD != d.likelyOBD
        devices[p.identifier] = d
        if changed { publishDevices() }
    }

    private func publishDevices() {
        let list = devices.values.sorted {
            if $0.likelyOBD != $1.likelyOBD { return $0.likelyOBD }
            if $0.hasName != $1.hasName { return $0.hasName }
            return $0.rssi > $1.rssi
        }
        DispatchQueue.main.async { self.onDevices?(list) }
    }

    // MARK: Connect

    func connect(id: UUID, timeout: TimeInterval = 15) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            queue.async { [self] in
                guard central.state == .poweredOn else { cont.resume(throwing: BLEError.bluetoothOff); return }
                let p = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first
                guard let p else { cont.resume(throwing: BLEError.notFound); return }
                if let old = connectCont { connectCont = nil; old.resume(throwing: BLEError.connectFailed("superseded")) }
                if let t = target, t.identifier != id { central.cancelPeripheralConnection(t) }
                wantsScan = false
                central.stopScan()
                target = p
                writeChar = nil
                notifyChar = nil
                p.delegate = self
                connectCont = cont
                connectToken += 1
                let token = connectToken
                if p.state == .connected {
                    // Link is already up (e.g. retrying after a failed init): just rediscover the serial channel.
                    p.discoverServices(nil)
                } else {
                    central.connect(p, options: nil)
                }
                queue.asyncAfter(deadline: .now() + timeout) { [self] in
                    guard token == connectToken, let c = connectCont else { return }
                    connectCont = nil
                    central.cancelPeripheralConnection(p)
                    c.resume(throwing: BLEError.connectTimeout)
                }
            }
        }
    }

    func disconnect() {
        queue.async { [self] in
            if let c = connectCont { connectCont = nil; c.resume(throwing: BLEError.connectFailed("cancelled")) }
            if let t = target { central.cancelPeripheralConnection(t) }
            target = nil
            writeChar = nil
            notifyChar = nil
        }
    }

    private func finishConnect(_ result: Result<String, Error>) {
        guard let c = connectCont else { return }
        connectCont = nil
        c.resume(with: result)
    }

    // MARK: OBDTransport

    func write(_ data: Data) {
        queue.async { [self] in
            guard let p = target, let ch = writeChar, p.state == .connected else { return }
            let max = Swift.max(20, p.maximumWriteValueLength(for: writeType))
            var i = 0
            while i < data.count {
                let end = Swift.min(i + max, data.count)
                p.writeValue(data.subdata(in: i..<end), for: ch, type: writeType)
                i = end
            }
        }
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let ev: BLEEvent
        switch central.state {
        case .poweredOn:
            ev = .poweredOn
            if wantsScan { wantsScan = false; startScan() }
        case .unauthorized: ev = .unauthorized
        case .unsupported: ev = .unsupported
        default: ev = .poweredOff
        }
        DispatchQueue.main.async { self.onEvent?(ev) }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        peripherals[peripheral.identifier] = peripheral
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        record(peripheral, name: name, rssi: RSSI.intValue, services: services)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral == target else { return }
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral == target else { return }
        finishConnect(.failure(BLEError.connectFailed(error?.localizedDescription ?? "unknown error")))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral == target else { return }
        finishConnect(.failure(BLEError.connectFailed(error?.localizedDescription ?? "disconnected")))
        target = nil
        writeChar = nil
        notifyChar = nil
        let msg = error?.localizedDescription
        DispatchQueue.main.async { self.onEvent?(.disconnected(msg)) }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        if services.isEmpty { finishConnect(.failure(BLEError.noSerialService)); return }
        pendingServices = services.count
        for s in services { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        pendingServices -= 1
        guard pendingServices <= 0 else { return }
        guard let pair = choose(peripheral.services ?? []) else {
            finishConnect(.failure(BLEError.noSerialService))
            return
        }
        let (notify, write) = pair
        notifyChar = notify
        writeChar = write
        writeType = write.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.setNotifyValue(true, for: notify)
    }

    private func choose(_ services: [CBService]) -> (CBCharacteristic, CBCharacteristic)? {
        func find(_ s: CBService, _ uuid: String) -> CBCharacteristic? {
            s.characteristics?.first { $0.uuid.uuidString.uppercased() == uuid }
        }
        for (svc, n, w) in BLETransport.preferredPairs {
            if let s = services.first(where: { $0.uuid.uuidString.uppercased() == svc }),
               let nc = find(s, n), let wc = find(s, w) { return (nc, wc) }
        }
        // Generic: a service with both a notify and a write characteristic.
        for s in services where !BLETransport.ignoredServices.contains(s.uuid.uuidString.uppercased()) {
            let chars = s.characteristics ?? []
            let nc = chars.first { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
            let wc = chars.first { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }
            if let nc, let wc { return (nc, wc) }
        }
        return nil
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic == notifyChar else { return }
        if let error {
            finishConnect(.failure(BLEError.connectFailed(error.localizedDescription)))
        } else {
            finishConnect(.success(peripheral.name ?? devices[peripheral.identifier]?.name ?? "OBD Adapter"))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic == notifyChar, let data = characteristic.value, !data.isEmpty else { return }
        receiveHandler?(data)
    }
}
