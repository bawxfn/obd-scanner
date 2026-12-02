import SwiftUI

struct DashboardView: View {
    @EnvironmentObject var obd: OBDManager
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var store: ReportStore
    @Binding var tab: AppTab
    @State private var showConnect = false
    @State private var openReport: ScanReport?
    @State private var aiReport: ScanReport?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    header
                    if obd.state.isConnected {
                        connectedContent
                    } else {
                        connectCard
                    }
                    if let last = store.reports.first {
                        lastReportCard(last)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .screenBackground()
            .navigationBarHidden(true)
            .sheet(isPresented: $showConnect) { ConnectView() }
            .navigationDestination(item: $openReport) { r in ReportDetailView(reportID: r.id) }
            .sheet(item: $aiReport) { r in NavigationStack { AIChatView(reportID: r.id) } }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("REDLINE")
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .tracking(3)
                    .foregroundStyle(Theme.gradient)
                Text(settings.vehicle.displayName)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Spacer()
            Button { showConnect = true } label: { connectionPill }
        }
        .padding(.top, 12)
    }

    private var connectionPill: some View {
        switch obd.state {
        case .ready:
            return StatusPill(text: obd.isDemo ? "Demo" : (obd.adapter?.name ?? "Connected"), color: Theme.good, systemImage: "dot.radiowaves.left.and.right")
        case .connecting, .initializing:
            return StatusPill(text: "Connecting…", color: Theme.warn, systemImage: "antenna.radiowaves.left.and.right")
        case .failed:
            return StatusPill(text: "Error", color: Theme.bad, systemImage: "exclamationmark.circle")
        case .idle:
            return StatusPill(text: "Connect", color: Theme.accent2, systemImage: "bolt.horizontal.circle")
        }
    }

    // MARK: Not connected

    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Theme.accent.opacity(0.15)).frame(width: 54, height: 54)
                    Image(systemName: "car.side.front.open")
                        .font(.title2)
                        .foregroundStyle(Theme.gradient)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(obd.state.isWorking ? "Connecting…" : "Connect your scanner").font(.title3.weight(.bold))
                    Text(stateDetail).font(.subheadline).foregroundStyle(Theme.secondaryText)
                }
            }
            if obd.state.isWorking {
                ProgressView().tint(Theme.accent2).frame(maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 8) {
                Label("Plug the scanner into the OBD-II port (under the dash, driver side).", systemImage: "1.circle.fill")
                Label("Turn the ignition ON — engine running gives the best live data.", systemImage: "2.circle.fill")
                Label("Close RepairSolutions2 or any other OBD app first.", systemImage: "3.circle.fill")
                Label("Pick the adapter. Innova / Hyper Tough units usually show up as “Dongle…”.", systemImage: "4.circle.fill")
            }
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.85))
            .symbolRenderingMode(.hierarchical)

            Button { showConnect = true } label: { Label("Find Adapter", systemImage: "antenna.radiowaves.left.and.right") }
                .buttonStyle(PrimaryButtonStyle())
            Button { Task { await obd.connectDemo() } } label: { Label("Try the Demo Car", systemImage: "play.circle") }
                .buttonStyle(SecondaryButtonStyle())
        }
        .card(padding: 18)
    }

    private var stateDetail: String {
        switch obd.state {
        case .idle: return obd.bluetoothMessage ?? "Bluetooth LE ELM327 adapters (HT500, Innova, Veepeak, Vgate…)"
        case .connecting(let n): return "Connecting to \(n)…"
        case .initializing(let s): return s
        case .failed(let e): return e
        case .ready: return ""
        }
    }

    // MARK: Connected

    @ViewBuilder private var connectedContent: some View {
        statusGrid
        scanCard
        if obd.liveRunning {
            quickGauges
        } else {
            Button {
                obd.startLive()
            } label: { Label("Start Live Gauges", systemImage: "speedometer") }
                .buttonStyle(SecondaryButtonStyle())
        }
    }

    private var statusGrid: some View {
        let stored = obd.dtcs.filter { $0.kind == .stored }.count
        let pending = obd.dtcs.filter { $0.kind == .pending }.count
        let mil = obd.monitor?.milOn ?? false
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            Button { tab = .codes } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "engine.combustion.fill")
                        .font(.title2)
                        .foregroundStyle(mil ? Theme.warn : Theme.good)
                    Text(mil ? "Check Engine ON" : "Check Engine OFF").font(.headline)
                    Text("\(stored) stored · \(pending) pending").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                .card()
            }
            .buttonStyle(.plain)

            readinessCard

            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "minus.plus.batteryblock.fill")
                    .font(.title2)
                    .foregroundStyle(batteryColor)
                Text(obd.adapter?.batteryVoltage.map { String(format: "%.1f V", $0) } ?? "— V").font(.headline).monospacedDigit()
                Text(batteryText).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .card()

            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.title2)
                    .foregroundStyle(Theme.info)
                Text(shortProtocol).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                Text("\(obd.supportedPIDs.count) sensors supported").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .card()
        }
    }

    private var readinessCard: some View {
        let supported = obd.monitor?.supported.count ?? 0
        let incomplete = obd.monitor?.incomplete.count ?? 0
        let done = supported - incomplete
        return Button { tab = .codes } label: {
            HStack(spacing: 12) {
                ZStack {
                    RingGauge(fraction: supported == 0 ? 0 : Double(done) / Double(supported),
                              color: incomplete == 0 ? Theme.good : Theme.warn, lineWidth: 6)
                    Text("\(done)/\(supported)").font(.caption.weight(.bold)).monospacedDigit()
                }
                .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Readiness").font(.headline)
                    Text(incomplete == 0 ? "All monitors ready" : "\(incomplete) incomplete")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            .card()
        }
        .buttonStyle(.plain)
    }

    private var batteryColor: Color {
        guard let v = obd.adapter?.batteryVoltage else { return Theme.secondaryText }
        if v < 12.0 { return Theme.bad }
        if v < 12.4 { return Theme.warn }
        return Theme.good
    }

    private var batteryText: String {
        guard let v = obd.adapter?.batteryVoltage else { return "Battery" }
        if v >= 13.2 { return "Charging (engine running)" }
        if v >= 12.4 { return "Battery OK (engine off)" }
        if v >= 12.0 { return "Battery low" }
        return "Battery very low"
    }

    private var shortProtocol: String {
        guard let n = obd.adapter?.protocolName else { return "—" }
        if n.contains("CAN") { return n.contains("29") ? "CAN 29-bit" : "CAN 11-bit" }
        return n.components(separatedBy: " (").first ?? n
    }

    private var scanCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Full Diagnostic Scan").font(.title3.weight(.bold))
                    Text("Codes, freeze frame, monitors, every sensor, Mode 06 tests, VIN & ECU info")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Spacer()
            }
            if let p = obd.scanProgress {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: p.fraction).tint(Theme.accent2)
                    Text(p.step).font(.caption).foregroundStyle(Theme.secondaryText)
                }
            } else if obd.isBusy {
                HStack { ProgressView(); Text(obd.busyText).font(.caption) }
            }
            Button {
                Task {
                    if let r = await obd.runFullScan() {
                        store.save(r)
                        openReport = r
                    }
                }
            } label: {
                Label(obd.scanProgress == nil ? "Run Full Scan" : "Scanning…", systemImage: "waveform.badge.magnifyingglass")
            }
            .buttonStyle(PrimaryButtonStyle(enabled: !obd.isBusy))
            .disabled(obd.isBusy)
        }
        .card(padding: 18)
    }

    private var quickGauges: some View {
        let pids: [UInt8] = [0x0C, 0x0D, 0x05, 0x42].filter { obd.supportedPIDs.contains($0) }
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Live", systemImage: "waveform.path.ecg", trailing: String(format: "%.1f Hz", obd.refreshHz))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(pids, id: \.self) { pid in
                    GaugeTile(pid: pid, reading: obd.live[pid], points: obd.history[pid] ?? [], units: settings.units)
                }
            }
        }
    }

    // MARK: Last report

    private func lastReportCard(_ r: ScanReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Latest Report", systemImage: "doc.text", trailing: r.createdAt.formatted(.relative(presentation: .named)))
            Button { openReport = r } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(r.title).font(.headline)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Theme.secondaryText)
                    }
                    HStack(spacing: 8) {
                        StatusPill(text: "\(r.dtcs(.stored).count) stored", color: r.dtcs(.stored).isEmpty ? Theme.good : Theme.warn)
                        StatusPill(text: "\(r.dtcs(.pending).count) pending", color: Theme.info)
                        if !r.failedMode06.isEmpty {
                            StatusPill(text: "\(r.failedMode06.count) failed tests", color: Theme.bad)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            Button { aiReport = r } label: { Label("Analyze with AI", systemImage: "sparkles") }
                .buttonStyle(SecondaryButtonStyle())
        }
        .card(padding: 18)
    }
}
