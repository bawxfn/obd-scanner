import Foundation

public struct ScanProgress: Sendable {
    public var step: String
    public var fraction: Double
}

public enum OBDSessionError: Error, LocalizedError {
    case notELM(String)
    case vehicleNotResponding(String)
    case clearFailed

    public var errorDescription: String? {
        switch self {
        case .notELM(let s): return "The adapter didn't respond to ELM327 commands (\(s)). It may use a proprietary protocol, or another app is connected to it."
        case .vehicleNotResponding(let s): return "Adapter OK, but the vehicle didn't answer (\(s)). Turn the ignition ON (engine running is best) and try again."
        case .clearFailed: return "No ECU confirmed the clear command. Make sure the ignition is ON with the engine off."
        }
    }
}

/// High-level OBD-II operations on top of an ELM327 channel.
public actor OBDSession {
    public let elm: ELM327
    public private(set) var adapter: AdapterInfo
    public private(set) var family: OBDProtocolFamily = .unknown
    /// Mode 01 support per ECU address.
    public private(set) var supported: [String: Set<UInt8>] = [:]
    public private(set) var multiPID = true
    private var multiPIDChecked = false

    public init(elm: ELM327, adapterName: String) {
        self.elm = elm
        adapter = AdapterInfo(name: adapterName)
    }

    // MARK: - Init

    /// Reset and configure the adapter, then detect the vehicle protocol.
    public func initialize(progress: (@Sendable (String) -> Void)? = nil) async throws -> AdapterInfo {
        progress?("Resetting adapter")
        _ = try? await elm.send("ATZ", timeout: 4)
        do {
            _ = try await elm.send("ATE0", timeout: 3)
        } catch {
            // One retry: some adapters need a moment after reset.
            try? await Task.sleep(nanoseconds: 500_000_000)
            do { _ = try await elm.send("ATE0", timeout: 3) } catch { throw OBDSessionError.notELM(error.localizedDescription) }
        }
        progress?("Configuring")
        for cmd in ["ATL0", "ATS1", "ATH1", "ATAT1", "ATSP0"] { _ = try? await elm.send(cmd, timeout: 2) }
        adapter.elmVersion = try? clean(await elm.send("ATI", timeout: 2))
        adapter.deviceDescription = try? clean(await elm.send("AT@1", timeout: 2))
        adapter.batteryVoltage = await readBatteryVoltage()

        progress?("Detecting vehicle protocol")
        let lines: [String]
        do {
            lines = try await elm.query("0100", timeout: 20)
        } catch {
            throw OBDSessionError.vehicleNotResponding(error.localizedDescription)
        }
        if let dpn = try? clean(await elm.send("ATDPN", timeout: 2)) {
            adapter.protocolNumber = OBDProtocolInfo.parseDPN(dpn)
        }
        family = OBDProtocolFamily.from(protocolNumber: adapter.protocolNumber)
        if family == .unknown { family = guessFamily(lines) }
        adapter.protocolName = OBDProtocolInfo.name(adapter.protocolNumber)
        multiPID = family.isCAN
        adapter.multiPIDRequests = multiPID

        progress?("Reading supported PIDs")
        absorbSupported(ResponseParser.parse(lines: lines, service: 0x01, family: family), base: 0)
        await loadSupported(after: 0)
        return adapter
    }

    private func guessFamily(_ lines: [String]) -> OBDProtocolFamily {
        guard let first = lines.first?.split(separator: " ").first else { return .unknown }
        if first.count == 3 { return .can11 }
        if first == "18" { return .can29 }
        return .legacy
    }

    /// Text replies (ATI, AT@1, ATRV): keep original case, drop echo/OK/blank lines.
    private func clean(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\n", with: "\r")
            .split(separator: "\r")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.uppercased() != "OK" && !$0.uppercased().hasPrefix("AT") }
            .joined(separator: " ")
    }

    public func readBatteryVoltage() async -> Double? {
        guard let s = try? clean(await elm.send("ATRV", timeout: 2)) else { return nil }
        return Double(s.uppercased().replacingOccurrences(of: "V", with: "").trimmingCharacters(in: .whitespaces))
    }

    private func absorbSupported(_ msgs: [ECUMessage], base: UInt8) {
        for m in msgs where m.payload.count >= 6 && m.payload[0] == 0x41 && m.payload[1] == base {
            supported[m.ecu, default: []].formUnion(decodeSupportedBitmap(Array(m.payload[2..<6]), base: base))
        }
    }

    private func loadSupported(after start: UInt8) async {
        var base = start
        while base < 0xE0 {
            let next = base + 0x20
            guard supported.values.contains(where: { $0.contains(next) }) else { break }
            guard let msgs = try? await request("01" + hex(next)) else { break }
            absorbSupported(msgs, base: next)
            base = next
        }
    }

    /// ECU that supports the most Mode 01 PIDs (usually the engine).
    public var primaryECU: String? {
        supported.max { a, b in a.value.count == b.value.count ? a.key > b.key : a.value.count < b.value.count }?.key
    }

    public var allSupportedPIDs: [UInt8] {
        Array(supported.values.reduce(Set<UInt8>()) { $0.union($1) }).sorted()
    }

    // MARK: - Low level

    func hex(_ b: UInt8) -> String { String(format: "%02X", b) }

    /// Send an OBD request and return non-negative, reassembled messages.
    public func request(_ cmd: String, timeout: TimeInterval = 6) async throws -> [ECUMessage] {
        let service = UInt8(cmd.prefix(2), radix: 16) ?? 0
        let lines = try await elm.query(cmd, timeout: timeout)
        let msgs = ResponseParser.parse(lines: lines, service: service, family: family)
        let ok = msgs.filter { !$0.isNegative && $0.payload.first == service &+ 0x40 }
        if ok.isEmpty, let neg = msgs.first(where: \.isNegative), neg.payload.count >= 3 {
            throw ELMError.negativeResponse(service: neg.payload[1], code: neg.payload[2])
        }
        if ok.isEmpty { throw ELMError.noData }
        return ok
    }

    /// Raw passthrough for the terminal.
    public func raw(_ cmd: String) async throws -> String {
        try await elm.send(cmd, timeout: 10)
    }

    // MARK: - Mode 01

    /// Read Mode 01 PIDs, batching up to 6 per request on CAN.
    public func readPIDs(_ pids: [UInt8]) async -> [PIDReading] {
        let wanted = pids.filter { !PIDRegistry.isSupportBitmap($0) }
        guard !wanted.isEmpty else { return [] }
        var out: [PIDReading] = []
        if multiPID {
            var i = 0
            while i < wanted.count {
                let chunk = Array(wanted[i..<min(i + 6, wanted.count)])
                i += 6
                let got = await readBatch(chunk)
                if chunk.count > 1, !multiPIDChecked {
                    multiPIDChecked = true
                    if got.isEmpty {
                        // Adapter/ECU doesn't handle multi-PID requests: fall back permanently.
                        multiPID = false
                        adapter.multiPIDRequests = false
                        return await readPIDs(pids)
                    }
                }
                out += got
                // ECUs only answer PIDs they support; anything missing gets a single retry.
                let missing = chunk.filter { p in !got.contains { $0.pid == p } }
                if chunk.count > 1, !missing.isEmpty, missing.count < chunk.count {
                    for p in missing where isSupported(p) { out += await readSingle(p) }
                }
            }
        } else {
            for p in wanted { out += await readSingle(p) }
        }
        return out
    }

    func isSupported(_ pid: UInt8) -> Bool { supported.values.contains { $0.contains(pid) } }

    private func readSingle(_ pid: UInt8) async -> [PIDReading] {
        guard let msgs = try? await request("01" + hex(pid)) else { return [] }
        let now = Date()
        return msgs.compactMap { m in
            guard m.payload.count >= 2, m.payload[1] == pid else { return nil }
            return PIDReading(pid: pid, ecu: m.ecu, data: Array(m.payload.dropFirst(2)), timestamp: now)
        }
    }

    private func readBatch(_ pids: [UInt8]) async -> [PIDReading] {
        if pids.count == 1 { return await readSingle(pids[0]) }
        guard let msgs = try? await request("01" + pids.map(hex).joined()) else { return [] }
        let now = Date()
        var out: [PIDReading] = []
        for m in msgs {
            let p = m.payload
            var i = 1
            while i < p.count {
                let pid = p[i]
                guard pids.contains(pid), let def = PIDRegistry.definition(pid), i + 1 + def.bytes <= p.count else { break }
                out.append(PIDReading(pid: pid, ecu: m.ecu, data: Array(p[(i + 1)..<(i + 1 + def.bytes)]), timestamp: now))
                i += 1 + def.bytes
            }
        }
        return out
    }

    // MARK: - DTCs

    public func readDTCs(_ kind: DTCKind) async throws -> [DTCEntry] {
        let svc: String
        switch kind {
        case .stored: svc = "03"
        case .pending: svc = "07"
        case .permanent: svc = "0A"
        }
        let msgs: [ECUMessage]
        do {
            msgs = try await request(svc, timeout: 8)
        } catch ELMError.noData {
            return []
        }
        var out: [DTCEntry] = []
        for m in msgs {
            for c in DTC.codes(from: m, family: family) where !out.contains(where: { $0.code == c && $0.ecu == m.ecu }) {
                out.append(DTCEntry(code: c, kind: kind, ecu: m.ecu))
            }
        }
        return out
    }

    /// Mode 04: clear DTCs, freeze frame and reset monitors.
    public func clearDTCs() async throws {
        let msgs = try await request("04", timeout: 10)
        guard msgs.contains(where: { $0.payload.first == 0x44 }) else { throw OBDSessionError.clearFailed }
    }

    // MARK: - Monitors

    public func monitorStatus(pid: UInt8 = 0x01) async -> MonitorStatus? {
        guard let msgs = try? await request("01" + hex(pid)) else { return nil }
        // Prefer the ECU reporting the MIL / most monitors.
        let decoded = msgs.compactMap { m -> MonitorStatus? in
            guard m.payload.count >= 6, m.payload[1] == pid else { return nil }
            return MonitorStatus.decode(Array(m.payload[2..<6]))
        }
        guard var best = decoded.max(by: { $0.supported.count < $1.supported.count }) else { return nil }
        best.milOn = decoded.contains { $0.milOn }
        best.dtcCount = decoded.reduce(0) { $0 + $1.dtcCount }
        return best
    }

    // MARK: - Freeze frame (Mode 02)

    public func freezeFrames() async -> [FreezeFrame] {
        guard let trig = try? await request("020200") else { return [] }
        var frames: [FreezeFrame] = []
        for m in trig {
            guard m.payload.count >= 5, m.payload[1] == 0x02 else { continue }
            guard let dtc = DTC.decode(m.payload[3], m.payload[4]) else { continue }
            frames.append(FreezeFrame(ecu: m.ecu, triggerDTC: dtc, readings: []))
        }
        guard !frames.isEmpty else { return [] }

        var ffSupported: [String: Set<UInt8>] = [:]
        var base: UInt8 = 0
        while true {
            guard let msgs = try? await request("02" + hex(base) + "00") else { break }
            var more = false
            for m in msgs where m.payload.count >= 7 && m.payload[1] == base {
                let pids = decodeSupportedBitmap(Array(m.payload[3..<7]), base: base)
                ffSupported[m.ecu, default: []].formUnion(pids)
                if pids.contains(base &+ 0x20) { more = true }
            }
            if !more || base >= 0xC0 { break }
            base &+= 0x20
        }
        // If the ECU doesn't report support, fall back to Mode 01 support.
        for i in frames.indices {
            let ecu = frames[i].ecu
            let pids = (ffSupported[ecu] ?? supported[ecu] ?? []).filter { !PIDRegistry.isSupportBitmap($0) && $0 != 0x02 }.sorted()
            var readings: [PIDReading] = []
            for p in pids {
                guard let msgs = try? await request("02" + hex(p) + "00") else { continue }
                for m in msgs where m.ecu == ecu && m.payload.count >= 3 && m.payload[1] == p {
                    readings.append(PIDReading(mode: 2, pid: p, ecu: ecu, data: Array(m.payload.dropFirst(3))))
                }
            }
            frames[i].readings = readings
        }
        return frames
    }

    // MARK: - Vehicle information (Mode 09)

    public struct VehicleInformation: Sendable {
        public var vin: String?
        public var ecus: [String: ECUInfo] = [:]
        public var iupr: [InUsePerformance] = []
    }

    static func mode09Data(_ m: ECUMessage, pid: UInt8) -> [UInt8]? {
        if m.frames.count > 1 {
            let fs = m.frames.filter { $0.count >= 3 && $0[0] == 0x49 && $0[1] == pid }
            guard !fs.isEmpty else { return nil }
            return fs.sorted { $0[2] < $1[2] }.flatMap { $0.dropFirst(3) }
        }
        let p = m.payload
        guard p.count >= 3, p[0] == 0x49, p[1] == pid else { return nil }
        return Array(p.dropFirst(3))
    }

    static func ascii(_ d: [UInt8]) -> String {
        String(d.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : " " })
            .trimmingCharacters(in: .whitespaces)
    }

    public func vehicleInformation(dieselHint: Bool) async -> VehicleInformation {
        var info = VehicleInformation()
        func ecu(_ a: String) -> ECUInfo { info.ecus[a] ?? ECUInfo(address: a) }

        if let msgs = try? await request("0900") {
            for m in msgs where m.payload.count >= 6 && m.payload[1] == 0x00 {
                var bits = Array(m.payload.dropFirst(2))
                if bits.count == 5 { bits.removeFirst() }
                var e = ecu(m.ecu)
                e.supportedMode09 = decodeSupportedBitmap(bits, base: 0).map(hex)
                info.ecus[m.ecu] = e
            }
        }
        if let msgs = try? await request("0902", timeout: 8) {
            for m in msgs {
                guard let d = OBDSession.mode09Data(m, pid: 0x02) else { continue }
                let s = String(d.compactMap { b -> Character? in
                    let c = Character(UnicodeScalar(b))
                    return (c.isLetter || c.isNumber) && b < 0x80 ? c : nil
                })
                if s.count >= 17 { info.vin = String(s.suffix(17)); break }
            }
        }
        if let msgs = try? await request("0904", timeout: 8) {
            for m in msgs {
                guard let d = OBDSession.mode09Data(m, pid: 0x04) else { continue }
                var e = ecu(m.ecu)
                e.calibrationIDs = stride(from: 0, to: d.count, by: 16)
                    .map { OBDSession.ascii(Array(d[$0..<min($0 + 16, d.count)])) }
                    .filter { !$0.isEmpty }
                info.ecus[m.ecu] = e
            }
        }
        if let msgs = try? await request("0906", timeout: 8) {
            for m in msgs {
                guard let d = OBDSession.mode09Data(m, pid: 0x06) else { continue }
                var e = ecu(m.ecu)
                e.cvns = stride(from: 0, to: d.count - 3, by: 4).map { Hex.string(Array(d[$0..<($0 + 4)]), separator: "") }
                info.ecus[m.ecu] = e
            }
        }
        if let msgs = try? await request("090A", timeout: 8) {
            for m in msgs {
                guard let d = OBDSession.mode09Data(m, pid: 0x0A) else { continue }
                var e = ecu(m.ecu)
                let name = OBDSession.ascii(d).replacingOccurrences(of: "  ", with: " ")
                if !name.isEmpty { e.name = name }
                info.ecus[m.ecu] = e
            }
        }
        let iuprPID: UInt8 = dieselHint ? 0x0B : 0x08
        if let msgs = try? await request("09" + hex(iuprPID), timeout: 8) {
            for m in msgs {
                guard let d = OBDSession.mode09Data(m, pid: iuprPID),
                      let r = InUsePerformance.decode(ecu: m.ecu, data: d, diesel: dieselHint) else { continue }
                info.iupr.append(r)
            }
        }
        return info
    }

    // MARK: - Mode 06

    public func mode06(progress: (@Sendable (Double) -> Void)? = nil) async -> [Mode06Result] {
        guard family.isCAN else { return [] }
        var mids = Set<UInt8>()
        var base: UInt8 = 0
        while true {
            guard let msgs = try? await request("06" + hex(base)) else { break }
            var more = false
            for m in msgs where m.payload.count >= 6 && m.payload[1] == base {
                let s = decodeSupportedBitmap(Array(m.payload[2..<6]), base: base)
                mids.formUnion(s.filter { $0 % 0x20 != 0 })
                if s.contains(base &+ 0x20) { more = true }
            }
            if !more || base >= 0xE0 { break }
            base &+= 0x20
        }
        var out: [Mode06Result] = []
        let list = mids.sorted()
        for (n, mid) in list.enumerated() {
            progress?(Double(n) / Double(max(list.count, 1)))
            guard let msgs = try? await request("06" + hex(mid)) else { continue }
            for m in msgs { out += Mode06.parse(m) }
        }
        return out
    }

    // MARK: - Full scan

    public func fullScan(vehicle: VehicleProfile, progress: @escaping @Sendable (ScanProgress) -> Void) async -> ScanReport {
        let started = Date()
        var report = ScanReport(adapter: adapter)
        report.vehicle = vehicle
        func step(_ s: String, _ f: Double) { progress(ScanProgress(step: s, fraction: f)) }

        step("Checking battery voltage", 0.02)
        if let v = await readBatteryVoltage() { adapter.batteryVoltage = v }

        step("Reading monitor status", 0.06)
        report.monitorStatus = await monitorStatus(pid: 0x01)
        if isSupported(0x41) { report.monitorsThisDriveCycle = await monitorStatus(pid: 0x41) }

        step("Reading stored codes", 0.12)
        do { report.dtcs += try await readDTCs(.stored) } catch { report.notes.append("Stored codes: \(error.localizedDescription)") }
        step("Reading pending codes", 0.18)
        do { report.dtcs += try await readDTCs(.pending) } catch { report.notes.append("Pending codes: \(error.localizedDescription)") }
        step("Reading permanent codes", 0.24)
        do { report.dtcs += try await readDTCs(.permanent) } catch {
            report.notes.append("Permanent codes (Mode 0A) not supported by this vehicle: \(error.localizedDescription)")
        }

        step("Reading freeze frame", 0.30)
        report.freezeFrames = await freezeFrames()

        step("Reading live sensor snapshot", 0.45)
        report.liveData = await readPIDs(allSupportedPIDs.filter { $0 != 0x01 && $0 != 0x41 })

        step("Reading vehicle information", 0.62)
        let diesel = report.monitorStatus?.ignition == .compression
        let vi = await vehicleInformation(dieselHint: diesel)
        if let v = vi.vin { report.vin = VINInfo.decode(v) ?? VINInfo(vin: v, wmi: "", manufacturer: nil, region: "", modelYears: [], checkDigitValid: nil, plantCode: "", serial: "") }
        report.inUsePerformance = vi.iupr

        var ecus: [String: ECUInfo] = vi.ecus
        for (addr, pids) in supported {
            var e = ecus[addr] ?? ECUInfo(address: addr)
            e.supportedPIDs = pids.sorted().map(hex)
            ecus[addr] = e
        }
        report.ecus = ecus.values.sorted { $0.address.count == $1.address.count ? $0.address < $1.address : $0.address.count > $1.address.count }

        step("Reading on-board test results (Mode 06)", 0.72)
        report.mode06 = await mode06 { f in progress(ScanProgress(step: "Reading on-board test results (Mode 06)", fraction: 0.72 + 0.26 * f)) }
        if !family.isCAN { report.notes.append("Mode 06 test results are only decoded for CAN vehicles (2008+ in the US).") }

        report.adapter = adapter
        report.durationSeconds = Date().timeIntervalSince(started)
        step("Done", 1)
        return report
    }
}
