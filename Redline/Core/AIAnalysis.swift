import Foundation

public struct AIModelOption: Identifiable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var detail: String

    public static let options: [AIModelOption] = [
        AIModelOption(id: "claude-opus-5-5", label: "Claude Opus 5.5", detail: "Best diagnosis quality (recommended)"),
        AIModelOption(id: "claude-sonnet-5-5", label: "Claude Sonnet 5.5", detail: "Fast and cheaper"),
        AIModelOption(id: "claude-haiku-5-5", label: "Claude Haiku 5.5", detail: "Fastest, lowest cost"),
        AIModelOption(id: "claude-fable-5-2", label: "Claude Fable 5.2", detail: "Deepest reasoning, highest cost"),
    ]
}

public struct AIPreferences: Codable, Hashable, Sendable {
    public var location: String = ""
    public var currency: String = ""
    public var skillLevel: String = "Beginner — basic hand tools"
    public var shopLaborRate: String = ""

    public init() {}
}

public struct ChatTurn: Codable, Hashable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public var id = UUID()
    public var role: Role
    public var text: String
    /// Hidden turns (e.g. the JSON payload) are sent to the API but not rendered as chat bubbles.
    public var hidden: Bool = false

    public init(role: Role, text: String, hidden: Bool = false) {
        self.role = role
        self.text = text
        self.hidden = hidden
    }
}

public enum AIPrompt {
    public static let system = """
    You are a master automotive diagnostic technician (ASE Master + L1) helping a car owner understand an OBD-II scan \
    from their own scan tool. You receive a JSON report produced by the "Redline OBD" app: trouble codes (stored / pending / \
    permanent, per ECU), freeze frame data, readiness monitors, a live sensor snapshot, Mode 06 on-board test results \
    (misfire counts per cylinder, catalyst and O2 sensor tests with pass/fail limits), in-use performance counters, VIN, \
    calibration IDs, optional time-series recordings, and the owner's own description of symptoms.

    How to reason:
    - Cross-check evidence. Use fuel trims (STFT + LTFT), O2 sensor behaviour, MAF g/s vs. expected for the engine size \
    and RPM, coolant temperature, freeze-frame conditions, and Mode 06 results to confirm or rule out causes. Say which \
    data points support each conclusion.
    - Distinguish root causes from downstream codes (e.g. a misfire or lean condition can set a catalyst code).
    - Treat manufacturer-specific codes (P1xxx, B/C/U with 1 or 2 as the second digit) carefully: the generic text may \
    not apply; say when the exact meaning depends on the make.
    - If the VIN decodes to a known vehicle, use common known failure patterns and TSB-style knowledge for that platform, \
    but label anything you are not certain about.
    - If important data is missing (e.g. no live data at operating temperature, monitors incomplete), say exactly what to \
    capture next with the app (e.g. "record a 10-minute drive including highway speed").

    Respond in Markdown with these sections:
    ## Summary
    Two or three sentences in plain language. Include an overall severity: 🟢 OK to drive / 🟡 drive soon to repair / \
    🔴 stop driving, and why.
    ## Findings
    For each problem (most important first): what the code/data means, the evidence, and the ranked likely causes with a \
    rough probability for each.
    ## Diagnostic steps
    Cheapest/easiest checks first, with what result points to which cause.
    ## Repair options
    For each likely fix: parts (with typical OEM vs aftermarket choice), tools, DIY difficulty (1–5), DIY time, and a \
    **cost estimate table** with DIY parts cost vs. independent shop vs. dealer (parts + labor), in the owner's currency \
    and location when given. Give ranges and say they are estimates.
    ## DIY or shop?
    A clear recommendation based on the owner's skill level, safety risk, and special tools needed.
    ## Before you clear codes
    What clearing will reset (readiness monitors, freeze frame) and whether it is wise right now.
    ## Next data to collect
    Specific things to capture with the app next time.

    Be direct and practical. Never invent data that is not in the report. Remind the owner to confirm with a physical \
    inspection when the evidence is weak. Safety-critical issues (brakes, steering, overheating, oil pressure, fuel leaks, \
    flashing check-engine light) must be called out first.
    """

    public static func firstMessage(reportJSON: String, prefs: AIPreferences) -> String {
        var ctx: [String] = []
        if !prefs.location.isEmpty { ctx.append("Location: \(prefs.location)") }
        if !prefs.currency.isEmpty { ctx.append("Currency for estimates: \(prefs.currency)") }
        if !prefs.skillLevel.isEmpty { ctx.append("My DIY skill level: \(prefs.skillLevel)") }
        if !prefs.shopLaborRate.isEmpty { ctx.append("Typical local shop labor rate: \(prefs.shopLaborRate)") }
        return """
        Please analyze my vehicle scan and tell me what's wrong, how to fix it, what it will cost, and whether I should \
        do it myself or go to a shop.

        \(ctx.joined(separator: "\n"))

        Scan report (JSON):
        ```json
        \(reportJSON)
        ```
        """
    }

    /// Text to paste into a Claude chat (when not using the in-app API).
    public static func clipboardPrompt(reportJSON: String, prefs: AIPreferences) -> String {
        "Instructions:\n" + system + "\n\n---\n\n" + firstMessage(reportJSON: reportJSON, prefs: prefs)
    }

    /// Everything Claude needs in one message, for sending to the Claude app (your own Claude account).
    public static func claudeAppMessage(report: ScanReport, prefs: AIPreferences) throws -> String {
        clipboardPrompt(reportJSON: try report.compactJSON(), prefs: prefs)
    }

    /// Request body for POST https://api.anthropic.com/v1/messages
    public static func requestBody(model: String, turns: [ChatTurn], maxTokens: Int = 8000, stream: Bool = true) throws -> Data {
        let messages: [[String: Any]] = turns.map { ["role": $0.role.rawValue, "content": $0.text] }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": stream,
            "system": system,
            "messages": messages,
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [])
    }
}

/// Parses Anthropic Messages API server-sent events, one line at a time.
public struct SSEParser: Sendable {
    public enum Event: Equatable, Sendable {
        case text(String)
        case stop(reason: String?)
        case error(String)
        case usage(input: Int?, output: Int?)
        case ignored
    }

    private var stopReason: String?

    public init() {}

    public mutating func feed(line: String) -> Event {
        guard line.hasPrefix("data:") else { return .ignored }
        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else { return .ignored }
        switch type {
        case "content_block_delta":
            if let delta = obj["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
               let t = delta["text"] as? String { return .text(t) }
            return .ignored
        case "message_start":
            if let m = obj["message"] as? [String: Any], let u = m["usage"] as? [String: Any] {
                return .usage(input: u["input_tokens"] as? Int, output: u["output_tokens"] as? Int)
            }
            return .ignored
        case "message_delta":
            if let d = obj["delta"] as? [String: Any], let r = d["stop_reason"] as? String { stopReason = r }
            if let u = obj["usage"] as? [String: Any] { return .usage(input: u["input_tokens"] as? Int, output: u["output_tokens"] as? Int) }
            return .ignored
        case "message_stop":
            return .stop(reason: stopReason)
        case "error":
            let e = obj["error"] as? [String: Any]
            return .error((e?["message"] as? String) ?? "Unknown API error")
        default:
            return .ignored
        }
    }

    /// Extracts a readable message from a non-200 JSON error body.
    public static func errorMessage(from body: Data, status: Int) -> String {
        if let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
           let e = obj["error"] as? [String: Any], let m = e["message"] as? String {
            let type = (e["type"] as? String).map { " (\($0))" } ?? ""
            return "HTTP \(status)\(type): \(m)"
        }
        switch status {
        case 401: return "HTTP 401: invalid API key."
        case 429: return "HTTP 429: rate limited — wait a moment and retry."
        case 529: return "HTTP 529: Anthropic API overloaded — retry shortly."
        default: return "HTTP \(status): \(String(decoding: body.prefix(300), as: UTF8.self))"
        }
    }
}
