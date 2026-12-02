import XCTest
@testable import RedlineCore

final class DecodingTests: XCTestCase {
    func testDTCDecode() {
        XCTAssertEqual(DTC.decode(0x01, 0x71), "P0171")
        XCTAssertEqual(DTC.decode(0x03, 0x01), "P0301")
        XCTAssertEqual(DTC.decode(0xC1, 0x00), "U0100")
        XCTAssertEqual(DTC.decode(0x41, 0x23), "C0123")
        XCTAssertEqual(DTC.decode(0x81, 0x00), "B0100")
        XCTAssertEqual(DTC.decode(0x24, 0x2F), "P242F")
        XCTAssertNil(DTC.decode(0, 0))
    }

    func testDTCDatabase() {
        XCTAssertEqual(DTCDatabase.lookup("P0136"), "O2 Sensor Circuit Malfunction (Bank 1 Sensor 2)")
        XCTAssertEqual(DTCDatabase.lookup("P0141"), "O2 Sensor Heater Circuit Malfunction (Bank 1 Sensor 2)")
        XCTAssertEqual(DTCDatabase.lookup("P0167"), "O2 Sensor Heater Circuit Malfunction (Bank 2 Sensor 3)")
        XCTAssertEqual(DTCDatabase.lookup("P0302"), "Cylinder 2 Misfire Detected")
        XCTAssertEqual(DTCDatabase.lookup("P0171"), "System Too Lean (Bank 1)")
        XCTAssertEqual(DTCDatabase.lookup("P0296"), "Cylinder 12 Contribution/Balance Fault")
        XCTAssertEqual(DTCDatabase.lookup("P0038"), "HO2S Heater Control Circuit High (Bank 1 Sensor 2)")
        XCTAssertTrue(DTCDatabase.lookup("P0352")!.contains("Coil B"))
        XCTAssertNil(DTCDatabase.lookup("P013B"))
        XCTAssertGreaterThan(DTCDatabase.count, 450)
        let i = DTC.info("P1456")
        XCTAssertTrue(i.manufacturerSpecific)
        XCTAssertFalse(i.isGenericDefinition)
        XCTAssertEqual(DTC.info("P0301").severity, .high)
        XCTAssertEqual(DTC.info("P0442").severity, .low)
        XCTAssertEqual(DTC.info("P0217").severity, .critical)
    }

    func testPIDDecoding() {
        func v(_ pid: UInt8, _ hex: String) -> Double? { PIDReading(pid: pid, ecu: "7E8", data: Hex.bytes(hex)).primaryNumber }
        XCTAssertEqual(v(0x0C, "1AF8")!, 1726, accuracy: 0.01)
        XCTAssertEqual(v(0x05, "7B")!, 83)
        XCTAssertEqual(v(0x06, "80")!, 0, accuracy: 0.01)
        XCTAssertEqual(v(0x07, "92")!, 14.06, accuracy: 0.01)
        XCTAssertEqual(v(0x10, "0154")!, 3.40, accuracy: 0.001)
        XCTAssertEqual(v(0x42, "3714")!, 14.1, accuracy: 0.001)
        XCTAssertEqual(v(0x32, "FFF8")!, -2, accuracy: 0.001)
        XCTAssertEqual(v(0xA6, "0001E240")!, 12345.6, accuracy: 0.01)
        XCTAssertEqual(v(0x3C, "1770")!, 560, accuracy: 0.01)
        let o2 = PIDReading(pid: 0x15, ecu: "7E8", data: [0x5A, 0xFF])
        XCTAssertEqual(o2.values.count, 1)
        XCTAssertEqual(o2.values[0].value!, 0.45, accuracy: 0.001)
        let fs = PIDReading(pid: 0x03, ecu: "7E8", data: [0x02, 0x00])
        XCTAssertEqual(fs.values[0].text, "Closed loop — using O2 sensor feedback")
        // short data is shown raw, not crashed on
        let short = PIDReading(pid: 0x0C, ecu: "7E8", data: [0x1A])
        XCTAssertEqual(short.values[0].text, "1A")
        XCTAssertEqual(decodeSupportedBitmap([0xBE, 0x1F, 0xA8, 0x13], base: 0).prefix(6), [0x01, 0x03, 0x04, 0x05, 0x06, 0x07])
    }

    func testPIDTableSanity() {
        for (pid, def) in PIDRegistry.all {
            XCTAssertEqual(pid, def.pid)
            XCTAssertGreaterThan(def.bytes, 0)
            // decoding with exactly the right number of bytes must not crash and must yield something
            XCTAssertFalse(def.decode([UInt8](repeating: 0x7F, count: def.bytes)).isEmpty, def.name)
            XCTAssertFalse(def.decode([UInt8](repeating: 0xFF, count: def.bytes)).isEmpty, def.name)
            XCTAssertFalse(def.decode([UInt8](repeating: 0x00, count: def.bytes)).isEmpty, def.name)
        }
        XCTAssertGreaterThan(PIDRegistry.all.count, 150)
    }

    func testMonitorStatus() {
        // MIL on, 2 DTCs, spark, misfire/fuel/components supported & complete; catalyst/evap/O2/heater/EGR supported,
        // catalyst incomplete
        let s = MonitorStatus.decode([0x82, 0x07, 0xE5, 0x01])
        XCTAssertTrue(s.milOn)
        XCTAssertEqual(s.dtcCount, 2)
        XCTAssertEqual(s.ignition, .spark)
        XCTAssertEqual(s.incomplete.map(\.name), ["Catalyst"])
        XCTAssertEqual(Set(s.supported.map(\.name)), ["Misfire", "Fuel System", "Components", "Catalyst", "Evaporative System", "Oxygen Sensor", "Oxygen Sensor Heater", "EGR/VVT System"])
        XCTAssertTrue(s.readyForInspection)
        let diesel = MonitorStatus.decode([0x00, 0x0F, 0x02, 0x02])
        XCTAssertEqual(diesel.ignition, .compression)
        XCTAssertEqual(diesel.incomplete.map(\.name), ["NOx/SCR Aftertreatment"])
    }

    func testVIN() {
        let v = VINInfo.decode("1HGCM82633A004352")!
        XCTAssertEqual(v.checkDigitValid, true)
        XCTAssertEqual(v.manufacturer, "Honda (USA)")
        XCTAssertTrue(v.modelYears.contains(2003))
        XCTAssertEqual(v.region, "North America")
        XCTAssertEqual(VINInfo.decode("1HGCM82634A004352")!.checkDigitValid, false)
        XCTAssertNil(VINInfo.decode("SHORT"))
    }
}

final class ParserTests: XCTestCase {
    func testCAN11SingleAndMultiECU() {
        let lines = ["7E8 06 41 00 BE 3E B8 11", "7E9 06 41 00 80 08 00 00"]
        let m = ResponseParser.parse(lines: lines, service: 1, family: .can11)
        XCTAssertEqual(m.count, 2)
        XCTAssertEqual(m[0].ecu, "7E8")
        XCTAssertEqual(m[0].payload, [0x41, 0x00, 0xBE, 0x3E, 0xB8, 0x11])
        XCTAssertEqual(m[1].ecu, "7E9")
    }

    func testCAN11PaddingIsTruncated() {
        let m = ResponseParser.parse(lines: ["7E8 03 41 0D 32 AA AA AA AA"], service: 1, family: .can11)
        XCTAssertEqual(m.first?.payload, [0x41, 0x0D, 0x32])
    }

    func testCAN11MultiFrameVIN() {
        let lines = ["7E8 10 14 49 02 01 31 48 47", "7E8 21 43 4D 38 32 36 33 33", "7E8 22 41 30 30 34 33 35 32"]
        let m = ResponseParser.parse(lines: lines, service: 9, family: .can11)
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(m[0].payload.count, 20)
        XCTAssertEqual(String(decoding: m[0].payload.dropFirst(3), as: UTF8.self), "1HGCM82633A004352")
    }

    func testHeadersOffMultiFrame() {
        let lines = ["014", "0: 49 02 01 31 48 47", "1: 43 4D 38 32 36 33 33", "2: 41 30 30 34 33 35 32"]
        let m = ResponseParser.parse(lines: lines, service: 9, family: .can11)
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(String(decoding: m[0].payload.dropFirst(3), as: UTF8.self), "1HGCM82633A004352")
    }

    func testCAN29() {
        let m = ResponseParser.parse(lines: ["18 DA F1 10 03 41 0D 00 00 00 00 00"], service: 1, family: .can29)
        XCTAssertEqual(m.first?.ecu, "10")
        XCTAssertEqual(m.first?.payload, [0x41, 0x0D, 0x00])
    }

    func testLegacyWithChecksum() {
        let lines = ["48 6B 10 43 01 71 03 01 00 00 D2", "48 6B 10 43 04 20 00 00 00 00 00"]
        let m = ResponseParser.parse(lines: lines, service: 3, family: .legacy)
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(m[0].ecu, "10")
        XCTAssertEqual(m[0].frames.count, 2)
        XCTAssertEqual(DTC.codes(from: m[0], family: .legacy), ["P0171", "P0301", "P0420"])
    }

    func testSpacesOff() {
        let m = ResponseParser.parse(lines: ["7E8064100BE3EB811"], service: 1, family: .can11)
        XCTAssertEqual(m.first?.payload, [0x41, 0x00, 0xBE, 0x3E, 0xB8, 0x11])
    }

    func testNegativeAndPendingResponses() {
        let m = ResponseParser.parse(lines: ["7E8 03 7F 0A 78", "7E8 03 7F 0A 11"], service: 0x0A, family: .can11)
        XCTAssertEqual(m.count, 1)
        XCTAssertTrue(m[0].isNegative)
    }

    func testCANDTCCount() {
        let m = ECUMessage(ecu: "7E8", payload: [0x43, 0x02, 0x01, 0x71, 0x03, 0x01], frames: [])
        XCTAssertEqual(DTC.codes(from: m, family: .can11), ["P0171", "P0301"])
        let none = ECUMessage(ecu: "7E8", payload: [0x43, 0x00], frames: [])
        XCTAssertEqual(DTC.codes(from: none, family: .can11), [])
    }

    func testELMLineCleaning() {
        let raw = "0100\rSEARCHING...\r7E8 06 41 00 BE 3E B8 11\r\r"
        XCTAssertEqual(ELM327.lines(from: raw, command: "0100"), ["7E8 06 41 00 BE 3E B8 11"])
        XCTAssertEqual(OBDProtocolInfo.parseDPN("A6"), 6)
        XCTAssertEqual(OBDProtocolInfo.parseDPN("3"), 3)
        XCTAssertEqual(OBDProtocolInfo.parseDPN("AA"), 0xA)
    }

    func testMode06Parse() {
        let p: [UInt8] = [0x46, 0x21, 0x80, 0x01, 0x01, 0x36, 0x00, 0x00, 0x01, 0x2C,
                          0x21, 0x81, 0x16, 0x13, 0x88, 0x00, 0x00, 0x27, 0x10]
        let r = Mode06.parse(ECUMessage(ecu: "7E8", payload: p, frames: [p]))
        XCTAssertEqual(r.count, 2)
        XCTAssertFalse(r[0].passed) // 310 > 300
        XCTAssertEqual(r[0].monitor, "Catalyst Monitor Bank 1")
        XCTAssertTrue(r[1].passed)
        XCTAssertEqual(r[1].value, 460, accuracy: 0.001) // 5000*0.1-40
        XCTAssertEqual(r[1].unit, "°C")
    }

    func testSSEParser() {
        var p = SSEParser()
        let stream = """
        event: message_start
        data: {"type": "message_start", "message": {"id": "msg_1", "type": "message", "role": "assistant", "content": [], "model": "claude-opus-5-5", "stop_reason": null, "stop_sequence": null, "usage": {"input_tokens": 25, "output_tokens": 1}}}

        event: content_block_start
        data: {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}}

        event: ping
        data: {"type": "ping"}

        event: content_block_delta
        data: {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Hello"}}

        event: content_block_delta
        data: {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "!"}}

        event: message_delta
        data: {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence":null}, "usage": {"output_tokens": 15}}

        event: message_stop
        data: {"type": "message_stop"}
        """
        var text = ""
        var stop: String?
        for line in stream.split(separator: "\n", omittingEmptySubsequences: false) {
            switch p.feed(line: String(line)) {
            case .text(let t): text += t
            case .stop(let r): stop = r
            default: break
            }
        }
        XCTAssertEqual(text, "Hello!")
        XCTAssertEqual(stop, "end_turn")
        XCTAssertEqual(p.feed(line: #"data: {"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}}"#), .error("Overloaded"))
        let body = try! AIPrompt.requestBody(model: "claude-opus-5-5", turns: [ChatTurn(role: .user, text: "hi")])
        let obj = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
        XCTAssertEqual(obj["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(obj["stream"] as? Bool, true)
        XCTAssertEqual((obj["messages"] as? [[String: Any]])?.first?["role"] as? String, "user")
    }
}

/// A transport that never answers, to test timeouts.
final class DeadTransport: OBDTransport {
    var receiveHandler: ((Data) -> Void)?
    var written: [String] = []
    func write(_ data: Data) { written.append(String(decoding: data, as: UTF8.self)) }
}

final class SessionTests: XCTestCase {
    func makeSession(_ bus: SimulatedAdapter.Bus, multiPID: Bool = true) -> (OBDSession, SimulatedAdapter, ELM327) {
        let sim = SimulatedAdapter(bus: bus)
        sim.responseDelay = 0.001
        sim.supportsMultiPID = multiPID
        let elm = ELM327(transport: sim)
        return (OBDSession(elm: elm, adapterName: "Sim"), sim, elm)
    }

    func runFullScan(_ bus: SimulatedAdapter.Bus, multiPID: Bool = true) async throws -> ScanReport {
        let (s, _, _) = makeSession(bus, multiPID: multiPID)
        let info = try await s.initialize()
        XCTAssertEqual(info.elmVersion, "ELM327 v1.5")
        XCTAssertEqual(info.batteryVoltage, 14.2)
        var v = VehicleProfile()
        v.make = "Honda"
        v.symptoms = "Rough idle when cold"
        return await s.fullScan(vehicle: v) { _ in }
    }

    func testFullScanCAN11() async throws {
        let r = try await runFullScan(.can11)
        XCTAssertEqual(r.adapter.protocolNumber, 6)
        XCTAssertEqual(r.dtcs(.stored).map(\.code), ["P0171", "P0301"])
        XCTAssertEqual(r.dtcs(.pending).map(\.code), ["P0420"])
        XCTAssertEqual(r.dtcs(.permanent).map(\.code), ["P0171"])
        XCTAssertEqual(r.vin?.vin, "1HGCM82633A004352")
        XCTAssertEqual(r.vin?.checkDigitValid, true)
        XCTAssertEqual(r.monitorStatus?.milOn, true)
        XCTAssertEqual(r.monitorStatus?.incomplete.map(\.name), ["Catalyst"])
        XCTAssertNotNil(r.monitorsThisDriveCycle)
        XCTAssertEqual(r.freezeFrames.first?.triggerDTC, "P0171")
        XCTAssertGreaterThan(r.freezeFrames.first?.readings.count ?? 0, 20)
        XCTAssertEqual(r.ecus.map(\.address), ["7E8", "7E9"])
        XCTAssertEqual(r.ecus.first?.name, "ECM -EngineControl")
        XCTAssertEqual(r.ecus.first?.calibrationIDs, ["37805-RAA-A630"])
        XCTAssertEqual(r.ecus.first?.cvns, ["1A2B3C4D"])
        XCTAssertEqual(r.ecus.last?.role, "Transmission control module (TCM)")
        // live snapshot covers all engine PIDs except the monitor status ones
        let enginePIDs = Set(r.liveData.filter { $0.ecu == "7E8" }.map(\.pid))
        XCTAssertTrue(enginePIDs.isSuperset(of: [0x04, 0x05, 0x0C, 0x10, 0x42, 0x51]))
        XCTAssertEqual(r.liveData.first { $0.pid == 0x07 }?.primaryNumber ?? 0, 14.06, accuracy: 0.01)
        XCTAssertTrue(r.adapter.multiPIDRequests)
        // mode 06: catalyst fails, misfire cylinder 1 counts present
        XCTAssertEqual(r.failedMode06.map(\.monitor), ["Catalyst Monitor Bank 1"])
        XCTAssertEqual(r.mode06.first { $0.mid == 0xA2 && $0.tid == 0x0C }?.value, 44)
        XCTAssertEqual(r.inUsePerformance.first?.ignitionCycles, 980)
        XCTAssertEqual(r.inUsePerformance.first?.counters.first?.monitor, "Catalyst B1")
        // JSON round trip
        let data = try r.jsonData()
        let back = try ScanReport.decoder().decode(ScanReport.self, from: data)
        XCTAssertEqual(back.dtcs, r.dtcs)
        XCTAssertEqual(back.vin, r.vin)
        XCTAssertEqual(back.vehicle.symptoms, "Rough idle when cold")
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"schema\" : \"redline.obd.report.v1\""))
    }

    func testClaudeAppMessage() async throws {
        var r = try await runFullScan(.can11)
        r.adapterLog = ["› ATZ", "‹ ELM327 v1.5"]
        var prefs = AIPreferences()
        prefs.location = "Córdoba, Argentina"
        prefs.currency = "ARS"
        let msg = try AIPrompt.claudeAppMessage(report: r, prefs: prefs)
        // instructions + owner context + every code + the full report, without the adapter log
        XCTAssertTrue(msg.hasPrefix("Instructions:\n"))
        XCTAssertTrue(msg.contains("## DIY or shop?"))
        XCTAssertTrue(msg.contains("Location: Córdoba, Argentina"))
        XCTAssertTrue(msg.contains("Currency for estimates: ARS"))
        for code in ["P0171", "P0301", "P0420"] { XCTAssertTrue(msg.contains(code), code) }
        XCTAssertTrue(msg.contains("1HGCM82633A004352"))
        XCTAssertTrue(msg.contains("Rough idle when cold"))
        XCTAssertFalse(msg.contains("ATZ"))
        // embedded JSON is valid and complete
        let json = try r.compactJSON()
        XCTAssertFalse(json.contains("\n"))
        let back = try ScanReport.decoder().decode(ScanReport.self, from: Data(json.utf8))
        XCTAssertEqual(back.dtcs, r.dtcs)
        XCTAssertEqual(back.liveData.count, r.liveData.count)
        XCTAssertNil(back.adapterLog)
        let pretty = try r.jsonData(includeLog: false).count
        print("CLAUDE_MSG_SIZE chars=\(msg.count) compactJSON=\(json.utf8.count) prettyJSON=\(pretty)")
    }

    func testFullScanCAN29() async throws {
        let r = try await runFullScan(.can29)
        XCTAssertEqual(r.adapter.protocolNumber, 7)
        XCTAssertEqual(r.dtcs(.stored).map(\.code), ["P0171", "P0301"])
        XCTAssertEqual(r.vin?.vin, "1HGCM82633A004352")
        XCTAssertEqual(r.ecus.map(\.address), ["10", "18"])
    }

    func testFullScanLegacyISO9141() async throws {
        let r = try await runFullScan(.iso9141)
        XCTAssertEqual(r.adapter.protocolNumber, 3)
        XCTAssertFalse(r.adapter.multiPIDRequests)
        XCTAssertEqual(r.dtcs(.stored).map(\.code), ["P0171", "P0301"])
        XCTAssertEqual(r.dtcs(.pending).map(\.code), ["P0420"])
        XCTAssertEqual(r.dtcs(.permanent), [])
        XCTAssertEqual(r.vin?.vin, "1HGCM82633A004352")
        XCTAssertTrue(r.mode06.isEmpty)
        XCTAssertGreaterThan(r.liveData.count, 25)
    }

    func testMultiPIDFallback() async throws {
        let (s, _, _) = makeSession(.can11, multiPID: false)
        _ = try await s.initialize()
        let r = await s.readPIDs([0x04, 0x05, 0x0C, 0x0D, 0x10, 0x11])
        XCTAssertEqual(Set(r.filter { $0.ecu == "7E8" }.map(\.pid)), [0x04, 0x05, 0x0C, 0x0D, 0x10, 0x11])
        let mp = await s.multiPID
        XCTAssertFalse(mp)
    }

    func testBatchingUsesOneRequestFor6PIDs() async throws {
        let (s, _, elm) = makeSession(.can11)
        _ = try await s.initialize()
        let counter = Counter()
        elm.logHandler = { e in if e.direction == .tx { counter.inc() } }
        let r = await s.readPIDs([0x04, 0x05, 0x0C, 0x0D, 0x10, 0x11])
        XCTAssertEqual(Set(r.filter { $0.ecu == "7E8" }.map(\.pid)), [0x04, 0x05, 0x0C, 0x0D, 0x10, 0x11])
        XCTAssertEqual(counter.value, 1)
    }

    func testClearCodes() async throws {
        let (s, _, _) = makeSession(.can11)
        _ = try await s.initialize()
        try await s.clearDTCs()
        let stored = try await s.readDTCs(.stored)
        XCTAssertEqual(stored, [])
        let mon = await s.monitorStatus()
        XCTAssertEqual(mon?.milOn, false)
    }

    func testVehicleOff() async throws {
        let sim = SimulatedAdapter(bus: .can11)
        sim.vehicleOff = true
        let s = OBDSession(elm: ELM327(transport: sim), adapterName: "Sim")
        do {
            _ = try await s.initialize()
            XCTFail("expected failure")
        } catch let e as OBDSessionError {
            guard case .vehicleNotResponding = e else { return XCTFail("\(e)") }
        }
    }

    func testDeadAdapterTimesOut() async {
        let t = DeadTransport()
        let elm = ELM327(transport: t)
        let started = Date()
        do {
            _ = try await elm.send("ATI", timeout: 0.3)
            XCTFail("should time out")
        } catch let e as ELMError {
            XCTAssertEqual(e, .timeout("ATI"))
        } catch { XCTFail("\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        // A late prompt after the timeout must not break the next command.
        t.receiveHandler?(Data("ELM327\r\r>".utf8))
        let task = Task { try await elm.send("ATE0", timeout: 2) }
        try? await Task.sleep(nanoseconds: 600_000_000)
        t.receiveHandler?(Data("OK\r\r>".utf8))
        let r = try? await task.value
        XCTAssertEqual(r?.contains("OK"), true)
        let notELM = OBDSession(elm: ELM327(transport: DeadTransport()), adapterName: "x")
        do { _ = try await notELM.initialize(); XCTFail() } catch {
            XCTAssertTrue(error is OBDSessionError)
        }
    }

    func testCancellation() async {
        let elm = ELM327(transport: DeadTransport())
        let task = Task { try await elm.send("0100", timeout: 30) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        let r = await task.result
        if case .success = r { XCTFail("expected cancellation") }
    }

    func testConcurrentCommandsAreSerialized() async throws {
        let (s, _, elm) = makeSession(.can11)
        _ = try await s.initialize()
        async let a = elm.send("ATRV")
        async let b = elm.send("ATI")
        async let c = elm.send("0105")
        let (ra, rb, rc) = try await (a, b, c)
        XCTAssertTrue(ra.contains("14.2V"))
        XCTAssertTrue(rb.contains("ELM327"))
        XCTAssertTrue(rc.contains("7E8"))
    }
}

final class Counter: @unchecked Sendable {
    private let l = NSLock()
    private var v = 0
    func inc() { l.lock(); v += 1; l.unlock() }
    var value: Int { l.lock(); defer { l.unlock() }; return v }
}
