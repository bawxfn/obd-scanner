import Foundation

public enum DTCKind: String, Codable, CaseIterable, Sendable {
    case stored = "Stored"        // Mode 03 (confirmed)
    case pending = "Pending"      // Mode 07
    case permanent = "Permanent"  // Mode 0A
}

public enum DTCSeverity: String, Codable, Comparable, Sendable {
    case low = "Low", medium = "Medium", high = "High", critical = "Critical"

    var rank: Int { switch self { case .low: return 0; case .medium: return 1; case .high: return 2; case .critical: return 3 } }
    public static func < (a: DTCSeverity, b: DTCSeverity) -> Bool { a.rank < b.rank }
}

public struct DTCInfo: Codable, Hashable, Sendable {
    public var code: String
    public var description: String
    /// True when the definition is the generic SAE one; manufacturer codes may differ.
    public var isGenericDefinition: Bool
    public var manufacturerSpecific: Bool
    public var system: String
    public var severity: DTCSeverity
}

public enum DTC {
    /// Decode the two-byte DTC encoding. Returns nil for 00 00 (no code).
    public static func decode(_ a: UInt8, _ b: UInt8) -> String? {
        if a == 0 && b == 0 { return nil }
        let letters: [Character] = ["P", "C", "B", "U"]
        let first = letters[Int(a >> 6)]
        let second = (a >> 4) & 0x03
        return String(first) + String(format: "%d%X%X%X", Int(second), Int(a & 0x0F), Int(b >> 4), Int(b & 0x0F))
    }

    /// Parse DTC responses (Mode 03/07/0A) for one ECU.
    public static func codes(from msg: ECUMessage, family: OBDProtocolFamily) -> [String] {
        var out: [String] = []
        if family.isCAN || msg.frames.count == 1 {
            var p = Array(msg.payload.dropFirst()) // drop 43/47/4A
            // CAN responses carry a count byte. Detect it: count*2 == remaining bytes.
            if let n = p.first, Int(n) * 2 == p.count - 1 {
                p.removeFirst()
            } else if family.isCAN, p.count % 2 == 1 {
                p.removeFirst()
            }
            var i = 0
            while i + 1 < p.count {
                if let c = decode(p[i], p[i + 1]) { out.append(c) }
                i += 2
            }
        } else {
            for f in msg.frames {
                let p = Array(f.dropFirst())
                var i = 0
                while i + 1 < p.count {
                    if let c = decode(p[i], p[i + 1]) { out.append(c) }
                    i += 2
                }
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    public static func info(_ code: String) -> DTCInfo {
        let upper = code.uppercased()
        let chars = Array(upper)
        let manufacturer: Bool = {
            guard chars.count == 5 else { return false }
            switch chars[0] {
            case "P": return chars[1] == "1" || (chars[1] == "3" && chars[2] < "4")
            default: return chars[1] == "1" || chars[1] == "2"
            }
        }()
        let system = systemName(upper)
        if let d = DTCDatabase.lookup(upper) {
            return DTCInfo(code: upper, description: d, isGenericDefinition: true, manufacturerSpecific: manufacturer,
                           system: system, severity: severity(upper))
        }
        let desc = manufacturer
            ? "Manufacturer-specific code (\(system)). Look up the exact meaning for your make."
            : "Generic \(system) code — definition not in the offline database."
        return DTCInfo(code: upper, description: desc, isGenericDefinition: false, manufacturerSpecific: manufacturer,
                       system: system, severity: severity(upper))
    }

    public static func systemName(_ code: String) -> String {
        let c = Array(code)
        guard c.count == 5 else { return "Unknown" }
        switch c[0] {
        case "B": return "Body"
        case "C": return "Chassis"
        case "U": return "Network / communication"
        default: break
        }
        if c[1] == "0" || c[1] == "2" {
            switch c[2] {
            case "0", "1", "2": return c[2] == "0" && c[1] == "0" ? "Fuel & air metering / aux emissions" : "Fuel & air metering"
            case "3": return "Ignition system / misfire"
            case "4": return "Auxiliary emission controls"
            case "5": return "Vehicle speed, idle control & auxiliary inputs"
            case "6": return "Computer & output circuits"
            case "7", "8", "9": return "Transmission"
            case "A", "B", "C": return "Hybrid propulsion"
            default: return "Powertrain"
            }
        }
        if c[1] == "1" { return "Powertrain (manufacturer)" }
        return "Powertrain"
    }

    static func severity(_ code: String) -> DTCSeverity {
        let critical: Set<String> = ["P0217", "P0218", "P0219", "P0520", "P0521", "P0522", "P0523", "P0524", "P0116", "P0117", "P0118",
                                     "P0335", "P0336", "P0571", "P0572", "P0573", "P0600", "P0606", "U0100", "U0001",
                                     "P0562", "P0563", "P2135", "P2138", "P0121", "P0122", "P0123", "P0221", "P0222", "P0223"]
        if critical.contains(code) { return .critical }
        if code.hasPrefix("P030") || code.hasPrefix("P031") { return .high }          // misfire: catalyst damage risk
        if code.hasPrefix("P01") && (code >= "P0171" && code <= "P0175") { return .medium }
        if code.hasPrefix("P020") || code.hasPrefix("P021") || code.hasPrefix("P035") || code.hasPrefix("P036") { return .high }
        if code.hasPrefix("P07") || code.hasPrefix("P08") || code.hasPrefix("P09") { return .high }
        if code.hasPrefix("P044") || code.hasPrefix("P045") || code.hasPrefix("P046") { return .low } // EVAP
        if code == "P0420" || code == "P0430" || code == "P0128" { return .medium }
        if code.hasPrefix("U") || code.hasPrefix("C") { return .medium }
        if code.hasPrefix("B") { return .low }
        return .medium
    }
}

// MARK: - Offline generic DTC definitions (SAE J2012 generic codes)

public enum DTCDatabase {
    public static func lookup(_ code: String) -> String? { table[code] }

    public static var count: Int { table.count }

    static let table: [String: String] = {
        var t: [String: String] = [:]
        // Explicit entries.
        for line in explicit.split(separator: "\n") {
            let parts = line.split(separator: "|", maxSplits: 1)
            guard parts.count == 2 else { continue }
            t[String(parts[0]).trimmingCharacters(in: .whitespaces)] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        // O2 sensor circuit families (P0130-P0167).
        let o2: [(Int, String)] = [(130, "Bank 1 Sensor 1"), (136, "Bank 1 Sensor 2"), (142, "Bank 1 Sensor 3"),
                                   (150, "Bank 2 Sensor 1"), (156, "Bank 2 Sensor 2"), (162, "Bank 2 Sensor 3")]
        let o2s = ["O2 Sensor Circuit Malfunction", "O2 Sensor Circuit Low Voltage", "O2 Sensor Circuit High Voltage",
                   "O2 Sensor Circuit Slow Response", "O2 Sensor Circuit No Activity Detected", "O2 Sensor Heater Circuit Malfunction"]
        for (start, where_) in o2 {
            for (i, s) in o2s.enumerated() { t[String(format: "P0%03d", start + i)] = "\(s) (\(where_))" }
        }
        // O2 heater control (P0030-P0064).
        let heater: [(Int, String)] = [(30, "Bank 1 Sensor 1"), (36, "Bank 1 Sensor 2"), (42, "Bank 1 Sensor 3"),
                                       (50, "Bank 2 Sensor 1"), (56, "Bank 2 Sensor 2"), (62, "Bank 2 Sensor 3")]
        for (start, where_) in heater {
            t[String(format: "P%04d", start)] = "HO2S Heater Control Circuit (\(where_))"
            t[String(format: "P%04d", start + 1)] = "HO2S Heater Control Circuit Low (\(where_))"
            t[String(format: "P%04d", start + 2)] = "HO2S Heater Control Circuit High (\(where_))"
        }
        // Injector circuits.
        for cyl in 1...12 {
            t[String(format: "P02%02d", cyl)] = "Injector Circuit Malfunction — Cylinder \(cyl)"
            let base = 261 + (cyl - 1) * 3
            t[String(format: "P0%03d", base)] = "Cylinder \(cyl) Injector Circuit Low"
            t[String(format: "P0%03d", base + 1)] = "Cylinder \(cyl) Injector Circuit High"
            t[String(format: "P0%03d", base + 2)] = "Cylinder \(cyl) Contribution/Balance Fault"
            t[String(format: "P03%02d", cyl)] = "Cylinder \(cyl) Misfire Detected"
            t[String(format: "P03%02d", 50 + cyl)] = "Ignition Coil \(["A","B","C","D","E","F","G","H","I","J","K","L"][cyl - 1]) Primary/Secondary Circuit Malfunction (cylinder \(cyl))"
        }
        return t
    }()

    static let explicit = """
    P0010|"A" Camshaft Position Actuator Circuit (Bank 1)
    P0011|"A" Camshaft Position — Timing Over-Advanced or System Performance (Bank 1)
    P0012|"A" Camshaft Position — Timing Over-Retarded (Bank 1)
    P0013|"B" Camshaft Position Actuator Circuit (Bank 1)
    P0014|"B" Camshaft Position — Timing Over-Advanced or System Performance (Bank 1)
    P0015|"B" Camshaft Position — Timing Over-Retarded (Bank 1)
    P0016|Crankshaft Position / Camshaft Position Correlation (Bank 1 Sensor A)
    P0017|Crankshaft Position / Camshaft Position Correlation (Bank 1 Sensor B)
    P0018|Crankshaft Position / Camshaft Position Correlation (Bank 2 Sensor A)
    P0019|Crankshaft Position / Camshaft Position Correlation (Bank 2 Sensor B)
    P0020|"A" Camshaft Position Actuator Circuit (Bank 2)
    P0021|"A" Camshaft Position — Timing Over-Advanced or System Performance (Bank 2)
    P0022|"A" Camshaft Position — Timing Over-Retarded (Bank 2)
    P0023|"B" Camshaft Position Actuator Circuit (Bank 2)
    P0024|"B" Camshaft Position — Timing Over-Advanced or System Performance (Bank 2)
    P0025|"B" Camshaft Position — Timing Over-Retarded (Bank 2)
    P0026|Intake Valve Control Solenoid Circuit Range/Performance (Bank 1)
    P0027|Exhaust Valve Control Solenoid Circuit Range/Performance (Bank 1)
    P0068|MAP/MAF — Throttle Position Correlation
    P0070|Ambient Air Temperature Sensor Circuit
    P0071|Ambient Air Temperature Sensor Range/Performance
    P0072|Ambient Air Temperature Sensor Circuit Low
    P0073|Ambient Air Temperature Sensor Circuit High
    P0087|Fuel Rail/System Pressure — Too Low
    P0088|Fuel Rail/System Pressure — Too High
    P0089|Fuel Pressure Regulator 1 Performance
    P0093|Fuel System Leak Detected — Large Leak
    P0096|Intake Air Temperature Sensor 2 Circuit Range/Performance
    P0097|Intake Air Temperature Sensor 2 Circuit Low
    P0098|Intake Air Temperature Sensor 2 Circuit High
    P0100|Mass or Volume Air Flow Circuit Malfunction
    P0101|Mass or Volume Air Flow Circuit Range/Performance
    P0102|Mass or Volume Air Flow Circuit Low Input
    P0103|Mass or Volume Air Flow Circuit High Input
    P0104|Mass or Volume Air Flow Circuit Intermittent
    P0105|Manifold Absolute Pressure/Barometric Pressure Circuit Malfunction
    P0106|Manifold Absolute Pressure/Barometric Pressure Circuit Range/Performance
    P0107|Manifold Absolute Pressure/Barometric Pressure Circuit Low Input
    P0108|Manifold Absolute Pressure/Barometric Pressure Circuit High Input
    P0109|Manifold Absolute Pressure/Barometric Pressure Circuit Intermittent
    P0110|Intake Air Temperature Circuit Malfunction
    P0111|Intake Air Temperature Circuit Range/Performance
    P0112|Intake Air Temperature Circuit Low Input
    P0113|Intake Air Temperature Circuit High Input
    P0114|Intake Air Temperature Circuit Intermittent
    P0115|Engine Coolant Temperature Circuit Malfunction
    P0116|Engine Coolant Temperature Circuit Range/Performance
    P0117|Engine Coolant Temperature Circuit Low Input
    P0118|Engine Coolant Temperature Circuit High Input
    P0119|Engine Coolant Temperature Circuit Intermittent
    P0120|Throttle/Pedal Position Sensor/Switch A Circuit Malfunction
    P0121|Throttle/Pedal Position Sensor/Switch A Circuit Range/Performance
    P0122|Throttle/Pedal Position Sensor/Switch A Circuit Low Input
    P0123|Throttle/Pedal Position Sensor/Switch A Circuit High Input
    P0124|Throttle/Pedal Position Sensor/Switch A Circuit Intermittent
    P0125|Insufficient Coolant Temperature for Closed Loop Fuel Control
    P0126|Insufficient Coolant Temperature for Stable Operation
    P0127|Intake Air Temperature Too High
    P0128|Coolant Thermostat (Coolant Temperature Below Thermostat Regulating Temperature)
    P0168|Fuel Temperature Too High
    P0169|Incorrect Fuel Composition
    P0170|Fuel Trim Malfunction (Bank 1)
    P0171|System Too Lean (Bank 1)
    P0172|System Too Rich (Bank 1)
    P0173|Fuel Trim Malfunction (Bank 2)
    P0174|System Too Lean (Bank 2)
    P0175|System Too Rich (Bank 2)
    P0176|Fuel Composition Sensor Circuit Malfunction
    P0177|Fuel Composition Sensor Circuit Range/Performance
    P0178|Fuel Composition Sensor Circuit Low Input
    P0179|Fuel Composition Sensor Circuit High Input
    P0180|Fuel Temperature Sensor A Circuit Malfunction
    P0181|Fuel Temperature Sensor A Circuit Range/Performance
    P0182|Fuel Temperature Sensor A Circuit Low Input
    P0183|Fuel Temperature Sensor A Circuit High Input
    P0190|Fuel Rail Pressure Sensor Circuit Malfunction
    P0191|Fuel Rail Pressure Sensor Circuit Range/Performance
    P0192|Fuel Rail Pressure Sensor Circuit Low Input
    P0193|Fuel Rail Pressure Sensor Circuit High Input
    P0194|Fuel Rail Pressure Sensor Circuit Intermittent
    P0200|Injector Circuit Malfunction
    P0217|Engine Overtemperature Condition
    P0218|Transmission Fluid Overtemperature Condition
    P0219|Engine Overspeed Condition
    P0220|Throttle/Pedal Position Sensor/Switch B Circuit Malfunction
    P0221|Throttle/Pedal Position Sensor/Switch B Circuit Range/Performance
    P0222|Throttle/Pedal Position Sensor/Switch B Circuit Low Input
    P0223|Throttle/Pedal Position Sensor/Switch B Circuit High Input
    P0224|Throttle/Pedal Position Sensor/Switch B Circuit Intermittent
    P0230|Fuel Pump Primary Circuit Malfunction
    P0231|Fuel Pump Secondary Circuit Low
    P0232|Fuel Pump Secondary Circuit High
    P0234|Turbo/Supercharger Overboost Condition
    P0235|Turbo/Supercharger Boost Sensor A Circuit
    P0236|Turbo/Supercharger Boost Sensor A Circuit Range/Performance
    P0237|Turbo/Supercharger Boost Sensor A Circuit Low
    P0238|Turbo/Supercharger Boost Sensor A Circuit High
    P0243|Turbo/Supercharger Wastegate Solenoid A Malfunction
    P0299|Turbo/Supercharger Underboost Condition
    P0300|Random/Multiple Cylinder Misfire Detected
    P0313|Misfire Detected with Low Fuel
    P0314|Single Cylinder Misfire (Cylinder Not Specified)
    P0315|Crankshaft Position System Variation Not Learned
    P0316|Misfire Detected on Startup (First 1000 Revolutions)
    P0320|Ignition/Distributor Engine Speed Input Circuit Malfunction
    P0325|Knock Sensor 1 Circuit Malfunction (Bank 1 or Single Sensor)
    P0326|Knock Sensor 1 Circuit Range/Performance (Bank 1 or Single Sensor)
    P0327|Knock Sensor 1 Circuit Low Input (Bank 1 or Single Sensor)
    P0328|Knock Sensor 1 Circuit High Input (Bank 1 or Single Sensor)
    P0329|Knock Sensor 1 Circuit Intermittent (Bank 1 or Single Sensor)
    P0330|Knock Sensor 2 Circuit Malfunction (Bank 2)
    P0331|Knock Sensor 2 Circuit Range/Performance (Bank 2)
    P0332|Knock Sensor 2 Circuit Low Input (Bank 2)
    P0333|Knock Sensor 2 Circuit High Input (Bank 2)
    P0334|Knock Sensor 2 Circuit Intermittent (Bank 2)
    P0335|Crankshaft Position Sensor A Circuit Malfunction
    P0336|Crankshaft Position Sensor A Circuit Range/Performance
    P0337|Crankshaft Position Sensor A Circuit Low Input
    P0338|Crankshaft Position Sensor A Circuit High Input
    P0339|Crankshaft Position Sensor A Circuit Intermittent
    P0340|Camshaft Position Sensor A Circuit Malfunction (Bank 1 or Single Sensor)
    P0341|Camshaft Position Sensor A Circuit Range/Performance (Bank 1 or Single Sensor)
    P0342|Camshaft Position Sensor A Circuit Low Input (Bank 1 or Single Sensor)
    P0343|Camshaft Position Sensor A Circuit High Input (Bank 1 or Single Sensor)
    P0344|Camshaft Position Sensor A Circuit Intermittent (Bank 1 or Single Sensor)
    P0345|Camshaft Position Sensor A Circuit (Bank 2)
    P0346|Camshaft Position Sensor A Circuit Range/Performance (Bank 2)
    P0347|Camshaft Position Sensor A Circuit Low Input (Bank 2)
    P0348|Camshaft Position Sensor A Circuit High Input (Bank 2)
    P0349|Camshaft Position Sensor A Circuit Intermittent (Bank 2)
    P0350|Ignition Coil Primary/Secondary Circuit Malfunction
    P0365|Camshaft Position Sensor B Circuit (Bank 1)
    P0366|Camshaft Position Sensor B Circuit Range/Performance (Bank 1)
    P0367|Camshaft Position Sensor B Circuit Low Input (Bank 1)
    P0368|Camshaft Position Sensor B Circuit High Input (Bank 1)
    P0369|Camshaft Position Sensor B Circuit Intermittent (Bank 1)
    P0380|Glow Plug/Heater Circuit A Malfunction
    P0382|Glow Plug/Heater Circuit B Malfunction
    P0390|Camshaft Position Sensor B Circuit (Bank 2)
    P0400|Exhaust Gas Recirculation Flow Malfunction
    P0401|Exhaust Gas Recirculation Flow Insufficient Detected
    P0402|Exhaust Gas Recirculation Flow Excessive Detected
    P0403|Exhaust Gas Recirculation Circuit Malfunction
    P0404|Exhaust Gas Recirculation Circuit Range/Performance
    P0405|Exhaust Gas Recirculation Sensor A Circuit Low
    P0406|Exhaust Gas Recirculation Sensor A Circuit High
    P0407|Exhaust Gas Recirculation Sensor B Circuit Low
    P0408|Exhaust Gas Recirculation Sensor B Circuit High
    P0409|Exhaust Gas Recirculation Sensor A Circuit
    P0410|Secondary Air Injection System Malfunction
    P0411|Secondary Air Injection System Incorrect Flow Detected
    P0412|Secondary Air Injection System Switching Valve A Circuit Malfunction
    P0413|Secondary Air Injection System Switching Valve A Circuit Open
    P0414|Secondary Air Injection System Switching Valve A Circuit Shorted
    P0418|Secondary Air Injection System Relay A Circuit Malfunction
    P0420|Catalyst System Efficiency Below Threshold (Bank 1)
    P0421|Warm Up Catalyst Efficiency Below Threshold (Bank 1)
    P0422|Main Catalyst Efficiency Below Threshold (Bank 1)
    P0423|Heated Catalyst Efficiency Below Threshold (Bank 1)
    P0424|Heated Catalyst Temperature Below Threshold (Bank 1)
    P0430|Catalyst System Efficiency Below Threshold (Bank 2)
    P0431|Warm Up Catalyst Efficiency Below Threshold (Bank 2)
    P0432|Main Catalyst Efficiency Below Threshold (Bank 2)
    P0433|Heated Catalyst Efficiency Below Threshold (Bank 2)
    P0434|Heated Catalyst Temperature Below Threshold (Bank 2)
    P0440|Evaporative Emission Control System Malfunction
    P0441|Evaporative Emission Control System Incorrect Purge Flow
    P0442|Evaporative Emission Control System Leak Detected (Small Leak)
    P0443|Evaporative Emission Control System Purge Control Valve Circuit Malfunction
    P0444|Evaporative Emission Control System Purge Control Valve Circuit Open
    P0445|Evaporative Emission Control System Purge Control Valve Circuit Shorted
    P0446|Evaporative Emission Control System Vent Control Circuit Malfunction
    P0447|Evaporative Emission Control System Vent Control Circuit Open
    P0448|Evaporative Emission Control System Vent Control Circuit Shorted
    P0449|Evaporative Emission Control System Vent Valve/Solenoid Circuit Malfunction
    P0450|Evaporative Emission Control System Pressure Sensor Malfunction
    P0451|Evaporative Emission Control System Pressure Sensor Range/Performance
    P0452|Evaporative Emission Control System Pressure Sensor Low Input
    P0453|Evaporative Emission Control System Pressure Sensor High Input
    P0454|Evaporative Emission Control System Pressure Sensor Intermittent
    P0455|Evaporative Emission Control System Leak Detected (Gross Leak / No Flow)
    P0456|Evaporative Emission Control System Leak Detected (Very Small Leak)
    P0457|Evaporative Emission Control System Leak Detected (Fuel Cap Loose/Off)
    P0460|Fuel Level Sensor Circuit Malfunction
    P0461|Fuel Level Sensor Circuit Range/Performance
    P0462|Fuel Level Sensor Circuit Low Input
    P0463|Fuel Level Sensor Circuit High Input
    P0464|Fuel Level Sensor Circuit Intermittent
    P0480|Cooling Fan 1 Control Circuit Malfunction
    P0481|Cooling Fan 2 Control Circuit Malfunction
    P0482|Cooling Fan 3 Control Circuit Malfunction
    P0491|Secondary Air Injection System (Bank 1)
    P0492|Secondary Air Injection System (Bank 2)
    P0496|Evaporative Emission System High Purge Flow
    P0497|Evaporative Emission System Low Purge Flow
    P0500|Vehicle Speed Sensor Malfunction
    P0501|Vehicle Speed Sensor Range/Performance
    P0502|Vehicle Speed Sensor Circuit Low Input
    P0503|Vehicle Speed Sensor Intermittent/Erratic/High
    P0505|Idle Control System Malfunction
    P0506|Idle Control System RPM Lower Than Expected
    P0507|Idle Control System RPM Higher Than Expected
    P0510|Closed Throttle Position Switch Malfunction
    P0520|Engine Oil Pressure Sensor/Switch Circuit Malfunction
    P0521|Engine Oil Pressure Sensor/Switch Circuit Range/Performance
    P0522|Engine Oil Pressure Sensor/Switch Circuit Low Voltage
    P0523|Engine Oil Pressure Sensor/Switch Circuit High Voltage
    P0524|Engine Oil Pressure Too Low
    P0530|A/C Refrigerant Pressure Sensor Circuit Malfunction
    P0532|A/C Refrigerant Pressure Sensor Circuit Low Input
    P0533|A/C Refrigerant Pressure Sensor Circuit High Input
    P0560|System Voltage Malfunction
    P0561|System Voltage Unstable
    P0562|System Voltage Low
    P0563|System Voltage High
    P0565|Cruise Control On Signal Malfunction
    P0571|Cruise Control/Brake Switch A Circuit Malfunction
    P0572|Cruise Control/Brake Switch A Circuit Low
    P0573|Cruise Control/Brake Switch A Circuit High
    P0600|Serial Communication Link Malfunction
    P0601|Internal Control Module Memory Check Sum Error
    P0602|Control Module Programming Error
    P0603|Internal Control Module Keep Alive Memory (KAM) Error
    P0604|Internal Control Module Random Access Memory (RAM) Error
    P0605|Internal Control Module Read Only Memory (ROM) Error
    P0606|Control Module Processor Fault
    P0607|Control Module Performance
    P0610|Control Module Vehicle Options Error
    P0620|Generator Control Circuit Malfunction
    P0621|Generator Lamp "L" Control Circuit Malfunction
    P0622|Generator Field "F" Control Circuit Malfunction
    P0627|Fuel Pump "A" Control Circuit / Open
    P0641|Sensor Reference Voltage "A" Circuit / Open
    P0651|Sensor Reference Voltage "B" Circuit / Open
    P0700|Transmission Control System Malfunction (MIL Request)
    P0701|Transmission Control System Range/Performance
    P0702|Transmission Control System Electrical
    P0703|Torque Converter/Brake Switch B Circuit Malfunction
    P0704|Clutch Switch Input Circuit Malfunction
    P0705|Transmission Range Sensor Circuit Malfunction (PRNDL Input)
    P0706|Transmission Range Sensor Circuit Range/Performance
    P0707|Transmission Range Sensor Circuit Low Input
    P0708|Transmission Range Sensor Circuit High Input
    P0710|Transmission Fluid Temperature Sensor Circuit Malfunction
    P0711|Transmission Fluid Temperature Sensor Circuit Range/Performance
    P0712|Transmission Fluid Temperature Sensor Circuit Low Input
    P0713|Transmission Fluid Temperature Sensor Circuit High Input
    P0715|Input/Turbine Speed Sensor Circuit Malfunction
    P0716|Input/Turbine Speed Sensor Circuit Range/Performance
    P0717|Input/Turbine Speed Sensor Circuit No Signal
    P0720|Output Speed Sensor Circuit Malfunction
    P0721|Output Speed Sensor Circuit Range/Performance
    P0722|Output Speed Sensor Circuit No Signal
    P0725|Engine Speed Input Circuit Malfunction
    P0730|Incorrect Gear Ratio
    P0731|Gear 1 Incorrect Ratio
    P0732|Gear 2 Incorrect Ratio
    P0733|Gear 3 Incorrect Ratio
    P0734|Gear 4 Incorrect Ratio
    P0735|Gear 5 Incorrect Ratio
    P0736|Reverse Incorrect Ratio
    P0740|Torque Converter Clutch Circuit Malfunction
    P0741|Torque Converter Clutch Circuit Performance or Stuck Off
    P0742|Torque Converter Clutch Circuit Stuck On
    P0743|Torque Converter Clutch Circuit Electrical
    P0744|Torque Converter Clutch Circuit Intermittent
    P0745|Pressure Control Solenoid A Malfunction
    P0746|Pressure Control Solenoid A Performance or Stuck Off
    P0747|Pressure Control Solenoid A Stuck On
    P0748|Pressure Control Solenoid A Electrical
    P0750|Shift Solenoid A Malfunction
    P0751|Shift Solenoid A Performance or Stuck Off
    P0752|Shift Solenoid A Stuck On
    P0753|Shift Solenoid A Electrical
    P0755|Shift Solenoid B Malfunction
    P0756|Shift Solenoid B Performance or Stuck Off
    P0757|Shift Solenoid B Stuck On
    P0758|Shift Solenoid B Electrical
    P0760|Shift Solenoid C Malfunction
    P0765|Shift Solenoid D Malfunction
    P0770|Shift Solenoid E Malfunction
    P0780|Shift Malfunction
    P0841|Transmission Fluid Pressure Sensor/Switch A Circuit Range/Performance
    P0868|Transmission Fluid Pressure Low
    P0894|Transmission Component Slipping
    P2002|Diesel Particulate Filter Efficiency Below Threshold (Bank 1)
    P2004|Intake Manifold Runner Control Stuck Open (Bank 1)
    P2006|Intake Manifold Runner Control Stuck Closed (Bank 1)
    P2096|Post Catalyst Fuel Trim System Too Lean (Bank 1)
    P2097|Post Catalyst Fuel Trim System Too Rich (Bank 1)
    P2098|Post Catalyst Fuel Trim System Too Lean (Bank 2)
    P2099|Post Catalyst Fuel Trim System Too Rich (Bank 2)
    P2100|Throttle Actuator Control Motor Circuit / Open
    P2101|Throttle Actuator Control Motor Circuit Range/Performance
    P2111|Throttle Actuator Control System — Stuck Open
    P2112|Throttle Actuator Control System — Stuck Closed
    P2118|Throttle Actuator Control Motor Current Range/Performance
    P2119|Throttle Actuator Control Throttle Body Range/Performance
    P2122|Throttle/Pedal Position Sensor/Switch D Circuit Low Input
    P2123|Throttle/Pedal Position Sensor/Switch D Circuit High Input
    P2127|Throttle/Pedal Position Sensor/Switch E Circuit Low Input
    P2128|Throttle/Pedal Position Sensor/Switch E Circuit High Input
    P2135|Throttle/Pedal Position Sensor/Switch A/B Voltage Correlation
    P2138|Throttle/Pedal Position Sensor/Switch D/E Voltage Correlation
    P2177|System Too Lean Off Idle (Bank 1)
    P2178|System Too Rich Off Idle (Bank 1)
    P2187|System Too Lean at Idle (Bank 1)
    P2188|System Too Rich at Idle (Bank 1)
    P2189|System Too Lean at Idle (Bank 2)
    P2190|System Too Rich at Idle (Bank 2)
    P2195|O2 Sensor Signal Stuck Lean (Bank 1 Sensor 1)
    P2196|O2 Sensor Signal Stuck Rich (Bank 1 Sensor 1)
    P2197|O2 Sensor Signal Stuck Lean (Bank 2 Sensor 1)
    P2198|O2 Sensor Signal Stuck Rich (Bank 2 Sensor 1)
    P2237|O2 Sensor Positive Current Control Circuit / Open (Bank 1 Sensor 1)
    P2270|O2 Sensor Signal Stuck Lean (Bank 1 Sensor 2)
    P2271|O2 Sensor Signal Stuck Rich (Bank 1 Sensor 2)
    P2272|O2 Sensor Signal Stuck Lean (Bank 2 Sensor 2)
    P2273|O2 Sensor Signal Stuck Rich (Bank 2 Sensor 2)
    P2279|Intake Air System Leak
    P2400|Evaporative Emission System Leak Detection Pump Control Circuit / Open
    P2401|Evaporative Emission System Leak Detection Pump Control Circuit Low
    P2402|Evaporative Emission System Leak Detection Pump Control Circuit High
    P2404|Evaporative Emission System Leak Detection Pump Sense Circuit Range/Performance
    P2418|Evaporative Emission System Switching Valve Control Circuit / Open
    P2419|Evaporative Emission System Switching Valve Control Circuit Low
    P2420|Evaporative Emission System Switching Valve Control Circuit High
    P242F|Diesel Particulate Filter Restriction — Ash Accumulation
    P2422|Evaporative Emission System Vent Valve Stuck Closed
    P2440|Secondary Air Injection System Switching Valve Stuck Open (Bank 1)
    P2444|Secondary Air Injection System Pump Stuck On (Bank 1)
    P244A|Diesel Particulate Filter Differential Pressure Too Low (Bank 1)
    P2452|Diesel Particulate Filter Pressure Sensor A Circuit
    P2453|Diesel Particulate Filter Pressure Sensor A Circuit Range/Performance
    P2463|Diesel Particulate Filter Restriction — Soot Accumulation
    P2A00|O2 Sensor Circuit Range/Performance (Bank 1 Sensor 1)
    P2A03|O2 Sensor Circuit Range/Performance (Bank 2 Sensor 1)
    P0A80|Replace Hybrid Battery Pack
    P0AA6|Hybrid Battery Voltage System Isolation Fault
    U0001|High Speed CAN Communication Bus
    U0073|Control Module Communication Bus A Off
    U0100|Lost Communication With ECM/PCM "A"
    U0101|Lost Communication With TCM
    U0102|Lost Communication With Transfer Case Control Module
    U0121|Lost Communication With Anti-Lock Brake System (ABS) Control Module
    U0122|Lost Communication With Vehicle Dynamics Control Module
    U0126|Lost Communication With Steering Angle Sensor Module
    U0131|Lost Communication With Power Steering Control Module
    U0140|Lost Communication With Body Control Module
    U0151|Lost Communication With Restraints Control Module
    U0155|Lost Communication With Instrument Panel Cluster (IPC) Control Module
    U0164|Lost Communication With HVAC Control Module
    U0401|Invalid Data Received From ECM/PCM A
    U0415|Invalid Data Received From Anti-Lock Brake System Control Module
    C0035|Left Front Wheel Speed Sensor Circuit
    C0040|Right Front Wheel Speed Sensor Circuit
    C0045|Left Rear Wheel Speed Sensor Circuit
    C0050|Right Rear Wheel Speed Sensor Circuit
    C0750|Tire Pressure Monitor Sensor (Left Front) Low Pressure
    B0001|Driver Frontal Stage 1 Deployment Control
    B0100|Electronic Frontal Sensor 1
    """
}
