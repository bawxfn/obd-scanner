import Foundation

public struct VehicleProfile: Codable, Hashable, Sendable {
    public var year: String = ""
    public var make: String = ""
    public var model: String = ""
    public var engine: String = ""
    public var transmission: String = ""
    public var odometer: String = ""
    /// What the driver notices: noises, smells, when it happens...
    public var symptoms: String = ""
    public var notes: String = ""

    public init() {}

    public var displayName: String {
        let s = [year, make, model].filter { !$0.isEmpty }.joined(separator: " ")
        return s.isEmpty ? "My Vehicle" : s
    }

    public var isEmpty: Bool { [year, make, model, engine, transmission, odometer, symptoms, notes].allSatisfy { $0.isEmpty } }
}

public struct AdapterInfo: Codable, Hashable, Sendable {
    public var name: String
    public var elmVersion: String?
    public var deviceDescription: String?
    public var protocolNumber: Int?
    public var protocolName: String
    public var batteryVoltage: Double?
    public var multiPIDRequests: Bool

    public init(name: String) {
        self.name = name
        protocolName = "Not detected"
        multiPIDRequests = false
    }
}

public struct PIDReading: Codable, Hashable, Identifiable, Sendable {
    public var id: String { "\(mode)-\(ecu)-\(pidHex)" }
    public var mode: Int
    public var pid: UInt8
    public var pidHex: String
    public var name: String
    public var shortName: String
    public var category: String
    public var ecu: String
    public var values: [PIDValue]
    public var raw: String
    public var timestamp: Date

    public init(mode: Int = 1, pid: UInt8, ecu: String, data: [UInt8], timestamp: Date = Date()) {
        self.mode = mode
        self.pid = pid
        pidHex = String(format: "%02X", pid)
        self.ecu = ecu
        raw = Hex.string(data)
        self.timestamp = timestamp
        if let def = PIDRegistry.definition(pid) {
            name = def.name
            shortName = def.short
            category = def.category.rawValue
            values = def.decode(data)
        } else {
            name = "PID \(pidHex)"
            shortName = name
            category = PIDCategory.other.rawValue
            values = [PIDValue(label: "Raw", text: raw)]
        }
    }

    public var primary: PIDValue? { values.first }
    public var primaryNumber: Double? { values.first(where: { $0.value != nil })?.value }
}

public struct DTCEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: String { "\(kind.rawValue)-\(code)-\(ecu)" }
    public var code: String
    public var kind: DTCKind
    public var ecu: String
    public var info: DTCInfo

    public init(code: String, kind: DTCKind, ecu: String) {
        self.code = code
        self.kind = kind
        self.ecu = ecu
        info = DTC.info(code)
    }
}

public struct FreezeFrame: Codable, Hashable, Identifiable, Sendable {
    public var id: String { ecu }
    public var ecu: String
    public var triggerDTC: String?
    public var readings: [PIDReading]
}

public struct ECUInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String { address }
    public var address: String
    public var role: String
    public var name: String?
    public var calibrationIDs: [String] = []
    public var cvns: [String] = []
    public var supportedPIDs: [String] = []
    public var supportedMode09: [String] = []

    public init(address: String) {
        self.address = address
        role = ECUInfo.guessRole(address)
    }

    public static func guessRole(_ a: String) -> String {
        switch a.uppercased() {
        case "7E8", "10": return "Engine control module (ECM/PCM)"
        case "7E9", "18", "17": return "Transmission control module (TCM)"
        case "7EA", "19": return "Hybrid / auxiliary module"
        case "7EB", "1A": return "Module 4"
        case "ECU": return "Primary responder"
        default: return "Module \(a)"
        }
    }
}

public struct IUPRCounter: Codable, Hashable, Sendable {
    public var monitor: String
    public var completions: Int
    public var conditionsMet: Int
    public var ratio: Double? { conditionsMet > 0 ? Double(completions) / Double(conditionsMet) : nil }
}

public struct InUsePerformance: Codable, Hashable, Identifiable, Sendable {
    public var id: String { ecu }
    public var ecu: String
    public var obdConditionsCount: Int
    public var ignitionCycles: Int
    public var counters: [IUPRCounter]

    static let sparkNames = ["Catalyst B1", "Catalyst B2", "O2 Sensor B1", "O2 Sensor B2", "EGR/VVT", "Secondary Air",
                             "EVAP", "Secondary O2 B1", "Secondary O2 B2"]
    static let dieselNames = ["NMHC Catalyst", "NOx Catalyst", "NOx Adsorber", "PM Filter", "Exhaust Gas Sensor",
                              "EGR/VVT", "Boost Pressure", "Fuel System"]

    public static func decode(ecu: String, data: [UInt8], diesel: Bool) -> InUsePerformance? {
        var values: [Int] = []
        var i = 0
        while i + 1 < data.count { values.append(Int(data[i]) << 8 | Int(data[i + 1])); i += 2 }
        guard values.count >= 2 else { return nil }
        let names = diesel ? dieselNames : sparkNames
        var counters: [IUPRCounter] = []
        var j = 2, k = 0
        while j + 1 < values.count, k < names.count {
            counters.append(IUPRCounter(monitor: names[k], completions: values[j], conditionsMet: values[j + 1]))
            j += 2; k += 1
        }
        return InUsePerformance(ecu: ecu, obdConditionsCount: values[0], ignitionCycles: values[1], counters: counters)
    }
}

public struct RecordingSample: Codable, Hashable, Sendable {
    /// Seconds since recording start.
    public var t: Double
    /// Keyed by PID hex ("0C") -> primary metric value.
    public var values: [String: Double]

    public init(t: Double, values: [String: Double]) {
        self.t = t
        self.values = values
    }
}

public struct Recording: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var startedAt: Date
    public var note: String = ""
    /// PID hex -> "Name (unit)".
    public var channels: [String: String]
    public var samples: [RecordingSample]

    public init(startedAt: Date, channels: [String: String], samples: [RecordingSample] = []) {
        self.startedAt = startedAt
        self.channels = channels
        self.samples = samples
    }

    public var duration: Double { samples.last?.t ?? 0 }
}

public struct ScanReport: Codable, Hashable, Identifiable, Sendable {
    public var schema = "redline.obd.report.v1"
    public var id = UUID()
    public var createdAt = Date()
    public var app = "Redline OBD"
    public var appVersion = "1.0"
    public var unitsNote = "All values are SI/metric exactly as reported by the vehicle (°C, km/h, kPa, km, g/s, L/h)."
    public var vehicle = VehicleProfile()
    public var adapter: AdapterInfo
    public var vin: VINInfo?
    public var ecus: [ECUInfo] = []
    public var monitorStatus: MonitorStatus?
    public var monitorsThisDriveCycle: MonitorStatus?
    public var dtcs: [DTCEntry] = []
    public var freezeFrames: [FreezeFrame] = []
    public var liveData: [PIDReading] = []
    public var mode06: [Mode06Result] = []
    public var inUsePerformance: [InUsePerformance] = []
    public var recordings: [Recording] = []
    public var notes: [String] = []
    public var durationSeconds: Double = 0
    public var adapterLog: [String]?

    public init(adapter: AdapterInfo) {
        self.adapter = adapter
    }

    public func dtcs(_ kind: DTCKind) -> [DTCEntry] { dtcs.filter { $0.kind == kind } }

    public var title: String {
        if !vehicle.isEmpty { return vehicle.displayName }
        if let v = vin, let m = v.manufacturer { return "\(v.modelYears.last.map(String.init) ?? "") \(m)".trimmingCharacters(in: .whitespaces) }
        return "Vehicle scan"
    }

    public var failedMode06: [Mode06Result] { mode06.filter { !$0.passed } }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func jsonData(includeLog: Bool = true) throws -> Data {
        var copy = self
        if !includeLog { copy.adapterLog = nil }
        return try ScanReport.encoder().encode(copy)
    }

    /// Single-line JSON without the adapter log: same data as the export, but much smaller,
    /// so it fits comfortably in a message to the Claude app.
    public func compactJSON() throws -> String {
        var copy = self
        copy.adapterLog = nil
        let e = ScanReport.encoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try e.encode(copy), as: UTF8.self)
    }
}
