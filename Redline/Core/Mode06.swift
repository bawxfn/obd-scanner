import Foundation

/// One on-board monitoring test result (Mode 06, ISO 15765-4 CAN format).
public struct Mode06Result: Codable, Hashable, Identifiable, Sendable {
    public var id: String { "\(ecu)-\(String(format: "%02X%02X", mid, tid))" }
    public var ecu: String
    public var mid: UInt8
    public var tid: UInt8
    public var uasid: UInt8
    public var monitor: String
    public var test: String
    public var rawValue: Int
    public var rawMin: Int
    public var rawMax: Int
    public var value: Double
    public var min: Double
    public var max: Double
    public var unit: String
    public var passed: Bool

    public var midHex: String { String(format: "%02X", mid) }
    public var tidHex: String { String(format: "%02X", tid) }
}

public enum Mode06 {
    /// Parse a Mode 06 CAN payload: 46 [MID TID UAS VAL(2) MIN(2) MAX(2)]...
    public static func parse(_ msg: ECUMessage) -> [Mode06Result] {
        let p = Array(msg.payload.dropFirst())
        var out: [Mode06Result] = []
        var i = 0
        while i + 9 <= p.count {
            let mid = p[i], tid = p[i + 1], uas = p[i + 2]
            if mid % 0x20 == 0 { break } // supported-MID bitmap response, not a test
            let scale = UAS.lookup(uas)
            let signed = uas >= 0x80
            func rawAt(_ j: Int) -> Int {
                let u = UInt16(p[j]) << 8 | UInt16(p[j + 1])
                return signed ? Int(Int16(bitPattern: u)) : Int(u)
            }
            let v = rawAt(i + 3), lo = rawAt(i + 5), hi = rawAt(i + 7)
            out.append(Mode06Result(ecu: msg.ecu, mid: mid, tid: tid, uasid: uas,
                                    monitor: monitorName(mid), test: testName(mid: mid, tid: tid),
                                    rawValue: v, rawMin: lo, rawMax: hi,
                                    value: scale.apply(v), min: scale.apply(lo), max: scale.apply(hi),
                                    unit: scale.unit, passed: v >= lo && v <= hi))
            i += 9
        }
        return out
    }

    public static func monitorName(_ mid: UInt8) -> String {
        let o2 = ["B1S1", "B1S2", "B1S3", "B1S4", "B2S1", "B2S2", "B2S3", "B2S4", "B3S1", "B3S2", "B3S3", "B3S4", "B4S1", "B4S2", "B4S3", "B4S4"]
        switch mid {
        case 0x01...0x10: return "Oxygen Sensor Monitor \(o2[Int(mid) - 1])"
        case 0x21...0x24: return "Catalyst Monitor Bank \(mid - 0x20)"
        case 0x31...0x34: return "EGR Monitor Bank \(mid - 0x30)"
        case 0x35...0x38: return "VVT Monitor Bank \(mid - 0x34)"
        case 0x39: return "EVAP Monitor (Cap Off / 0.150\")"
        case 0x3A: return "EVAP Monitor (0.090\")"
        case 0x3B: return "EVAP Monitor (0.040\")"
        case 0x3C: return "EVAP Monitor (0.020\")"
        case 0x3D: return "Purge Flow Monitor"
        case 0x41...0x50: return "Oxygen Sensor Heater Monitor \(o2[Int(mid) - 0x41])"
        case 0x61...0x64: return "Heated Catalyst Monitor Bank \(mid - 0x60)"
        case 0x71...0x74: return "Secondary Air Monitor \(mid - 0x70)"
        case 0x81...0x84: return "Fuel System Monitor Bank \(mid - 0x80)"
        case 0x85, 0x86: return "Boost Pressure Control Monitor Bank \(mid - 0x84)"
        case 0x90, 0x91: return "NOx Adsorber Monitor Bank \(mid - 0x8F)"
        case 0x98, 0x99: return "NOx/SCR Catalyst Monitor Bank \(mid - 0x97)"
        case 0xA1: return "Misfire Monitor — General Data"
        case 0xA2...0xAD: return "Misfire Cylinder \(mid - 0xA1)"
        case 0xB0, 0xB1: return "PM Filter Monitor Bank \(mid - 0xAF)"
        default: return String(format: "Monitor ID %02X", mid)
        }
    }

    public static func testName(mid: UInt8, tid: UInt8) -> String {
        if (0xA1...0xAD).contains(mid) {
            switch tid {
            case 0x0B: return "Misfire count — average of last 10 drive cycles (EWMA)"
            case 0x0C: return "Misfire count — last/current drive cycle"
            default: break
            }
        }
        switch tid {
        case 0x01: return "Rich-to-lean sensor threshold voltage"
        case 0x02: return "Lean-to-rich sensor threshold voltage"
        case 0x03: return "Low sensor voltage for switch time calculation"
        case 0x04: return "High sensor voltage for switch time calculation"
        case 0x05: return "Rich-to-lean sensor switch time"
        case 0x06: return "Lean-to-rich sensor switch time"
        case 0x07: return "Minimum sensor voltage for test cycle"
        case 0x08: return "Maximum sensor voltage for test cycle"
        case 0x09: return "Time between sensor transitions"
        case 0x0A: return "Sensor period"
        case 0x0B: return "EWMA misfire counts (last 10 cycles)"
        case 0x0C: return "Misfire counts (last/current cycle)"
        default: return String(format: "Test ID %02X", Int(tid)) + (tid >= 0x80 ? " (manufacturer-defined)" : "")
        }
    }
}

/// Unit and Scaling IDs (SAE J1979 Appendix E).
public struct UAS: Sendable {
    public var factor: Double
    public var offset: Double
    public var unit: String

    public func apply(_ raw: Int) -> Double { Double(raw) * factor + offset }

    public static func lookup(_ id: UInt8) -> UAS {
        table[id] ?? UAS(factor: 1, offset: 0, unit: String(format: "UAS %02X raw", id))
    }

    static let table: [UInt8: UAS] = [
        0x01: UAS(factor: 1, offset: 0, unit: ""),
        0x02: UAS(factor: 0.1, offset: 0, unit: ""),
        0x03: UAS(factor: 0.01, offset: 0, unit: ""),
        0x04: UAS(factor: 0.001, offset: 0, unit: ""),
        0x05: UAS(factor: 0.0000305, offset: 0, unit: ""),
        0x06: UAS(factor: 0.000305, offset: 0, unit: ""),
        0x07: UAS(factor: 0.25, offset: 0, unit: "rpm"),
        0x08: UAS(factor: 0.01, offset: 0, unit: "km/h"),
        0x09: UAS(factor: 1, offset: 0, unit: "km/h"),
        0x0A: UAS(factor: 0.122, offset: 0, unit: "mV"),
        0x0B: UAS(factor: 0.001, offset: 0, unit: "V"),
        0x0C: UAS(factor: 0.01, offset: 0, unit: "V"),
        0x0D: UAS(factor: 0.00390625, offset: 0, unit: "mA"),
        0x0E: UAS(factor: 0.001, offset: 0, unit: "A"),
        0x0F: UAS(factor: 0.01, offset: 0, unit: "A"),
        0x10: UAS(factor: 1, offset: 0, unit: "ms"),
        0x11: UAS(factor: 100, offset: 0, unit: "ms"),
        0x12: UAS(factor: 1, offset: 0, unit: "s"),
        0x13: UAS(factor: 1, offset: 0, unit: "mΩ"),
        0x14: UAS(factor: 1, offset: 0, unit: "Ω"),
        0x15: UAS(factor: 1, offset: 0, unit: "kΩ"),
        0x16: UAS(factor: 0.1, offset: -40, unit: "°C"),
        0x17: UAS(factor: 0.01, offset: 0, unit: "kPa"),
        0x18: UAS(factor: 0.0117, offset: 0, unit: "kPa"),
        0x19: UAS(factor: 0.079, offset: 0, unit: "kPa"),
        0x1A: UAS(factor: 1, offset: 0, unit: "kPa"),
        0x1B: UAS(factor: 10, offset: 0, unit: "kPa"),
        0x1C: UAS(factor: 0.01, offset: 0, unit: "°"),
        0x1D: UAS(factor: 0.5, offset: 0, unit: "°"),
        0x1E: UAS(factor: 0.0000305, offset: 0, unit: "λ"),
        0x1F: UAS(factor: 0.05, offset: 0, unit: "A/F"),
        0x20: UAS(factor: 0.0039062, offset: 0, unit: "ratio"),
        0x21: UAS(factor: 1, offset: 0, unit: "mHz"),
        0x22: UAS(factor: 1, offset: 0, unit: "Hz"),
        0x23: UAS(factor: 1, offset: 0, unit: "kHz"),
        0x24: UAS(factor: 1, offset: 0, unit: "counts"),
        0x25: UAS(factor: 1, offset: 0, unit: "km"),
        0x26: UAS(factor: 0.1, offset: 0, unit: "mV/ms"),
        0x27: UAS(factor: 0.01, offset: 0, unit: "g/s"),
        0x28: UAS(factor: 1, offset: 0, unit: "g/s"),
        0x29: UAS(factor: 0.25, offset: 0, unit: "Pa/s"),
        0x2A: UAS(factor: 0.001, offset: 0, unit: "kg/h"),
        0x2B: UAS(factor: 1, offset: 0, unit: "switches"),
        0x2C: UAS(factor: 0.01, offset: 0, unit: "g/cyl"),
        0x2D: UAS(factor: 0.01, offset: 0, unit: "mg/stroke"),
        0x2E: UAS(factor: 1, offset: 0, unit: "bool"),
        0x2F: UAS(factor: 0.01, offset: 0, unit: "%"),
        0x30: UAS(factor: 0.001526, offset: 0, unit: "%"),
        0x31: UAS(factor: 0.001, offset: 0, unit: "L"),
        0x32: UAS(factor: 0.0000305, offset: 0, unit: "in"),
        0x33: UAS(factor: 0.00024414, offset: 0, unit: "ratio"),
        0x34: UAS(factor: 1, offset: 0, unit: "min"),
        0x35: UAS(factor: 10, offset: 0, unit: "ms"),
        0x36: UAS(factor: 0.01, offset: 0, unit: "g"),
        0x37: UAS(factor: 0.1, offset: 0, unit: "g"),
        0x38: UAS(factor: 1, offset: 0, unit: "g"),
        0x39: UAS(factor: 0.01, offset: -327.68, unit: "%"),
        0x81: UAS(factor: 1, offset: 0, unit: ""),
        0x82: UAS(factor: 0.1, offset: 0, unit: ""),
        0x83: UAS(factor: 0.01, offset: 0, unit: ""),
        0x84: UAS(factor: 0.001, offset: 0, unit: ""),
        0x85: UAS(factor: 0.0000305, offset: 0, unit: ""),
        0x86: UAS(factor: 0.000305, offset: 0, unit: ""),
        0x8A: UAS(factor: 0.122, offset: 0, unit: "mV"),
        0x8B: UAS(factor: 0.001, offset: 0, unit: "V"),
        0x8C: UAS(factor: 0.01, offset: 0, unit: "V"),
        0x8D: UAS(factor: 0.00390625, offset: 0, unit: "mA"),
        0x8E: UAS(factor: 0.001, offset: 0, unit: "A"),
        0x90: UAS(factor: 1, offset: 0, unit: "ms"),
        0x96: UAS(factor: 0.1, offset: 0, unit: "°C"),
        0x9C: UAS(factor: 0.01, offset: 0, unit: "°"),
        0x9D: UAS(factor: 0.5, offset: 0, unit: "°"),
        0xA8: UAS(factor: 1, offset: 0, unit: "g/s"),
        0xA9: UAS(factor: 0.25, offset: 0, unit: "Pa/s"),
        0xAD: UAS(factor: 0.01, offset: 0, unit: "mg/stroke"),
        0xAF: UAS(factor: 0.01, offset: 0, unit: "%"),
        0xB0: UAS(factor: 0.003052, offset: 0, unit: "%"),
        0xFC: UAS(factor: 0.01, offset: 0, unit: "kPa"),
        0xFD: UAS(factor: 0.001, offset: 0, unit: "kPa"),
        0xFE: UAS(factor: 0.25, offset: 0, unit: "Pa"),
    ]
}
