import Foundation

// MARK: - Transport

/// Byte pipe to an ELM327-compatible adapter (BLE, simulator, ...).
public protocol OBDTransport: AnyObject {
    /// Send raw bytes to the adapter.
    func write(_ data: Data)
    /// Set by `ELM327`. The transport calls it (from any thread) with bytes received from the adapter.
    var receiveHandler: ((Data) -> Void)? { get set }
}

// MARK: - Errors

public enum ELMError: Error, LocalizedError, Equatable {
    case timeout(String)
    case noData
    case unableToConnect
    case busError(String)
    case unknownCommand(String)
    case negativeResponse(service: UInt8, code: UInt8)
    case invalidResponse(String)
    case notConnected

    public var errorDescription: String? {
        switch self {
        case .timeout(let cmd): return "The adapter did not answer \"\(cmd)\" in time."
        case .noData: return "The vehicle returned no data for this request."
        case .unableToConnect: return "The adapter could not talk to the vehicle. Is the ignition ON?"
        case .busError(let s): return "Vehicle bus error: \(s)"
        case .unknownCommand(let cmd): return "The adapter did not understand \"\(cmd)\"."
        case .negativeResponse(let svc, let code):
            return String(format: "ECU rejected service %02X", Int(svc)) + " (\(ELMError.nrcName(code)))"
        case .invalidResponse(let s): return "Unexpected response: \(s)"
        case .notConnected: return "No adapter connected."
        }
    }

    public static func nrcName(_ code: UInt8) -> String {
        switch code {
        case 0x10: return "general reject"
        case 0x11: return "service not supported"
        case 0x12: return "sub-function not supported"
        case 0x13: return "invalid message length"
        case 0x21: return "busy, repeat request"
        case 0x22: return "conditions not correct"
        case 0x31: return "request out of range"
        case 0x78: return "response pending"
        default: return String(format: "code %02X", code)
        }
    }
}

// MARK: - Log

public struct ELMLogEntry: Codable, Identifiable, Hashable, Sendable {
    public enum Direction: String, Codable, Sendable { case tx, rx, info, error }
    public var id = UUID()
    public var date: Date
    public var direction: Direction
    public var text: String

    public init(date: Date = Date(), direction: Direction, text: String) {
        self.date = date
        self.direction = direction
        self.text = text
    }
}

// MARK: - Async mutex (FIFO)

public actor AsyncMutex {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func lock() async {
        if !locked { locked = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    public func unlock() {
        if waiters.isEmpty { locked = false } else { waiters.removeFirst().resume() }
    }
}

// MARK: - ELM327 command channel

/// Serializes commands to an ELM327 and collects responses up to the `>` prompt.
public final class ELM327: @unchecked Sendable {
    public let transport: OBDTransport
    /// Called for every TX/RX line (from arbitrary threads).
    public var logHandler: (@Sendable (ELMLogEntry) -> Void)?

    private let lock = NSLock()
    private var buffer = ""
    private var waiter: CheckedContinuation<String, Error>?
    private var token: UInt64 = 0
    private var needsSettle = false
    private let mutex = AsyncMutex()

    public init(transport: OBDTransport) {
        self.transport = transport
        transport.receiveHandler = { [weak self] data in self?.feed(data) }
    }

    /// Feed raw bytes from the adapter.
    public func feed(_ data: Data) {
        let chunk = String(decoding: data.filter { $0 != 0 }, as: UTF8.self)
        var result: String?
        var cont: CheckedContinuation<String, Error>?
        lock.lock()
        buffer += chunk
        if let r = buffer.range(of: ">") {
            result = String(buffer[..<r.lowerBound])
            buffer = String(buffer[r.upperBound...])
            cont = waiter
            waiter = nil
        }
        lock.unlock()
        if let cont, let result {
            let shown = result.replacingOccurrences(of: "\r", with: "⏎").replacingOccurrences(of: "\n", with: "")
            logHandler?(ELMLogEntry(direction: .rx, text: shown))
            cont.resume(returning: result)
        }
    }

    /// Send a command and return the raw text received before the `>` prompt.
    public func send(_ command: String, timeout: TimeInterval = 5) async throws -> String {
        await mutex.lock()
        do {
            let r = try await sendLocked(command, timeout: timeout)
            await mutex.unlock()
            return r
        } catch {
            await mutex.unlock()
            throw error
        }
    }

    private func takeSettleFlag() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let settle = needsSettle
        needsSettle = false
        return settle
    }

    private func beginCommand() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        token &+= 1
        buffer = ""
        return token
    }

    private func setWaiter(_ cont: CheckedContinuation<String, Error>) {
        lock.lock()
        waiter = cont
        lock.unlock()
    }

    private func sendLocked(_ command: String, timeout: TimeInterval) async throws -> String {
        if takeSettleFlag() {
            // A previous command timed out; give the adapter a moment to finish and drop its late output.
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        let myToken = beginCommand()

        logHandler?(ELMLogEntry(direction: .tx, text: command))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                setWaiter(cont)
                transport.write(Data((command + "\r").utf8))
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.expire(token: myToken, error: ELMError.timeout(command))
                }
            }
        } onCancel: { [weak self] in
            self?.expire(token: myToken, error: CancellationError())
        }
    }

    private func expire(token t: UInt64, error: Error) {
        lock.lock()
        var cont: CheckedContinuation<String, Error>?
        if t == token, let w = waiter {
            cont = w
            waiter = nil
            needsSettle = true
        }
        lock.unlock()
        if let cont {
            logHandler?(ELMLogEntry(direction: .error, text: error.localizedDescription))
            cont.resume(throwing: error)
        }
    }

    // MARK: Response cleaning

    static let errorMarkers = ["NO DATA", "UNABLE TO CONNECT", "CAN ERROR", "BUS ERROR", "BUS BUSY",
                               "FB ERROR", "DATA ERROR", "BUFFER FULL", "STOPPED", "<RX ERROR",
                               "LV RESET", "ACT ALERT", "ERR"]

    /// Split the raw reply into meaningful upper-cased lines (drops echo, SEARCHING..., BUS INIT).
    public static func lines(from raw: String, command: String) -> [String] {
        let cmdKey = command.uppercased().replacingOccurrences(of: " ", with: "")
        return raw
            .replacingOccurrences(of: "\n", with: "\r")
            .split(separator: "\r")
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            .filter { line in
                if line.isEmpty { return false }
                if line.replacingOccurrences(of: " ", with: "") == cmdKey { return false }
                if line.hasPrefix("SEARCHING") || line.hasPrefix("BUS INIT") { return false }
                return true
            }
    }

    /// Send an OBD request and return clean data lines, mapping adapter error strings to errors.
    public func query(_ command: String, timeout: TimeInterval = 5) async throws -> [String] {
        let raw = try await send(command, timeout: timeout)
        let all = ELM327.lines(from: raw, command: command)
        let data = all.filter { line in !ELM327.errorMarkers.contains(where: { line.contains($0) }) && line != "?" }
        if !data.isEmpty { return data }
        if all.contains("?") { throw ELMError.unknownCommand(command) }
        if all.contains(where: { $0.contains("UNABLE TO CONNECT") }) { throw ELMError.unableToConnect }
        if let bus = all.first(where: { $0.contains("ERROR") || $0.contains("BUSY") || $0.contains("STOPPED") }) {
            throw ELMError.busError(bus)
        }
        throw ELMError.noData
    }
}
