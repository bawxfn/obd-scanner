import Foundation

public struct VINInfo: Codable, Hashable, Sendable {
    public var vin: String
    public var wmi: String
    public var manufacturer: String?
    public var region: String
    /// Possible model years (the year code repeats every 30 years).
    public var modelYears: [Int]
    /// North American check digit (position 9). nil if not applicable.
    public var checkDigitValid: Bool?
    public var plantCode: String
    public var serial: String

    public static func decode(_ raw: String) -> VINInfo? {
        let vin = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard vin.count == 17 else { return nil }
        let c = Array(vin)
        let wmi = String(c[0..<3])
        return VINInfo(vin: vin, wmi: wmi, manufacturer: manufacturer(wmi), region: region(c[0]),
                       modelYears: years(c[9]), checkDigitValid: checkDigit(c),
                       plantCode: String(c[10]), serial: String(c[11...]))
    }

    static func region(_ ch: Character) -> String {
        switch ch {
        case "A"..."H": return "Africa"
        case "J"..."R": return "Asia"
        case "S"..."Z": return "Europe"
        case "1"..."5": return "North America"
        case "6", "7": return "Oceania"
        case "8", "9": return "South America"
        default: return "Unknown"
        }
    }

    static func years(_ ch: Character) -> [Int] {
        let codes = Array("ABCDEFGHJKLMNPRSTVWXY123456789")
        guard let i = codes.firstIndex(of: ch) else { return [] }
        let now = Calendar(identifier: .gregorian).component(.year, from: Date()) + 1
        return [1980 + i, 2010 + i, 2040 + i].filter { $0 <= now }
    }

    static func checkDigit(_ c: [Character]) -> Bool? {
        let values: [Character: Int] = ["A": 1, "B": 2, "C": 3, "D": 4, "E": 5, "F": 6, "G": 7, "H": 8,
                                        "J": 1, "K": 2, "L": 3, "M": 4, "N": 5, "P": 7, "R": 9,
                                        "S": 2, "T": 3, "U": 4, "V": 5, "W": 6, "X": 7, "Y": 8, "Z": 9]
        let weights = [8, 7, 6, 5, 4, 3, 2, 10, 0, 9, 8, 7, 6, 5, 4, 3, 2]
        var sum = 0
        for (i, ch) in c.enumerated() {
            let v: Int
            if let n = ch.wholeNumberValue { v = n } else if let n = values[ch] { v = n } else { return false }
            sum += v * weights[i]
        }
        let r = sum % 11
        let expected: Character = r == 10 ? "X" : Character(String(r))
        return c[8] == expected
    }

    static func manufacturer(_ wmi: String) -> String? {
        if let m = wmiTable[wmi] { return m }
        if let m = wmiTable[String(wmi.prefix(2))] { return m }
        return nil
    }

    static let wmiTable: [String: String] = [
        "1C3": "Chrysler", "1C4": "Chrysler/Jeep/Dodge", "1C6": "Ram", "1D7": "Dodge", "1FA": "Ford", "1FD": "Ford",
        "1FM": "Ford", "1FT": "Ford", "1FU": "Freightliner", "1G1": "Chevrolet", "1G2": "Pontiac", "1G4": "Buick",
        "1G6": "Cadillac", "1GC": "Chevrolet (truck)", "1GT": "GMC (truck)", "1GN": "Chevrolet (SUV)", "1GK": "GMC (SUV)",
        "1HG": "Honda (USA)", "1J4": "Jeep", "1J8": "Jeep", "1LN": "Lincoln", "1ME": "Mercury", "1N4": "Nissan (USA)",
        "1N6": "Nissan (USA truck)", "1VW": "Volkswagen (USA)", "1YV": "Mazda (USA)", "1ZV": "Ford/Mazda (AutoAlliance)",
        "2C3": "Chrysler (Canada)", "2C4": "Chrysler (Canada)", "2FA": "Ford (Canada)", "2FM": "Ford (Canada)",
        "2G1": "Chevrolet (Canada)", "2HG": "Honda (Canada)", "2HK": "Honda (Canada)",
        "2T1": "Toyota (Canada)", "2T3": "Toyota (Canada)", "3C4": "Chrysler (Mexico)", "3C6": "Ram (Mexico)",
        "3FA": "Ford (Mexico)", "3G1": "Chevrolet (Mexico)", "3GN": "Chevrolet (Mexico)", "3HG": "Honda (Mexico)",
        "3KP": "Kia (Mexico)", "3N1": "Nissan (Mexico)", "3VW": "Volkswagen (Mexico)", "4F2": "Mazda", "4S3": "Subaru (USA)",
        "4S4": "Subaru (USA)", "4T1": "Toyota (USA)", "4T3": "Toyota (USA)", "4T4": "Toyota (USA)", "4US": "BMW (USA)",
        "5FN": "Honda (USA)", "5J6": "Honda (USA)", "5N1": "Nissan (USA)", "5NP": "Hyundai (USA)", "5NM": "Hyundai (USA)",
        "5TD": "Toyota (USA)", "5TF": "Toyota (USA truck)", "5UX": "BMW (USA SUV)", "5XY": "Kia/Hyundai (USA)",
        "5YJ": "Tesla", "7SA": "Tesla", "8AP": "Fiat (Argentina)", "8AC": "Mercedes-Benz (Argentina)", "8AF": "Ford (Argentina)",
        "8AG": "Chevrolet (Argentina)", "8AJ": "Toyota (Argentina)", "8AW": "Volkswagen (Argentina)", "8AD": "Peugeot (Argentina)",
        "8A1": "Renault (Argentina)", "8BC": "Citroën (Argentina)", "9BD": "Fiat (Brazil)", "9BG": "Chevrolet (Brazil)",
        "9BW": "Volkswagen (Brazil)", "9BF": "Ford (Brazil)", "93H": "Honda (Brazil)", "93Y": "Renault (Brazil)",
        "9BR": "Toyota (Brazil)", "JA3": "Mitsubishi", "JA4": "Mitsubishi", "JF1": "Subaru", "JF2": "Subaru",
        "JHM": "Honda", "JHL": "Honda", "JM1": "Mazda", "JM3": "Mazda", "JN1": "Nissan", "JN8": "Nissan",
        "JT2": "Toyota", "JT3": "Toyota", "JTD": "Toyota", "JTE": "Toyota", "JTH": "Lexus", "JTJ": "Lexus", "JTM": "Toyota",
        "JTN": "Toyota", "KL1": "Chevrolet (Korea)", "KM8": "Hyundai", "KMH": "Hyundai", "KNA": "Kia", "KND": "Kia",
        "LRW": "Tesla (China)", "SAJ": "Jaguar", "SAL": "Land Rover", "SCA": "Rolls-Royce", "SCC": "Lotus",
        "TMB": "Škoda", "VF1": "Renault", "VF3": "Peugeot", "VF7": "Citroën", "VSS": "SEAT", "WA1": "Audi (SUV)",
        "WAU": "Audi", "WBA": "BMW", "WBS": "BMW M", "WBX": "BMW (SUV)", "WDB": "Mercedes-Benz", "WDC": "Mercedes-Benz (SUV)",
        "WDD": "Mercedes-Benz", "W1K": "Mercedes-Benz", "W1N": "Mercedes-Benz (SUV)", "WF0": "Ford (Germany)",
        "WMW": "MINI", "WP0": "Porsche", "WP1": "Porsche (SUV)", "WVW": "Volkswagen", "WVG": "Volkswagen (SUV)",
        "W0L": "Opel/Vauxhall", "YV1": "Volvo", "YV4": "Volvo (SUV)", "ZAR": "Alfa Romeo", "ZFA": "Fiat", "ZFF": "Ferrari",
    ]
}
