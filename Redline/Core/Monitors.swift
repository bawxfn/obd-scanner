import Foundation

public struct ReadinessMonitor: Codable, Hashable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var available: Bool
    public var complete: Bool
    /// Continuous monitors (misfire, fuel, components) run all the time.
    public var continuous: Bool

    public var statusText: String {
        !available ? "Not supported" : (complete ? "Complete" : "Incomplete")
    }
}

public struct MonitorStatus: Codable, Hashable, Sendable {
    public enum Ignition: String, Codable, Sendable { case spark = "Spark (gasoline)", compression = "Compression (diesel)" }

    public var milOn: Bool
    public var dtcCount: Int
    public var ignition: Ignition
    public var monitors: [ReadinessMonitor]
    public var raw: String

    public var supported: [ReadinessMonitor] { monitors.filter(\.available) }
    public var incomplete: [ReadinessMonitor] { monitors.filter { $0.available && !$0.complete } }
    public var readyForInspection: Bool {
        // Typical US rule: max 1 incomplete monitor for 2001+ vehicles (excluding continuous ones).
        incomplete.filter { !$0.continuous }.count <= 1
    }

    /// Decode PID 01 or PID 41 data (A, B, C, D).
    public static func decode(_ d: [UInt8]) -> MonitorStatus {
        guard d.count >= 4 else {
            return MonitorStatus(milOn: false, dtcCount: 0, ignition: .spark, monitors: [], raw: Hex.string(d))
        }
        let a = d[0], b = d[1], c = d[2], dd = d[3]
        let diesel = b & 0x08 != 0
        var mons: [ReadinessMonitor] = [
            ReadinessMonitor(name: "Misfire", available: b & 0x01 != 0, complete: b & 0x10 == 0, continuous: true),
            ReadinessMonitor(name: "Fuel System", available: b & 0x02 != 0, complete: b & 0x20 == 0, continuous: true),
            ReadinessMonitor(name: "Components", available: b & 0x04 != 0, complete: b & 0x40 == 0, continuous: true),
        ]
        let names: [String] = diesel
            ? ["NMHC Catalyst", "NOx/SCR Aftertreatment", "Reserved", "Boost Pressure", "Reserved", "Exhaust Gas Sensor", "PM Filter", "EGR/VVT System"]
            : ["Catalyst", "Heated Catalyst", "Evaporative System", "Secondary Air System", "A/C Refrigerant", "Oxygen Sensor", "Oxygen Sensor Heater", "EGR/VVT System"]
        for bit in 0..<8 where names[bit] != "Reserved" {
            mons.append(ReadinessMonitor(name: names[bit], available: c & (1 << bit) != 0,
                                         complete: dd & (1 << bit) == 0, continuous: false))
        }
        return MonitorStatus(milOn: a & 0x80 != 0, dtcCount: Int(a & 0x7F), ignition: diesel ? .compression : .spark,
                             monitors: mons, raw: Hex.string(d))
    }
}
