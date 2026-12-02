import Foundation

/// One reassembled message from one ECU.
public struct ECUMessage: Sendable, Equatable {
    /// ECU address as shown by the adapter header ("7E8", "10", ...) or "ECU" if headers were off.
    public var ecu: String
    /// Full payload starting with the service response byte (e.g. 0x41).
    public var payload: [UInt8]
    /// Legacy protocols: individual frames (each starting with the response byte). CAN: [payload].
    public var frames: [[UInt8]]

    public init(ecu: String, payload: [UInt8], frames: [[UInt8]]) {
        self.ecu = ecu
        self.payload = payload
        self.frames = frames
    }

    public var isNegative: Bool { payload.first == 0x7F }
}

public enum OBDProtocolFamily: String, Codable, Sendable {
    case can11, can29, legacy, unknown

    public static func from(protocolNumber n: Int?) -> OBDProtocolFamily {
        guard let n else { return .unknown }
        switch n {
        case 1...5: return .legacy
        case 6, 8, 0xB: return .can11
        case 7, 9, 0xA, 0xC: return .can29
        default: return .unknown
        }
    }

    public var isCAN: Bool { self == .can11 || self == .can29 }
}

public enum OBDProtocolInfo {
    public static func name(_ n: Int?) -> String {
        switch n {
        case 1: return "SAE J1850 PWM (41.6 kbaud)"
        case 2: return "SAE J1850 VPW (10.4 kbaud)"
        case 3: return "ISO 9141-2 (5 baud init)"
        case 4: return "ISO 14230-4 KWP (5 baud init)"
        case 5: return "ISO 14230-4 KWP (fast init)"
        case 6: return "ISO 15765-4 CAN (11 bit, 500 kbaud)"
        case 7: return "ISO 15765-4 CAN (29 bit, 500 kbaud)"
        case 8: return "ISO 15765-4 CAN (11 bit, 250 kbaud)"
        case 9: return "ISO 15765-4 CAN (29 bit, 250 kbaud)"
        case 0xA: return "SAE J1939 CAN (29 bit, 250 kbaud)"
        case 0xB: return "User1 CAN (11 bit)"
        case 0xC: return "User2 CAN (11 bit)"
        default: return "Unknown"
        }
    }

    /// Parses an `ATDPN` reply such as "A6" or "6".
    public static func parseDPN(_ s: String) -> Int? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if t.hasPrefix("A"), t.count > 1 { t.removeFirst() }
        return Int(t, radix: 16)
    }
}

public enum ResponseParser {
    static func isHexToken(_ t: Substring) -> Bool {
        !t.isEmpty && t.allSatisfy { $0.isHexDigit }
    }

    /// Splits a line into hex tokens. Handles "spaces off" output too.
    static func tokens(_ line: String, family: OBDProtocolFamily) -> [String]? {
        let parts = line.split(separator: " ")
        guard !parts.isEmpty, parts.allSatisfy(isHexToken) else { return nil }
        if parts.count > 1 { return parts.map(String.init) }
        // Spaces off: one long token.
        var s = String(parts[0])
        var out: [String] = []
        if family == .can11, s.count % 2 == 1, s.count > 3 {
            out.append(String(s.prefix(3)))
            s = String(s.dropFirst(3))
        }
        guard s.count % 2 == 0 else { return [String(parts[0])] }
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            out.append(String(s[i..<j]))
            i = j
        }
        return out
    }

    private struct CANAssembler {
        var expected: Int?
        var data: [UInt8] = []
        var done: [[UInt8]] = []

        mutating func feed(_ b: [UInt8]) {
            guard let pci = b.first else { return }
            switch pci >> 4 {
            case 0:
                let len = Int(pci & 0x0F)
                guard len > 0 else { return }
                done.append(Array(b.dropFirst().prefix(len)))
            case 1:
                guard b.count >= 2 else { return }
                let len = (Int(pci & 0x0F) << 8) | Int(b[1])
                expected = len
                data = Array(b.dropFirst(2))
                if data.count >= len { finish() }
            case 2:
                guard expected != nil else { return }
                data += b.dropFirst()
                if let e = expected, data.count >= e { finish() }
            case 3:
                return // flow control
            default:
                // Adapter did not show a PCI byte: whole line is data.
                done.append(b)
            }
        }

        mutating func finish() {
            if let e = expected { done.append(Array(data.prefix(e))) }
            expected = nil
            data = []
        }

        mutating func flush() {
            // Incomplete multi-frame: keep what we have rather than dropping it.
            if expected != nil, !data.isEmpty { done.append(data) }
            expected = nil
            data = []
        }
    }

    /// Parse adapter lines (headers ON preferred, OFF tolerated) into per-ECU messages.
    public static func parse(lines: [String], service: UInt8, family: OBDProtocolFamily) -> [ECUMessage] {
        let resp = service &+ 0x40
        func isResp(_ t: String) -> Bool {
            guard let b = UInt8(t, radix: 16) else { return false }
            return b == resp || b == 0x7F
        }

        var order: [String] = []
        var can: [String: CANAssembler] = [:]
        var legacy: [String: [[UInt8]]] = [:]
        var headerlessLen: Int?
        var headerlessMulti: [UInt8] = []
        var sawHeaderlessMulti = false

        func note(_ ecu: String) { if !order.contains(ecu) { order.append(ecu) } }

        for line in lines {
            // Headers-off CAN multi-frame: "014" length line, then "0: 49 02 ..." segments.
            if line.count == 3, line.allSatisfy({ $0.isHexDigit }) {
                headerlessLen = Int(line, radix: 16)
                continue
            }
            if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 2 {
                let rest = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if let t = tokens(rest, family: .unknown) {
                    headerlessMulti += t.compactMap { UInt8($0, radix: 16) }
                    sawHeaderlessMulti = true
                }
                continue
            }
            guard let t = tokens(line, family: family) else { continue }

            if t[0].count == 3 && t.count >= 2 {
                // CAN 11-bit header
                let ecu = t[0]
                note(ecu)
                can[ecu, default: CANAssembler()].feed(t.dropFirst().compactMap { UInt8($0, radix: 16) })
            } else if t.count >= 6, t[0] == "18", t[1] == "DA" || t[1] == "DB" {
                // CAN 29-bit header "18 DA F1 10"
                let ecu = t[3]
                note(ecu)
                can[ecu, default: CANAssembler()].feed(t.dropFirst(4).compactMap { UInt8($0, radix: 16) })
            } else if t.count >= 5, isResp(t[3]), !isResp(t[0]) || family == .legacy {
                // Legacy header: 3 header bytes, data..., checksum
                let ecu = t[2]
                note(ecu)
                let data = t[3..<(t.count - 1)].compactMap { UInt8($0, radix: 16) }
                legacy[ecu, default: []].append(data)
            } else {
                // No header
                let ecu = "ECU"
                note(ecu)
                legacy[ecu, default: []].append(t.compactMap { UInt8($0, radix: 16) })
            }
        }

        var out: [ECUMessage] = []
        if sawHeaderlessMulti {
            let payload = headerlessLen.map { Array(headerlessMulti.prefix($0)) } ?? headerlessMulti
            out.append(ECUMessage(ecu: "ECU", payload: payload, frames: [payload]))
            order.removeAll { $0 == "ECU" && legacy["ECU"] == nil }
        }
        for ecu in order {
            if var a = can[ecu] {
                a.flush()
                for p in a.done where !p.isEmpty {
                    out.append(ECUMessage(ecu: ecu, payload: p, frames: [p]))
                }
            }
            if let frames = legacy[ecu] {
                let valid = frames.filter { !$0.isEmpty }
                if family.isCAN && valid.count > 1 {
                    // Headers off on CAN: each line is its own message.
                    for f in valid { out.append(ECUMessage(ecu: ecu, payload: f, frames: [f])) }
                } else if !valid.isEmpty {
                    out.append(ECUMessage(ecu: ecu, payload: valid.flatMap { $0 }, frames: valid))
                }
            }
        }
        // Drop "response pending" placeholders.
        out.removeAll { $0.payload.count >= 3 && $0.payload[0] == 0x7F && $0.payload[2] == 0x78 }
        return out.sorted { a, b in
            if a.ecu.count != b.ecu.count { return a.ecu.count > b.ecu.count }
            return a.ecu < b.ecu
        }
    }
}
