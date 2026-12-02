import Foundation

/// A software ELM327 + vehicle. Used for Demo Mode and automated tests.
/// Emulates echo/headers/spaces settings, protocol search, ISO-TP multi-frame (CAN) and legacy framing.
public final class SimulatedAdapter: OBDTransport, @unchecked Sendable {
    public enum Bus { case can11, can29, iso9141 }

    public var receiveHandler: ((Data) -> Void)?
    public var responseDelay: TimeInterval = 0.012
    public var supportsMultiPID = true
    /// When true, the vehicle ignores everything ("ignition off").
    public var vehicleOff = false

    public var storedDTCs: [String] = ["P0171", "P0301"]
    public var pendingDTCs: [String] = ["P0420"]
    public var permanentDTCs: [String] = ["P0171"]
    public var vin = "1HGCM82633A004352"

    private let bus: Bus
    private let queue = DispatchQueue(label: "sim.elm327")
    private var inbox = ""
    private var echo = true
    private var headers = false
    private var spaces = true
    private var searched = false
    private var milOn = true
    private var monitorsReset = false
    private let start = Date()

    public init(bus: Bus = .can11) {
        self.bus = bus
    }

    public func write(_ data: Data) {
        queue.async { [weak self] in
            guard let self else { return }
            self.inbox += String(decoding: data, as: UTF8.self)
            while let r = self.inbox.firstIndex(of: "\r") {
                let cmd = String(self.inbox[..<r])
                self.inbox = String(self.inbox[self.inbox.index(after: r)...])
                self.handle(cmd)
            }
        }
    }

    private func reply(_ body: String, for cmd: String) {
        var out = ""
        if echo { out += cmd + "\r" }
        out += body + "\r\r>"
        let data = Data(out.utf8)
        queue.asyncAfter(deadline: .now() + responseDelay) { [weak self] in
            // Deliver in small BLE-sized chunks to exercise reassembly.
            var i = 0
            while i < data.count {
                let end = min(i + 20, data.count)
                self?.receiveHandler?(data.subdata(in: i..<end))
                i = end
            }
        }
    }

    // MARK: Command handling

    private func handle(_ rawCmd: String) {
        let cmd = rawCmd.uppercased().replacingOccurrences(of: " ", with: "")
        if cmd.isEmpty { return }
        if cmd.hasPrefix("AT") {
            reply(at(String(cmd.dropFirst(2))), for: rawCmd)
            return
        }
        guard cmd.allSatisfy({ $0.isHexDigit }), cmd.count % 2 == 0 else { reply("?", for: rawCmd); return }
        let bytes = Hex.bytes(cmd)
        var prefix = ""
        if !searched { searched = true; prefix = "SEARCHING...\r" }
        if vehicleOff { reply(prefix + "UNABLE TO CONNECT", for: rawCmd); return }
        let responses = obd(bytes)
        if responses.isEmpty { reply(prefix + "NO DATA", for: rawCmd); return }
        let lines = responses.flatMap { format(ecu: $0.0, payload: $0.1) }
        reply(prefix + lines.joined(separator: "\r"), for: rawCmd)
    }

    private func at(_ c: String) -> String {
        switch c {
        case "Z", "WS":
            echo = true; headers = false; spaces = true
            return "\rELM327 v1.5"
        case "I": return "ELM327 v1.5"
        case "@1": return "OBDII to RS232 Interpreter"
        case "RV": return "14.2V"
        case "E0": echo = false; return "OK"
        case "E1": echo = true; return "OK"
        case "H0": headers = false; return "OK"
        case "H1": headers = true; return "OK"
        case "S0": spaces = false; return "OK"
        case "S1": spaces = true; return "OK"
        case "DPN":
            switch bus { case .can11: return "A6"; case .can29: return "A7"; case .iso9141: return "A3" }
        default:
            if c.hasPrefix("L") || c.hasPrefix("AT") || c.hasPrefix("SP") || c.hasPrefix("ST") || c.hasPrefix("CAF") { return "OK" }
            return "?"
        }
    }

    // MARK: Vehicle model

    private var t: Double { Date().timeIntervalSince(start) }
    private let enginePIDs: Set<UInt8> = [0x01, 0x03, 0x04, 0x05, 0x06, 0x07, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x11, 0x13,
                                          0x15, 0x1C, 0x1F, 0x21, 0x2E, 0x2F, 0x30, 0x31, 0x33, 0x34, 0x3C, 0x41, 0x42, 0x43,
                                          0x44, 0x45, 0x46, 0x47, 0x49, 0x4A, 0x4C, 0x4D, 0x4E, 0x51]
    private let transPIDs: Set<UInt8> = [0x01, 0x0D]

    private func bitmap(_ set: Set<UInt8>, base: UInt8) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 4)
        for p in set where Int(p) > Int(base) && Int(p) <= Int(base) + 0x20 {
            let idx = Int(p - base - 1)
            b[idx / 8] |= 0x80 >> (idx % 8)
        }
        // Advertise next range if anything above exists.
        if set.contains(where: { Int($0) > Int(base) + 0x20 }) { b[3] |= 0x01 }
        return b
    }

    private func pidData(_ pid: UInt8, ecu: String) -> [UInt8]? {
        let set = ecu == "E" ? enginePIDs : transPIDs
        if pid % 0x20 == 0 {
            guard pid == 0 || set.contains(where: { $0 > pid }) else { return nil }
            return bitmap(set, base: pid)
        }
        guard set.contains(pid) else { return nil }
        let jitter = sin(t * 1.7) * 0.5 + sin(t * 4.3) * 0.5
        switch pid {
        case 0x01:
            let a: UInt8 = (milOn ? 0x80 : 0) | UInt8(ecu == "E" ? storedDTCs.count : 0)
            let d: UInt8 = monitorsReset ? 0b1110_0101 : 0b0000_0001 // catalyst incomplete
            return [a, 0x07, 0b1110_0101, d]
        case 0x41: return [0x00, 0x07, 0b1110_0101, 0b0010_0001]
        case 0x03: return [0x02, 0x00]
        case 0x04: return [UInt8(55 + 8 * jitter)]
        case 0x05: return [UInt8(40 + 89)]
        case 0x06: return [UInt8(128 + 6 + 4 * jitter)]
        case 0x07: return [UInt8(128 + 18)] // +14% long term: lean
        case 0x0B: return [UInt8(31 + 2 * jitter)]
        case 0x0C: let rpm = Int((780 + 35 * jitter) * 4); return [UInt8(rpm >> 8), UInt8(rpm & 0xFF)]
        case 0x0D: return [0]
        case 0x0E: return [UInt8(128 + 2 * 12 + Int(3 * jitter))]
        case 0x0F: return [UInt8(40 + 31)]
        case 0x10: let maf = Int((3.4 + 0.3 * jitter) * 100); return [UInt8(maf >> 8), UInt8(maf & 0xFF)]
        case 0x11: return [UInt8(38)]
        case 0x13: return [0x03]
        case 0x15: return [UInt8(90 + 50 * jitter), 0xFF]
        case 0x1C: return [0x01]
        case 0x1F: let s = Int(t) + 312; return [UInt8((s >> 8) & 0xFF), UInt8(s & 0xFF)]
        case 0x21: return [0x00, 0x2A]
        case 0x2E: return [UInt8(40)]
        case 0x2F: return [UInt8(160)]
        case 0x30: return [monitorsReset ? 0 : 41]
        case 0x31: return monitorsReset ? [0, 0] : [0x02, 0x9C]
        case 0x33: return [101]
        case 0x34: let l = Int(1.02 * 32768); return [UInt8(l >> 8), UInt8(l & 0xFF), 0x80, 0x10]
        case 0x3C: let c = Int((560 + 40) * 10); return [UInt8(c >> 8), UInt8(c & 0xFF)]
        case 0x42: let v = Int((14.1 + 0.05 * jitter) * 1000); return [UInt8(v >> 8), UInt8(v & 0xFF)]
        case 0x43: return [0x00, 0x30]
        case 0x44: return [0x80, 0x00]
        case 0x45: return [UInt8(12)]
        case 0x46: return [UInt8(40 + 24)]
        case 0x47: return [UInt8(80)]
        case 0x49: return [UInt8(38)]
        case 0x4A: return [UInt8(19)]
        case 0x4C: return [UInt8(14)]
        case 0x4D: return [0x00, 0x5A]
        case 0x4E: return [0x0B, 0xB8]
        case 0x51: return [0x01]
        default: return nil
        }
    }

    private func encodeDTC(_ code: String) -> [UInt8] {
        let c = Array(code)
        let letter: UInt8 = ["P": 0, "C": 1, "B": 2, "U": 3][c[0]] ?? 0
        let d1 = UInt8(String(c[1]), radix: 16) ?? 0
        let d2 = UInt8(String(c[2]), radix: 16) ?? 0
        let d34 = UInt8(String(c[3...4]), radix: 16) ?? 0
        return [letter << 6 | d1 << 4 | d2, d34]
    }

    /// Returns (ecuTag, payload) for every responding ECU. ecuTag "E" = engine, "T" = transmission.
    private func obd(_ b: [UInt8]) -> [(String, [UInt8])] {
        guard let svc = b.first else { return [] }
        var out: [(String, [UInt8])] = []
        switch svc {
        case 0x01:
            let pids = Array(b.dropFirst())
            guard !pids.isEmpty else { return [] }
            if pids.count > 1 && (!supportsMultiPID || bus == .iso9141) { return [] }
            for ecu in ["E", "T"] {
                var p: [UInt8] = [0x41]
                for pid in pids { if let d = pidData(pid, ecu: ecu) { p += [pid] + d } }
                if p.count > 1 { out.append((ecu, p)) }
            }
        case 0x02:
            guard b.count >= 3 else { return [] }
            let pid = b[1]
            guard !storedDTCs.isEmpty else { return [] }
            if pid == 0x02 { out.append(("E", [0x42, 0x02, 0x00] + encodeDTC(storedDTCs[0]))) }
            else if let d = pidData(pid, ecu: "E") { out.append(("E", [0x42, pid, 0x00] + d)) }
        case 0x03, 0x07, 0x0A:
            let list = svc == 0x03 ? storedDTCs : (svc == 0x07 ? pendingDTCs : permanentDTCs)
            if bus == .iso9141 && svc == 0x0A { return [] }
            let enc = list.flatMap(encodeDTC)
            if bus == .iso9141 {
                return [("E", [svc + 0x40] + enc)] // framed into 6-byte chunks in format()
            }
            out.append(("E", [svc + 0x40, UInt8(list.count)] + enc))
            out.append(("T", [svc + 0x40, 0x00]))
        case 0x04:
            storedDTCs = []; pendingDTCs = []; milOn = false; monitorsReset = true
            out.append(("E", [0x44])); out.append(("T", [0x44]))
        case 0x06:
            guard bus != .iso9141, b.count >= 2 else { return [] }
            let mid = b[1]
            let mids: Set<UInt8> = [0x01, 0x02, 0x21, 0x31, 0x3C, 0x41, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5]
            if mid % 0x20 == 0 { return [("E", [0x46, mid] + bitmap(mids, base: mid))] }
            func rec(_ tid: UInt8, _ uas: UInt8, _ v: Int, _ lo: Int, _ hi: Int) -> [UInt8] {
                [mid, tid, uas, UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF), UInt8((lo >> 8) & 0xFF), UInt8(lo & 0xFF), UInt8((hi >> 8) & 0xFF), UInt8(hi & 0xFF)]
            }
            var p: [UInt8] = [0x46]
            switch mid {
            case 0x01: p += rec(0x01, 0x0A, 3687, 0, 4100) + rec(0x05, 0x10, 62, 0, 120)
            case 0x02: p += rec(0x07, 0x0A, 820, 0, 3600)
            case 0x21: p += rec(0x80, 0x01, 310, 0, 300)    // catalyst: FAIL
            case 0x31: p += rec(0x80, 0x24, 12, 5, 65535)
            case 0x3C: p += rec(0x80, 0x29, 22, 0, 80)
            case 0x41: p += rec(0x80, 0x14, 7, 3, 12)
            case 0xA1: p += rec(0x0B, 0x24, 28, 0, 65535)
            case 0xA2: p += rec(0x0B, 0x24, 27, 0, 65535) + rec(0x0C, 0x24, 44, 0, 65535)
            case 0xA3, 0xA4, 0xA5: p += rec(0x0B, 0x24, 0, 0, 65535) + rec(0x0C, 0x24, 1, 0, 65535)
            default: return []
            }
            out.append(("E", p))
        case 0x09:
            guard b.count >= 2 else { return [] }
            switch b[1] {
            case 0x00:
                out.append(("E", [0x49, 0x00] + bitmap([0x02, 0x04, 0x06, 0x08, 0x0A], base: 0)))
                out.append(("T", [0x49, 0x00] + bitmap([0x04, 0x06, 0x0A], base: 0)))
            case 0x02: out.append(("E", [0x49, 0x02, 0x01] + Array(vin.utf8)))
            case 0x04:
                out.append(("E", [0x49, 0x04, 0x01] + pad("37805-RAA-A630", 16)))
                out.append(("T", [0x49, 0x04, 0x01] + pad("28101-RAY-A120", 16)))
            case 0x06:
                out.append(("E", [0x49, 0x06, 0x01, 0x1A, 0x2B, 0x3C, 0x4D]))
                out.append(("T", [0x49, 0x06, 0x01, 0x99, 0x88, 0x77, 0x66]))
            case 0x08:
                let vals = [412, 980, 61, 340, 0, 0, 77, 340, 0, 0, 55, 340, 0, 0, 33, 120, 70, 340, 0, 0]
                out.append(("E", [0x49, 0x08, UInt8(vals.count)] + vals.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }))
            case 0x0A:
                out.append(("E", [0x49, 0x0A, 0x01] + pad("ECM\0-EngineControl", 20)))
                out.append(("T", [0x49, 0x0A, 0x01] + pad("TCM\0-TransmissionCtl", 20)))
            default: return []
            }
        default:
            out.append(("E", [0x7F, svc, 0x11]))
        }
        return out
    }

    private func pad(_ s: String, _ n: Int) -> [UInt8] {
        let u = Array(s.utf8.prefix(n))
        return u + [UInt8](repeating: 0, count: n - u.count)
    }

    // MARK: Framing

    private func hexs(_ b: [UInt8]) -> [String] { b.map { String(format: "%02X", $0) } }

    private func join(_ t: [String]) -> String { t.joined(separator: spaces ? " " : "") }

    private func format(ecu: String, payload: [UInt8]) -> [String] {
        switch bus {
        case .can11, .can29:
            let header: [String] = bus == .can11
                ? [ecu == "E" ? "7E8" : "7E9"]
                : ["18", "DA", "F1", ecu == "E" ? "10" : "18"]
            if payload.count <= 7 {
                if !headers { return [join(hexs(payload))] }
                var frame = [UInt8(payload.count)] + payload
                frame += [UInt8](repeating: 0x00, count: 8 - frame.count)
                return [join(header + hexs(frame))]
            }
            // ISO-TP multi-frame
            let len = payload.count
            var lines: [String] = []
            if !headers {
                lines.append(String(format: "%03X", len))
                var idx = 0
                var seg = 0
                var chunk = Array(payload.prefix(6)); idx = 6
                lines.append("\(seg): " + hexs(chunk).joined(separator: " "))
                while idx < len {
                    seg = (seg + 1) & 0xF
                    chunk = Array(payload[idx..<min(idx + 7, len)]); idx += 7
                    lines.append(String(format: "%X: ", seg) + hexs(chunk).joined(separator: " "))
                }
                return lines
            }
            lines.append(join(header + hexs([0x10 | UInt8(len >> 8), UInt8(len & 0xFF)] + payload.prefix(6))))
            var idx = 6
            var sn: UInt8 = 1
            while idx < len {
                var chunk = Array(payload[idx..<min(idx + 7, len)])
                chunk += [UInt8](repeating: 0x00, count: 7 - chunk.count)
                lines.append(join(header + hexs([0x20 | sn] + chunk)))
                sn = (sn + 1) & 0x0F
                idx += 7
            }
            return lines
        case .iso9141:
            // Legacy: split into frames. DTC responses: 3 codes per frame. Mode 09: seq + 4 bytes.
            let svc = payload[0]
            var frames: [[UInt8]] = []
            if svc == 0x43 || svc == 0x47 {
                var codes = Array(payload.dropFirst())
                if codes.isEmpty { codes = [0, 0] }
                while !codes.isEmpty {
                    var c = Array(codes.prefix(6)); codes = Array(codes.dropFirst(6))
                    c += [UInt8](repeating: 0, count: 6 - c.count)
                    frames.append([svc] + c)
                }
            } else if svc == 0x49, payload.count > 7 {
                let pid = payload[1]
                var data = Array(payload.dropFirst(3))
                if pid == 0x02 { data = [0, 0, 0] + data }
                var seq: UInt8 = 1
                while !data.isEmpty {
                    var c = Array(data.prefix(4)); data = Array(data.dropFirst(4))
                    c += [UInt8](repeating: 0, count: 4 - c.count)
                    frames.append([0x49, pid, seq] + c)
                    seq += 1
                }
            } else {
                frames = [payload]
            }
            return frames.map { f in
                guard headers else { return join(hexs(f)) }
                let hdr: [UInt8] = [0x48, 0x6B, ecu == "E" ? 0x10 : 0x18]
                let sum = (hdr + f).reduce(0) { ($0 + Int($1)) & 0xFF }
                return join(hexs(hdr + f + [UInt8(sum)]))
            }
        }
    }
}
