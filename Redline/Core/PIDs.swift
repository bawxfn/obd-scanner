import Foundation

public struct PIDValue: Codable, Hashable, Sendable {
    /// Sub-label for multi-value PIDs ("Voltage", "Sensor 2"); empty for the primary value.
    public var label: String
    public var value: Double?
    public var unit: String
    public var text: String?

    public init(label: String = "", value: Double? = nil, unit: String = "", text: String? = nil) {
        self.label = label
        self.value = value
        self.unit = unit
        self.text = text
    }
}

public enum PIDCategory: String, Codable, CaseIterable, Sendable {
    case engine = "Engine"
    case fuel = "Fuel"
    case air = "Air & Intake"
    case temperature = "Temperature"
    case oxygen = "Oxygen Sensors"
    case emissions = "Emissions"
    case electrical = "Electrical"
    case vehicle = "Vehicle"
    case status = "Status"
    case diesel = "Diesel / Turbo"
    case other = "Other"
}

public struct PIDDefinition: Sendable {
    public let pid: UInt8
    public let name: String
    public let short: String
    /// Number of data bytes. Used to split multi-PID responses.
    public let bytes: Int
    public let unit: String
    public let range: ClosedRange<Double>?
    public let category: PIDCategory
    /// True if the value changes while driving (worth polling).
    public let isLive: Bool
    let decoder: @Sendable ([UInt8]) -> [PIDValue]

    public func decode(_ data: [UInt8]) -> [PIDValue] {
        guard data.count >= bytes else {
            return [PIDValue(label: "Raw", text: Hex.string(data))]
        }
        return decoder(Array(data.prefix(bytes)))
    }

    public var hex: String { String(format: "%02X", pid) }
}

public enum Hex {
    public static func string(_ bytes: [UInt8], separator: String = " ") -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: separator)
    }

    public static func bytes(_ s: String) -> [UInt8] {
        let clean = s.replacingOccurrences(of: " ", with: "")
        var out: [UInt8] = []
        var i = clean.startIndex
        while i < clean.endIndex, let j = clean.index(i, offsetBy: 2, limitedBy: clean.endIndex) {
            if let b = UInt8(clean[i..<j], radix: 16) { out.append(b) }
            i = j
        }
        return out
    }
}

// MARK: - Decoding helpers

@inline(__always) func u16(_ d: [UInt8], _ i: Int = 0) -> Double { Double(Int(d[i]) << 8 | Int(d[i + 1])) }
@inline(__always) func s16(_ d: [UInt8], _ i: Int = 0) -> Double { Double(Int16(bitPattern: UInt16(d[i]) << 8 | UInt16(d[i + 1]))) }
@inline(__always) func u32(_ d: [UInt8], _ i: Int = 0) -> Double {
    Double(UInt32(d[i]) << 24 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 8 | UInt32(d[i + 3]))
}
@inline(__always) func pct(_ a: UInt8) -> Double { Double(a) * 100 / 255 }
@inline(__always) func trim(_ a: UInt8) -> Double { Double(a) * 100 / 128 - 100 }
@inline(__always) func temp(_ a: UInt8) -> Double { Double(a) - 40 }

private func one(_ v: Double, _ unit: String) -> [PIDValue] { [PIDValue(value: v, unit: unit)] }
private func raw(_ d: [UInt8]) -> [PIDValue] { [PIDValue(label: "Raw", text: Hex.string(d))] }

/// Supported-PID bitmap decoding (4 bytes -> PIDs base+1 ... base+32).
public func decodeSupportedBitmap(_ d: [UInt8], base: UInt8) -> [UInt8] {
    var out: [UInt8] = []
    for (i, byte) in d.prefix(4).enumerated() {
        for bit in 0..<8 where byte & (0x80 >> bit) != 0 {
            out.append(base &+ UInt8(i * 8 + bit + 1))
        }
    }
    return out
}

// MARK: - Mode 01 table

public enum PIDRegistry {
    public static let all: [UInt8: PIDDefinition] = {
        var m: [UInt8: PIDDefinition] = [:]
        for d in build() { m[d.pid] = d }
        return m
    }()

    public static func definition(_ pid: UInt8) -> PIDDefinition? { all[pid] }

    public static func isSupportBitmap(_ pid: UInt8) -> Bool { pid % 0x20 == 0 }

    static let o2Names = ["B1S1", "B1S2", "B1S3", "B1S4", "B2S1", "B2S2", "B2S3", "B2S4"]

    private static func d(_ pid: UInt8, _ bytes: Int, _ name: String, _ short: String, _ unit: String,
                          _ range: ClosedRange<Double>?, _ cat: PIDCategory, live: Bool = true,
                          _ f: @escaping @Sendable ([UInt8]) -> [PIDValue]) -> PIDDefinition {
        PIDDefinition(pid: pid, name: name, short: short, bytes: bytes, unit: unit, range: range,
                      category: cat, isLive: live, decoder: f)
    }

    // swiftlint:disable function_body_length
    static func build() -> [PIDDefinition] {
        var list: [PIDDefinition] = []

        for base in stride(from: 0, through: 0xE0, by: 0x20) {
            let b = UInt8(base)
            list.append(d(b, 4, String(format: "Supported PIDs %02X-%02X", base + 1, base + 0x20), "Supported", "", nil, .status, live: false) { data in
                [PIDValue(label: "PIDs", text: decodeSupportedBitmap(data, base: b).map { String(format: "%02X", $0) }.joined(separator: " "))]
            })
        }

        list.append(d(0x01, 4, "Monitor status since DTCs cleared", "Monitors", "", nil, .status, live: false) { data in
            let s = MonitorStatus.decode(data)
            return [PIDValue(label: "MIL", value: s.milOn ? 1 : 0, text: s.milOn ? "ON" : "OFF"),
                    PIDValue(label: "DTC count", value: Double(s.dtcCount)),
                    PIDValue(label: "Ignition", text: s.ignition.rawValue),
                    PIDValue(label: "Incomplete monitors", value: Double(s.monitors.filter { $0.available && !$0.complete }.count))]
        })
        list.append(d(0x02, 2, "DTC that caused freeze frame", "FF DTC", "", nil, .status, live: false) { data in
            [PIDValue(text: DTC.decode(data[0], data[1]) ?? "None")]
        })
        list.append(d(0x03, 2, "Fuel system status", "Fuel Sys", "", nil, .fuel) { data in
            [PIDValue(label: "System 1", value: Double(data[0]), text: FuelSystemStatus.text(data[0])),
             PIDValue(label: "System 2", value: Double(data[1]), text: FuelSystemStatus.text(data[1]))]
        })
        list.append(d(0x04, 1, "Calculated engine load", "Load", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x05, 1, "Engine coolant temperature", "Coolant", "°C", -40...215, .temperature) { one(temp($0[0]), "°C") })
        list.append(d(0x06, 1, "Short term fuel trim — Bank 1", "STFT B1", "%", -100...99.2, .fuel) { one(trim($0[0]), "%") })
        list.append(d(0x07, 1, "Long term fuel trim — Bank 1", "LTFT B1", "%", -100...99.2, .fuel) { one(trim($0[0]), "%") })
        list.append(d(0x08, 1, "Short term fuel trim — Bank 2", "STFT B2", "%", -100...99.2, .fuel) { one(trim($0[0]), "%") })
        list.append(d(0x09, 1, "Long term fuel trim — Bank 2", "LTFT B2", "%", -100...99.2, .fuel) { one(trim($0[0]), "%") })
        list.append(d(0x0A, 1, "Fuel pressure (gauge)", "Fuel Press", "kPa", 0...765, .fuel) { one(Double($0[0]) * 3, "kPa") })
        list.append(d(0x0B, 1, "Intake manifold absolute pressure", "MAP", "kPa", 0...255, .air) { one(Double($0[0]), "kPa") })
        list.append(d(0x0C, 2, "Engine speed", "RPM", "rpm", 0...8000, .engine) { one(u16($0) / 4, "rpm") })
        list.append(d(0x0D, 1, "Vehicle speed", "Speed", "km/h", 0...255, .vehicle) { one(Double($0[0]), "km/h") })
        list.append(d(0x0E, 1, "Timing advance", "Timing", "°", -64...63.5, .engine) { one(Double($0[0]) / 2 - 64, "°") })
        list.append(d(0x0F, 1, "Intake air temperature", "IAT", "°C", -40...215, .temperature) { one(temp($0[0]), "°C") })
        list.append(d(0x10, 2, "Mass air flow rate", "MAF", "g/s", 0...655.35, .air) { one(u16($0) / 100, "g/s") })
        list.append(d(0x11, 1, "Throttle position", "Throttle", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x12, 1, "Commanded secondary air status", "Sec Air", "", nil, .emissions) { data in
            let t: String
            switch data[0] {
            case 1: t = "Upstream"
            case 2: t = "Downstream of catalytic converter"
            case 4: t = "From outside atmosphere or off"
            case 8: t = "Pump commanded on for diagnostics"
            default: t = String(format: "0x%02X", data[0])
            }
            return [PIDValue(text: t)]
        })
        list.append(d(0x13, 1, "Oxygen sensors present (2 banks)", "O2 Present", "", nil, .oxygen, live: false) { data in
            let present = (0..<8).filter { data[0] & (1 << $0) != 0 }.map { o2Names[$0] }
            return [PIDValue(text: present.isEmpty ? "None" : present.joined(separator: ", "))]
        })
        for i in 0..<8 {
            let pid = UInt8(0x14 + i)
            list.append(d(pid, 2, "O2 sensor \(o2Names[i]) voltage / trim", "O2 \(o2Names[i])", "V", 0...1.275, .oxygen) { data in
                var v = [PIDValue(value: Double(data[0]) / 200, unit: "V")]
                if data[1] != 0xFF { v.append(PIDValue(label: "Short term trim", value: trim(data[1]), unit: "%")) }
                return v
            })
        }
        list.append(d(0x1C, 1, "OBD standard this vehicle conforms to", "OBD Std", "", nil, .status, live: false) { data in
            [PIDValue(value: Double(data[0]), text: OBDStandard.text(data[0]))]
        })
        list.append(d(0x1D, 1, "Oxygen sensors present (4 banks)", "O2 Present 4B", "", nil, .oxygen, live: false) { data in
            let names = ["B1S1", "B1S2", "B2S1", "B2S2", "B3S1", "B3S2", "B4S1", "B4S2"]
            let present = (0..<8).filter { data[0] & (1 << $0) != 0 }.map { names[$0] }
            return [PIDValue(text: present.isEmpty ? "None" : present.joined(separator: ", "))]
        })
        list.append(d(0x1E, 1, "Auxiliary input status (PTO)", "PTO", "", nil, .status) { data in
            [PIDValue(text: data[0] & 1 != 0 ? "PTO active" : "PTO inactive")]
        })
        list.append(d(0x1F, 2, "Run time since engine start", "Run Time", "s", 0...65535, .engine) { one(u16($0), "s") })
        list.append(d(0x21, 2, "Distance traveled with MIL on", "Dist MIL", "km", 0...65535, .status, live: false) { one(u16($0), "km") })
        list.append(d(0x22, 2, "Fuel rail pressure (relative to vacuum)", "Rail Press", "kPa", 0...5177, .fuel) { one(u16($0) * 0.079, "kPa") })
        list.append(d(0x23, 2, "Fuel rail gauge pressure", "Rail Gauge", "kPa", 0...655350, .fuel) { one(u16($0) * 10, "kPa") })
        for i in 0..<8 {
            let pid = UInt8(0x24 + i)
            list.append(d(pid, 4, "O2 sensor \(o2Names[i]) lambda / voltage", "λ \(o2Names[i])", "λ", 0...2, .oxygen) { data in
                [PIDValue(value: u16(data) * 2 / 65536, unit: "λ"),
                 PIDValue(label: "Voltage", value: u16(data, 2) * 8 / 65536, unit: "V")]
            })
        }
        list.append(d(0x2C, 1, "Commanded EGR", "Cmd EGR", "%", 0...100, .emissions) { one(pct($0[0]), "%") })
        list.append(d(0x2D, 1, "EGR error", "EGR Err", "%", -100...99.2, .emissions) { one(trim($0[0]), "%") })
        list.append(d(0x2E, 1, "Commanded evaporative purge", "EVAP Purge", "%", 0...100, .emissions) { one(pct($0[0]), "%") })
        list.append(d(0x2F, 1, "Fuel tank level", "Fuel Level", "%", 0...100, .fuel) { one(pct($0[0]), "%") })
        list.append(d(0x30, 1, "Warm-ups since codes cleared", "Warm-ups", "", 0...255, .status, live: false) { one(Double($0[0]), "") })
        list.append(d(0x31, 2, "Distance traveled since codes cleared", "Dist Clr", "km", 0...65535, .status, live: false) { one(u16($0), "km") })
        list.append(d(0x32, 2, "Evap system vapor pressure", "EVAP Press", "Pa", -8192...8192, .emissions) { one(s16($0) / 4, "Pa") })
        list.append(d(0x33, 1, "Absolute barometric pressure", "Baro", "kPa", 0...255, .air) { one(Double($0[0]), "kPa") })
        for i in 0..<8 {
            let pid = UInt8(0x34 + i)
            list.append(d(pid, 4, "O2 sensor \(o2Names[i]) lambda / current", "λ \(o2Names[i]) mA", "λ", 0...2, .oxygen) { data in
                [PIDValue(value: u16(data) * 2 / 65536, unit: "λ"),
                 PIDValue(label: "Current", value: u16(data, 2) / 256 - 128, unit: "mA")]
            })
        }
        let catNames = [(0x3C, "Bank 1, Sensor 1"), (0x3D, "Bank 2, Sensor 1"), (0x3E, "Bank 1, Sensor 2"), (0x3F, "Bank 2, Sensor 2")]
        for (pid, n) in catNames {
            list.append(d(UInt8(pid), 2, "Catalyst temperature \(n)", "Cat \(n.replacingOccurrences(of: "Bank ", with: "B").replacingOccurrences(of: ", Sensor ", with: "S"))", "°C", -40...1200, .temperature) {
                one(u16($0) / 10 - 40, "°C")
            })
        }
        list.append(d(0x41, 4, "Monitor status this drive cycle", "Monitors (cycle)", "", nil, .status, live: false) { data in
            let s = MonitorStatus.decode(data)
            return [PIDValue(label: "Incomplete monitors", value: Double(s.monitors.filter { $0.available && !$0.complete }.count))]
        })
        list.append(d(0x42, 2, "Control module voltage", "ECU Volts", "V", 0...20, .electrical) { one(u16($0) / 1000, "V") })
        list.append(d(0x43, 2, "Absolute load value", "Abs Load", "%", 0...200, .engine) { one(u16($0) * 100 / 255, "%") })
        list.append(d(0x44, 2, "Commanded air-fuel equivalence ratio", "Cmd λ", "λ", 0...2, .fuel) { one(u16($0) * 2 / 65536, "λ") })
        list.append(d(0x45, 1, "Relative throttle position", "Rel Throttle", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x46, 1, "Ambient air temperature", "Ambient", "°C", -40...215, .temperature) { one(temp($0[0]), "°C") })
        list.append(d(0x47, 1, "Absolute throttle position B", "Throttle B", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x48, 1, "Absolute throttle position C", "Throttle C", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x49, 1, "Accelerator pedal position D", "Pedal D", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x4A, 1, "Accelerator pedal position E", "Pedal E", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x4B, 1, "Accelerator pedal position F", "Pedal F", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x4C, 1, "Commanded throttle actuator", "Cmd Throttle", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x4D, 2, "Time run with MIL on", "Time MIL", "min", 0...65535, .status, live: false) { one(u16($0), "min") })
        list.append(d(0x4E, 2, "Time since trouble codes cleared", "Time Clr", "min", 0...65535, .status, live: false) { one(u16($0), "min") })
        list.append(d(0x4F, 4, "Maximum values (λ, O2 V, O2 mA, MAP)", "Max Values", "", nil, .other, live: false) { data in
            [PIDValue(label: "Max equivalence ratio", value: Double(data[0])),
             PIDValue(label: "Max O2 voltage", value: Double(data[1]), unit: "V"),
             PIDValue(label: "Max O2 current", value: Double(data[2]), unit: "mA"),
             PIDValue(label: "Max MAP", value: Double(data[3]) * 10, unit: "kPa")]
        })
        list.append(d(0x50, 4, "Maximum MAF air flow rate", "Max MAF", "g/s", nil, .air, live: false) { one(Double($0[0]) * 10, "g/s") })
        list.append(d(0x51, 1, "Fuel type", "Fuel Type", "", nil, .fuel, live: false) { data in
            [PIDValue(value: Double(data[0]), text: FuelType.text(data[0]))]
        })
        list.append(d(0x52, 1, "Ethanol fuel percentage", "Ethanol", "%", 0...100, .fuel) { one(pct($0[0]), "%") })
        list.append(d(0x53, 2, "Absolute evap system vapor pressure", "EVAP Abs", "kPa", 0...327.675, .emissions) { one(u16($0) / 200, "kPa") })
        list.append(d(0x54, 2, "Evap system vapor pressure", "EVAP Press 2", "Pa", -32768...32767, .emissions) { one(s16($0), "Pa") })
        let secTrims: [(UInt8, String, String)] = [(0x55, "Short term secondary O2 trim", "STST"), (0x56, "Long term secondary O2 trim", "LTST"),
                                                   (0x57, "Short term secondary O2 trim", "STST"), (0x58, "Long term secondary O2 trim", "LTST")]
        for (pid, n, s) in secTrims {
            let banks = pid <= 0x56 ? ("Bank 1", "Bank 3") : ("Bank 2", "Bank 4")
            list.append(d(pid, 2, "\(n) — \(banks.0) / \(banks.1)", "\(s) \(banks.0.replacingOccurrences(of: "Bank ", with: "B"))", "%", -100...99.2, .fuel) { data in
                [PIDValue(value: trim(data[0]), unit: "%"), PIDValue(label: banks.1, value: trim(data[1]), unit: "%")]
            })
        }
        list.append(d(0x59, 2, "Fuel rail absolute pressure", "Rail Abs", "kPa", 0...655350, .fuel) { one(u16($0) * 10, "kPa") })
        list.append(d(0x5A, 1, "Relative accelerator pedal position", "Rel Pedal", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x5B, 1, "Hybrid battery pack remaining life", "Hybrid Batt", "%", 0...100, .electrical) { one(pct($0[0]), "%") })
        list.append(d(0x5C, 1, "Engine oil temperature", "Oil Temp", "°C", -40...210, .temperature) { one(temp($0[0]), "°C") })
        list.append(d(0x5D, 2, "Fuel injection timing", "Inj Timing", "°", -210...302, .fuel) { one(u16($0) / 128 - 210, "°") })
        list.append(d(0x5E, 2, "Engine fuel rate", "Fuel Rate", "L/h", 0...3212.75, .fuel) { one(u16($0) / 20, "L/h") })
        list.append(d(0x5F, 1, "Emission requirements", "Emission Std", "", nil, .status, live: false) { data in
            [PIDValue(value: Double(data[0]), text: String(format: "0x%02X", data[0]))]
        })
        list.append(d(0x61, 1, "Driver's demand engine torque", "Demand Tq", "%", -125...130, .engine) { one(Double($0[0]) - 125, "%") })
        list.append(d(0x62, 1, "Actual engine torque", "Actual Tq", "%", -125...130, .engine) { one(Double($0[0]) - 125, "%") })
        list.append(d(0x63, 2, "Engine reference torque", "Ref Torque", "N·m", 0...65535, .engine, live: false) { one(u16($0), "N·m") })
        list.append(d(0x64, 5, "Engine percent torque data", "Torque Pts", "%", nil, .engine, live: false) { data in
            ["Idle", "Point 1", "Point 2", "Point 3", "Point 4"].enumerated().map { PIDValue(label: $1, value: Double(data[$0]) - 125, unit: "%") }
        })
        list.append(d(0x65, 2, "Auxiliary input/output supported", "Aux I/O", "", nil, .other, live: false) { raw($0) })
        list.append(d(0x66, 5, "Mass air flow sensor A/B", "MAF A/B", "g/s", 0...2048, .air) { data in
            var v: [PIDValue] = []
            if data[0] & 1 != 0 { v.append(PIDValue(label: "Sensor A", value: u16(data, 1) / 32, unit: "g/s")) }
            if data[0] & 2 != 0 { v.append(PIDValue(label: "Sensor B", value: u16(data, 3) / 32, unit: "g/s")) }
            return v.isEmpty ? raw(data) : v
        })
        list.append(d(0x67, 3, "Engine coolant temperature (sensors 1-2)", "Coolant 1/2", "°C", -40...215, .temperature) { data in
            var v: [PIDValue] = []
            if data[0] & 1 != 0 { v.append(PIDValue(label: "Sensor 1", value: temp(data[1]), unit: "°C")) }
            if data[0] & 2 != 0 { v.append(PIDValue(label: "Sensor 2", value: temp(data[2]), unit: "°C")) }
            return v.isEmpty ? raw(data) : v
        })
        list.append(d(0x68, 3, "Intake air temperature (sensors 1-2)", "IAT 1/2", "°C", -40...215, .temperature) { data in
            var v: [PIDValue] = []
            if data[0] & 1 != 0 { v.append(PIDValue(label: "Sensor 1", value: temp(data[1]), unit: "°C")) }
            if data[0] & 2 != 0 { v.append(PIDValue(label: "Sensor 2", value: temp(data[2]), unit: "°C")) }
            return v.isEmpty ? raw(data) : v
        })
        let rawOnly: [(UInt8, Int, String, PIDCategory)] = [
            (0x69, 7, "Actual/commanded EGR and EGR error", .emissions),
            (0x6A, 5, "Commanded diesel intake air flow", .diesel),
            (0x6B, 5, "Exhaust gas recirculation temperature", .emissions),
            (0x6C, 5, "Commanded throttle actuator control", .engine),
            (0x6D, 11, "Fuel pressure control system", .fuel),
            (0x6E, 9, "Injection pressure control system", .diesel),
            (0x6F, 3, "Turbocharger compressor inlet pressure", .diesel),
            (0x70, 10, "Boost pressure control", .diesel),
            (0x71, 6, "Variable geometry turbo control", .diesel),
            (0x72, 5, "Wastegate control", .diesel),
            (0x73, 5, "Exhaust pressure", .emissions),
            (0x75, 7, "Turbocharger temperature A", .diesel),
            (0x76, 7, "Turbocharger temperature B", .diesel),
            (0x77, 5, "Charge air cooler temperature", .diesel),
            (0x7A, 7, "Diesel particulate filter A", .diesel),
            (0x7B, 7, "Diesel particulate filter B", .diesel),
            (0x7D, 1, "NOx NTE control area status", .emissions),
            (0x7E, 1, "PM NTE control area status", .emissions),
            (0x81, 41, "Engine run time for AECD #1-5", .other),
            (0x82, 41, "Engine run time for AECD #6-10", .other),
            (0x83, 9, "NOx sensor", .emissions),
            (0x85, 10, "NOx reagent system", .emissions),
            (0x86, 5, "Particulate matter sensor", .emissions),
            (0x87, 5, "Intake manifold absolute pressure (A/B)", .air),
            (0x88, 13, "SCR inducement system", .emissions),
            (0x89, 41, "Run time for AECD #11-15", .other),
            (0x8A, 41, "Run time for AECD #16-20", .other),
            (0x8B, 7, "Diesel aftertreatment", .diesel),
            (0x8C, 17, "O2 sensor (wide range)", .oxygen),
            (0x8F, 7, "PM sensor bank 1 & 2", .emissions),
            (0x90, 3, "WWH-OBD vehicle OBD system information", .status),
            (0x91, 5, "WWH-OBD ECU OBD system information", .status),
            (0x92, 2, "Fuel system control", .fuel),
            (0x93, 3, "WWH-OBD counters support", .status),
            (0x94, 12, "NOx warning and inducement system", .emissions),
            (0x98, 9, "Exhaust gas temperature sensor (bank 1)", .emissions),
            (0x99, 9, "Exhaust gas temperature sensor (bank 2)", .emissions),
            (0x9A, 6, "Hybrid/EV system data", .electrical),
            (0x9B, 4, "Diesel exhaust fluid sensor data", .diesel),
            (0x9C, 17, "O2 sensor data", .oxygen),
            (0x9D, 4, "Engine fuel rate (multi)", .fuel),
            (0x9E, 2, "Engine exhaust flow rate", .emissions),
            (0x9F, 9, "Fuel system percentage use", .fuel),
            (0xA1, 9, "NOx sensor corrected data", .emissions),
            (0xA3, 9, "Evap system vapor pressure (multi)", .emissions),
            (0xA5, 4, "Commanded diesel exhaust fluid dosing", .diesel),
            (0xA7, 4, "NOx sensor concentration 3 & 4", .emissions),
            (0xA8, 4, "NOx sensor corrected concentration 3 & 4", .emissions),
            (0xC3, 2, "Fuel level input A/B", .fuel),
            (0xC4, 8, "Exhaust particulate control diagnostic time/count", .emissions),
        ]
        for (pid, bytes, name, cat) in rawOnly {
            list.append(d(pid, bytes, name, String(format: "PID %02X", pid), "", nil, cat, live: false) { raw($0) })
        }
        list.append(d(0x74, 5, "Turbocharger RPM", "Turbo RPM", "rpm", 0...300000, .diesel) { data in
            var v: [PIDValue] = []
            if data[0] & 1 != 0 { v.append(PIDValue(label: "Turbo A", value: u16(data, 1) * 10, unit: "rpm")) }
            if data[0] & 2 != 0 { v.append(PIDValue(label: "Turbo B", value: u16(data, 3) * 10, unit: "rpm")) }
            return v.isEmpty ? raw(data) : v
        })
        for (pid, bank) in [(UInt8(0x78), "Bank 1"), (UInt8(0x79), "Bank 2")] {
            list.append(d(pid, 9, "Exhaust gas temperature \(bank)", "EGT \(bank.replacingOccurrences(of: "Bank ", with: "B"))", "°C", -40...1200, .temperature) { data in
                var v: [PIDValue] = []
                for s in 0..<4 where data[0] & (1 << s) != 0 {
                    v.append(PIDValue(label: "Sensor \(s + 1)", value: u16(data, 1 + s * 2) / 10 - 40, unit: "°C"))
                }
                return v.isEmpty ? raw(data) : v
            })
        }
        list.append(d(0x7C, 9, "Diesel particulate filter temperature", "DPF Temp", "°C", -40...1200, .diesel) { data in
            var v: [PIDValue] = []
            let labels = ["B1 inlet", "B1 outlet", "B2 inlet", "B2 outlet"]
            for s in 0..<4 where data[0] & (1 << s) != 0 {
                v.append(PIDValue(label: labels[s], value: u16(data, 1 + s * 2) / 10 - 40, unit: "°C"))
            }
            return v.isEmpty ? raw(data) : v
        })
        list.append(d(0x7F, 13, "Engine run time (total / idle / PTO)", "Run Time Tot", "s", nil, .engine, live: false) { data in
            [PIDValue(label: "Total", value: u32(data, 1), unit: "s"),
             PIDValue(label: "Idle", value: u32(data, 5), unit: "s"),
             PIDValue(label: "PTO", value: u32(data, 9), unit: "s")]
        })
        list.append(d(0x84, 1, "Manifold surface temperature", "Manifold Temp", "°C", -40...215, .temperature) { one(temp($0[0]), "°C") })
        list.append(d(0x8D, 1, "Throttle position G", "Throttle G", "%", 0...100, .engine) { one(pct($0[0]), "%") })
        list.append(d(0x8E, 1, "Engine friction percent torque", "Friction Tq", "%", -125...130, .engine) { one(Double($0[0]) - 125, "%") })
        list.append(d(0xA2, 2, "Cylinder fuel rate", "Cyl Fuel", "mg/stroke", 0...2048, .fuel) { one(u16($0) / 32, "mg/stroke") })
        list.append(d(0xA4, 4, "Transmission actual gear", "Gear", "", nil, .vehicle) { data in
            var v: [PIDValue] = []
            if data[0] & 0x02 != 0 { v.append(PIDValue(label: "Gear", value: Double(data[1] >> 4))) }
            if data[0] & 0x01 != 0 { v.append(PIDValue(label: "Ratio", value: u16(data, 2) / 1000, unit: ":1")) }
            return v.isEmpty ? raw(data) : v
        })
        list.append(d(0xA6, 4, "Odometer", "Odometer", "km", nil, .vehicle, live: false) { one(u32($0) / 10, "km") })
        list.append(d(0xA9, 4, "ABS disable switch state", "ABS Switch", "", nil, .vehicle, live: false) { data in
            guard data[0] & 1 != 0 else { return raw(data) }
            return [PIDValue(text: data[1] & 1 != 0 ? "ABS disable switch ON" : "ABS disable switch OFF")]
        })
        return list
    }
}

// MARK: - Enumerations

public enum FuelSystemStatus {
    public static func text(_ b: UInt8) -> String {
        switch b {
        case 0: return "Not present"
        case 1: return "Open loop — insufficient engine temperature"
        case 2: return "Closed loop — using O2 sensor feedback"
        case 4: return "Open loop — engine load or fuel cut (decel)"
        case 8: return "Open loop — system failure"
        case 16: return "Closed loop — fault in feedback system"
        default: return String(format: "0x%02X", b)
        }
    }
}

public enum FuelType {
    static let names = ["Not available", "Gasoline", "Methanol", "Ethanol", "Diesel", "LPG", "CNG", "Propane", "Electric",
                        "Bifuel (gasoline)", "Bifuel (methanol)", "Bifuel (ethanol)", "Bifuel (LPG)", "Bifuel (CNG)",
                        "Bifuel (propane)", "Bifuel (electricity)", "Bifuel (electric & combustion)", "Hybrid gasoline",
                        "Hybrid ethanol", "Hybrid diesel", "Hybrid electric", "Hybrid (electric & combustion)",
                        "Hybrid regenerative", "Bifuel (diesel)"]
    public static func text(_ b: UInt8) -> String { Int(b) < names.count ? names[Int(b)] : "Unknown (\(b))" }
}

public enum OBDStandard {
    static let names = ["", "OBD-II (CARB)", "OBD (EPA)", "OBD and OBD-II", "OBD-I", "Not OBD compliant", "EOBD (Europe)",
                        "EOBD and OBD-II", "EOBD and OBD", "EOBD, OBD and OBD-II", "JOBD (Japan)", "JOBD and OBD-II",
                        "JOBD and EOBD", "JOBD, EOBD and OBD-II", "OBD, EOBD and KOBD", "OBD, OBD-II, EOBD and KOBD",
                        "Reserved", "Engine Manufacturer Diagnostics (EMD)", "EMD Enhanced (EMD+)",
                        "Heavy Duty OBD (Child/Partial)", "Heavy Duty OBD", "World Wide Harmonized OBD", "Reserved",
                        "HD Euro OBD Stage I without NOx control", "HD Euro OBD Stage I with NOx control",
                        "HD Euro OBD Stage II without NOx control", "HD Euro OBD Stage II with NOx control", "Heavy Duty ZEV",
                        "Brazil OBD Phase 1", "Brazil OBD Phase 2", "Korean OBD", "India OBD I", "India OBD II",
                        "HD Euro OBD Stage VI"]
    public static func text(_ b: UInt8) -> String {
        Int(b) < names.count && b > 0 ? names[Int(b)] : "Unknown (\(b))"
    }
}
