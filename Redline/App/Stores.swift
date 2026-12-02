import Foundation
import Security
import SwiftUI

// MARK: - Units

enum UnitSystem: String, CaseIterable, Identifiable {
    case metric, imperial
    var id: String { rawValue }
    var label: String { self == .metric ? "Metric (°C, km/h, kPa)" : "Imperial (°F, mph, psi)" }
}

enum Units {
    /// Convert a metric value for display.
    static func convert(_ v: Double, unit: String, to system: UnitSystem) -> (Double, String) {
        guard system == .imperial else { return (v, unit) }
        switch unit {
        case "°C": return (v * 9 / 5 + 32, "°F")
        case "km/h": return (v * 0.621371, "mph")
        case "km": return (v * 0.621371, "mi")
        case "kPa": return (v * 0.145038, "psi")
        case "Pa": return (v * 0.00401865, "inH₂O")
        case "L/h": return (v * 0.264172, "gal/h")
        case "N·m": return (v * 0.737562, "lb·ft")
        default: return (v, unit)
        }
    }

    static func format(_ v: Double, unit: String) -> String {
        let a = abs(v)
        let digits: Int
        if unit == "rpm" || a >= 1000 { digits = 0 } else if a >= 100 { digits = 0 } else if a >= 10 { digits = 1 } else if unit == "λ" || unit == "V" && a < 2 { digits = 3 } else { digits = 2 }
        return String(format: "%.\(digits)f", v)
    }

    static func display(_ value: PIDValue, system: UnitSystem) -> (String, String) {
        if let n = value.value {
            let (c, u) = convert(n, unit: value.unit, to: system)
            if let t = value.text, value.unit.isEmpty { return (t, "") }
            return (format(c, unit: u), u)
        }
        return (value.text ?? "—", "")
    }

    static func range(_ r: ClosedRange<Double>, unit: String, system: UnitSystem) -> ClosedRange<Double> {
        let a = convert(r.lowerBound, unit: unit, to: system).0
        let b = convert(r.upperBound, unit: unit, to: system).0
        return min(a, b)...max(a, b)
    }
}

// MARK: - Keychain

enum Keychain {
    private static let service = "com.redline.obd"

    static func set(_ value: String, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

// MARK: - Settings

@MainActor
final class SettingsStore: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var vehicle: VehicleProfile { didSet { save(vehicle, "vehicle") } }
    @Published var aiPrefs: AIPreferences { didSet { save(aiPrefs, "aiPrefs") } }
    @Published var units: UnitSystem { didSet { defaults.set(units.rawValue, forKey: "units") } }
    @Published var aiModel: String { didSet { defaults.set(aiModel, forKey: "aiModel") } }
    @Published var includeAdapterLog: Bool { didSet { defaults.set(includeAdapterLog, forKey: "includeLog") } }
    @Published var autoConnect: Bool { didSet { defaults.set(autoConnect, forKey: "autoConnect") } }
    @Published var keepScreenOn: Bool { didSet { defaults.set(keepScreenOn, forKey: "keepScreenOn") } }
    @Published var hasAPIKey: Bool
    /// Optional, off by default: chat inside Redline using an Anthropic API key instead of the Claude app.
    @Published var useInAppAI: Bool { didSet { defaults.set(useInAppAI, forKey: "useInAppAI") } }

    init() {
        vehicle = SettingsStore.load("vehicle") ?? VehicleProfile()
        aiPrefs = SettingsStore.load("aiPrefs") ?? AIPreferences()
        units = UnitSystem(rawValue: UserDefaults.standard.string(forKey: "units") ?? "") ?? .metric
        aiModel = UserDefaults.standard.string(forKey: "aiModel") ?? AIModelOption.options[0].id
        includeAdapterLog = UserDefaults.standard.object(forKey: "includeLog") as? Bool ?? true
        autoConnect = UserDefaults.standard.object(forKey: "autoConnect") as? Bool ?? true
        keepScreenOn = UserDefaults.standard.object(forKey: "keepScreenOn") as? Bool ?? true
        hasAPIKey = !(Keychain.get("anthropic_api_key") ?? "").isEmpty
        useInAppAI = UserDefaults.standard.object(forKey: "useInAppAI") as? Bool ?? false
    }

    var apiKey: String { Keychain.get("anthropic_api_key") ?? "" }

    func setAPIKey(_ key: String) {
        Keychain.set(key.trimmingCharacters(in: .whitespacesAndNewlines), for: "anthropic_api_key")
        hasAPIKey = !apiKey.isEmpty
    }

    private func save<T: Encodable>(_ v: T, _ key: String) {
        if let d = try? JSONEncoder().encode(v) { defaults.set(d, forKey: key) }
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        guard let d = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
}

// MARK: - Saved reports & AI conversations

@MainActor
final class ReportStore: ObservableObject {
    @Published private(set) var reports: [ScanReport] = []

    private let dir: URL = {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Reports", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private let chatDir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Chats", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    init() { load() }

    func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        reports = files.filter { $0.pathExtension == "json" }
            .compactMap { try? ScanReport.decoder().decode(ScanReport.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func url(_ r: ScanReport) -> URL { dir.appendingPathComponent("scan-\(r.id.uuidString).json") }

    func save(_ r: ScanReport) {
        if let d = try? r.jsonData() { try? d.write(to: url(r), options: .atomic) }
        if let i = reports.firstIndex(where: { $0.id == r.id }) { reports[i] = r } else { reports.insert(r, at: 0) }
    }

    func delete(_ r: ScanReport) {
        try? FileManager.default.removeItem(at: url(r))
        try? FileManager.default.removeItem(at: chatURL(r.id))
        reports.removeAll { $0.id == r.id }
    }

    func report(id: UUID) -> ScanReport? { reports.first { $0.id == id } }

    /// Writes a nicely named copy for sharing and returns its URL.
    func exportFile(_ r: ScanReport, includeLog: Bool) throws -> URL {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd_HHmm"
        let name = "Redline-\(r.title.replacingOccurrences(of: " ", with: "_").filter { $0.isLetter || $0.isNumber || $0 == "_" })-\(f.string(from: r.createdAt)).json"
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try r.jsonData(includeLog: includeLog).write(to: out, options: .atomic)
        return out
    }

    private func chatURL(_ id: UUID) -> URL { chatDir.appendingPathComponent("\(id.uuidString).json") }

    func chat(for id: UUID) -> [ChatTurn] {
        guard let d = try? Data(contentsOf: chatURL(id)) else { return [] }
        return (try? JSONDecoder().decode([ChatTurn].self, from: d)) ?? []
    }

    func saveChat(_ turns: [ChatTurn], for id: UUID) {
        if let d = try? JSONEncoder().encode(turns) { try? d.write(to: chatURL(id), options: .atomic) }
    }
}
