import Foundation
import SwiftUI
import UIKit

enum ConnectionState: Equatable {
    case idle
    case connecting(String)
    case initializing(String)
    case ready
    case failed(String)

    var isConnected: Bool { self == .ready }
    var isWorking: Bool {
        switch self {
        case .connecting, .initializing: return true
        default: return false
        }
    }
}

struct ChartPoint: Identifiable, Hashable {
    let id = UUID()
    let t: Date
    let v: Double
}

struct SelfTestResult: Identifiable {
    let id = UUID()
    let name: String
    let command: String
    let passed: Bool
    let detail: String
}

@MainActor
final class OBDManager: ObservableObject {
    // Connection
    @Published var state: ConnectionState = .idle
    @Published var bluetoothReady = false
    @Published var bluetoothMessage: String?
    @Published var devices: [DiscoveredDevice] = []
    @Published var isScanningBLE = false
    @Published var adapter: AdapterInfo?
    @Published var isDemo = false
    @Published var supportedPIDs: [UInt8] = []
    @Published var primaryECU: String?
    @Published var log: [ELMLogEntry] = []

    // Status
    @Published var monitor: MonitorStatus?
    @Published var dtcs: [DTCEntry] = []
    @Published var freezeFrames: [FreezeFrame] = []
    @Published var isBusy = false
    @Published var busyText = ""
    @Published var scanProgress: ScanProgress?
    @Published var lastError: String?

    // Live data
    @Published var live: [UInt8: PIDReading] = [:]
    @Published var history: [UInt8: [ChartPoint]] = [:]
    @Published var liveRunning = false
    @Published var refreshHz: Double = 0
    @Published var livePIDs: [UInt8] {
        didSet { UserDefaults.standard.set(livePIDs.map(Int.init), forKey: "livePIDs") }
    }
    @Published var isRecording = false
    @Published var activeRecording: Recording?
    @Published var recordings: [Recording] = []

    static let defaultLivePIDs: [UInt8] = [0x0C, 0x0D, 0x05, 0x04, 0x06, 0x07, 0x10, 0x0B, 0x11, 0x0E, 0x0F, 0x42, 0x15, 0x2F]

    let ble = BLETransport()
    private var session: OBDSession?
    private var sim: SimulatedAdapter?
    private var liveTask: Task<Void, Never>?
    private var recordingStart = Date()
    private var autoConnectAttempted = false
    weak var settings: SettingsStore?

    var lastDeviceID: UUID? {
        get { UserDefaults.standard.string(forKey: "lastDevice").flatMap(UUID.init(uuidString:)) }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue?.uuidString, forKey: "lastDevice")
        }
    }

    var hasSession: Bool { session != nil }

    init() {
        let saved = (UserDefaults.standard.array(forKey: "livePIDs") as? [Int])?.map { UInt8(clamping: $0) }
        livePIDs = saved?.isEmpty == false ? saved! : OBDManager.defaultLivePIDs

        ble.onEvent = { [weak self] ev in self?.handle(ev) }
        ble.onDevices = { [weak self] list in self?.devicesUpdated(list) }
    }

    // MARK: - Bluetooth

    private func handle(_ ev: BLEEvent) {
        switch ev {
        case .poweredOn:
            bluetoothReady = true
            bluetoothMessage = nil
            if settings?.autoConnect ?? true, lastDeviceID != nil, state == .idle {
                startBLEScan(fromUI: false)
                // Don't scan forever in the background if the adapter isn't around.
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    guard let self, self.state == .idle, !self.uiScanning else { return }
                    self.stopBLEScan()
                }
            }
        case .poweredOff:
            bluetoothReady = false
            bluetoothMessage = "Bluetooth is turned off."
        case .unauthorized:
            bluetoothReady = false
            bluetoothMessage = "Bluetooth permission denied. Enable it in Settings → Redline."
        case .unsupported:
            bluetoothReady = false
            bluetoothMessage = "This device doesn't support Bluetooth LE."
        case .disconnected(let msg):
            guard !isDemo else { return }
            stopLive()
            session = nil
            if state != .idle { state = .failed("Adapter disconnected" + (msg.map { ": \($0)" } ?? ".")) }
        }
    }

    private func devicesUpdated(_ list: [DiscoveredDevice]) {
        devices = list
        if !autoConnectAttempted, settings?.autoConnect ?? true, let last = lastDeviceID, state == .idle || state.isFailed,
           let d = list.first(where: { $0.id == last }) {
            autoConnectAttempted = true
            Task { await connect(d) }
        }
    }

    private var uiScanning = false

    func startBLEScan(fromUI: Bool = true) {
        if fromUI { uiScanning = true; autoConnectAttempted = true }
        isScanningBLE = true
        ble.startScan()
    }

    func stopBLEScan() {
        uiScanning = false
        isScanningBLE = false
        ble.stopScan()
    }

    // MARK: - Connect

    func connect(_ device: DiscoveredDevice) async {
        stopBLEScan()
        resetSession()
        if isDemo { sim = nil; isDemo = false }
        state = .connecting(device.name)
        do {
            let name = try await ble.connect(id: device.id)
            lastDeviceID = device.id
            try await startSession(transport: ble, name: name)
        } catch {
            state = .failed(error.localizedDescription)
            if session == nil { ble.disconnect() }
        }
    }

    func connectDemo() async {
        stopBLEScan()
        resetSession()
        ble.disconnect()
        let s = SimulatedAdapter(bus: .can11)
        s.responseDelay = 0.025
        sim = s
        isDemo = true
        state = .connecting("Demo Car")
        do {
            try await startSession(transport: s, name: "Demo Car (simulated)")
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func startSession(transport: OBDTransport, name: String) async throws {
        let elm = ELM327(transport: transport)
        elm.logHandler = { [weak self] entry in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.appendLog(entry) }
            }
        }
        let s = OBDSession(elm: elm, adapterName: name)
        session = s
        state = .initializing("Talking to adapter")
        let info = try await s.initialize { [weak self] step in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if self?.state.isWorking == true { self?.state = .initializing(step) }
                }
            }
        }
        adapter = info
        supportedPIDs = await s.allSupportedPIDs
        primaryECU = await s.primaryECU
        state = .ready
        UIApplication.shared.isIdleTimerDisabled = settings?.keepScreenOn ?? true
        await refreshStatus()
    }

    /// Clears session state without touching the Bluetooth link.
    private func resetSession() {
        stopLive()
        stopRecording()
        session = nil
        adapter = nil
        supportedPIDs = []
        live = [:]
        history = [:]
        monitor = nil
        dtcs = []
        freezeFrames = []
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func disconnect() {
        resetSession()
        if isDemo { sim = nil; isDemo = false } else { ble.disconnect() }
        state = .idle
    }

    private func appendLog(_ e: ELMLogEntry) {
        log.append(e)
        if log.count > 2000 { log.removeFirst(log.count - 1500) }
    }

    var logText: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return log.map { "\(f.string(from: $0.date)) \($0.direction.rawValue.uppercased()) \($0.text)" }.joined(separator: "\n")
    }

    // MARK: - Status / codes

    func refreshStatus() async {
        guard let s = session else { return }
        await pauseLive {
            busyText = "Reading codes"
            monitor = await s.monitorStatus()
            var all: [DTCEntry] = []
            for k in DTCKind.allCases {
                if let d = try? await s.readDTCs(k) { all += d }
            }
            dtcs = all
            freezeFrames = await s.freezeFrames()
        }
    }

    func clearCodes() async -> Bool {
        guard let s = session else { return false }
        var ok = false
        await pauseLive {
            busyText = "Clearing codes"
            do {
                try await s.clearDTCs()
                ok = true
            } catch {
                lastError = error.localizedDescription
            }
        }
        await refreshStatus()
        return ok
    }

    /// Runs `body` with live polling paused and the busy flag set.
    private func pauseLive(_ body: () async -> Void) async {
        let wasLive = liveRunning
        if wasLive { stopLive() }
        isBusy = true
        await body()
        isBusy = false
        busyText = ""
        if wasLive { startLive() }
    }

    // MARK: - Full scan

    func runFullScan() async -> ScanReport? {
        guard let s = session, !isBusy else { return nil }
        var report: ScanReport?
        await pauseLive {
            scanProgress = ScanProgress(step: "Starting", fraction: 0)
            let vehicle = settings?.vehicle ?? VehicleProfile()
            var r = await s.fullScan(vehicle: vehicle) { [weak self] p in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.scanProgress = p } }
            }
            if settings?.includeAdapterLog ?? true {
                let text = logText.split(separator: "\n").suffix(800).map(String.init)
                r.adapterLog = text
            }
            r.recordings = recordings
            if isDemo { r.notes.append("DEMO MODE: data comes from the built-in simulator, not a real vehicle.") }
            monitor = r.monitorStatus
            dtcs = r.dtcs
            freezeFrames = r.freezeFrames
            adapter = r.adapter
            for reading in r.liveData { ingestOne(reading, at: Date(), record: false) }
            report = r
            scanProgress = nil
        }
        return report
    }

    // MARK: - Live data

    var availableLivePIDs: [UInt8] {
        supportedPIDs.filter { pid in
            guard let d = PIDRegistry.definition(pid) else { return false }
            return d.isLive || d.category == .fuel
        }
    }

    var effectiveLivePIDs: [UInt8] {
        let sup = Set(supportedPIDs)
        return livePIDs.filter { sup.contains($0) }
    }

    func toggleLive() { liveRunning ? stopLive() : startLive() }

    func startLive() {
        guard let s = session, liveTask == nil, state == .ready else { return }
        liveRunning = true
        liveTask = Task { [weak self] in
            var last = Date()
            while !Task.isCancelled {
                guard let pids = self?.effectiveLivePIDs else { break }
                if pids.isEmpty {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    continue
                }
                let readings = await s.readPIDs(pids)
                if Task.isCancelled { break }
                let now = Date()
                self?.ingest(readings, at: now, cycle: now.timeIntervalSince(last))
                last = now
                if readings.isEmpty { try? await Task.sleep(nanoseconds: 300_000_000) }
            }
        }
    }

    func stopLive() {
        liveTask?.cancel()
        liveTask = nil
        liveRunning = false
        refreshHz = 0
    }

    private func ingest(_ readings: [PIDReading], at now: Date, cycle: TimeInterval) {
        if cycle > 0 {
            let hz = 1 / cycle
            refreshHz = refreshHz == 0 ? hz : refreshHz * 0.8 + hz * 0.2
        }
        // Prefer the primary ECU when several answer the same PID.
        var byPID: [UInt8: PIDReading] = [:]
        for r in readings {
            if let existing = byPID[r.pid], existing.ecu == primaryECU { continue }
            byPID[r.pid] = r
        }
        for r in byPID.values { ingestOne(r, at: now, record: false) }
        if isRecording, var rec = activeRecording {
            var values: [String: Double] = [:]
            for r in byPID.values {
                if let v = r.primaryNumber { values[r.pidHex] = v }
                if rec.channels[r.pidHex] == nil {
                    rec.channels[r.pidHex] = "\(r.name) (\(r.primary?.unit ?? ""))"
                }
            }
            rec.samples.append(RecordingSample(t: now.timeIntervalSince(recordingStart), values: values))
            activeRecording = rec
        }
    }

    private func ingestOne(_ r: PIDReading, at now: Date, record: Bool) {
        live[r.pid] = r
        guard let v = r.primaryNumber else { return }
        var h = history[r.pid] ?? []
        h.append(ChartPoint(t: now, v: v))
        if h.count > 300 { h.removeFirst(h.count - 300) }
        history[r.pid] = h
    }

    // MARK: - Recording

    func startRecording() {
        if !liveRunning { startLive() }
        recordingStart = Date()
        activeRecording = Recording(startedAt: recordingStart, channels: [:])
        isRecording = true
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        if let r = activeRecording, !r.samples.isEmpty { recordings.append(r) }
        activeRecording = nil
    }

    // MARK: - Terminal & self-test

    func sendRaw(_ cmd: String) async -> String {
        guard let s = session else { return "Not connected" }
        let wasLive = liveRunning
        if wasLive { stopLive() }
        defer { if wasLive { startLive() } }
        do { return try await s.raw(cmd) } catch { return "Error: \(error.localizedDescription)" }
    }

    func runSelfTest() async -> [SelfTestResult] {
        guard let s = session else { return [SelfTestResult(name: "Connection", command: "", passed: false, detail: "Not connected to an adapter")] }
        var out: [SelfTestResult] = []
        await pauseLive {
            let checks: [(String, String, (String) -> Bool)] = [
                ("Adapter identifies as ELM327", "ATI", { $0.uppercased().contains("ELM") || $0.uppercased().contains("STN") }),
                ("Device description", "AT@1", { !$0.contains("?") && !$0.isEmpty }),
                ("Battery voltage at OBD port", "ATRV", { $0.uppercased().contains("V") }),
                ("Protocol detected", "ATDPN", { !$0.contains("?") && !$0.isEmpty }),
                ("Vehicle answers Mode 01", "0100", { $0.contains("41 00") || $0.contains("4100") }),
                ("Multi-PID request (speed boost)", "010C0D05", { $0.contains("0C") && $0.contains("0D") && !$0.uppercased().contains("NO DATA") }),
                ("Vehicle info (Mode 09)", "0902", { $0.contains("49 02") || $0.contains("4902") }),
            ]
            for (name, cmd, check) in checks {
                busyText = name
                do {
                    let raw = try await s.raw(cmd)
                    let shown = raw.replacingOccurrences(of: "\r", with: " ⏎ ").trimmingCharacters(in: .whitespaces)
                    out.append(SelfTestResult(name: name, command: cmd, passed: check(raw), detail: shown.isEmpty ? "(empty)" : shown))
                } catch {
                    out.append(SelfTestResult(name: name, command: cmd, passed: false, detail: error.localizedDescription))
                }
            }
        }
        return out
    }
}

extension ConnectionState {
    var isFailed: Bool { if case .failed = self { return true } else { return false } }
}
