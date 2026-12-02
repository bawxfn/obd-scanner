import SwiftUI

struct CodesView: View {
    @EnvironmentObject var obd: OBDManager
    @EnvironmentObject var settings: SettingsStore
    @State private var confirmClear = false
    @State private var clearResult: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !obd.state.isConnected {
                        EmptyStateView(systemImage: "exclamationmark.triangle", title: "Not connected",
                                       message: "Connect to read trouble codes. Saved reports are in the Reports tab.")
                            .card()
                    } else {
                        milBanner
                        ForEach(DTCKind.allCases, id: \.self) { kind in
                            dtcSection(kind)
                        }
                        ForEach(obd.freezeFrames) { ff in
                            FreezeFrameCard(frame: ff, units: settings.units)
                        }
                        if let m = obd.monitor { MonitorsCard(status: m, title: "Readiness Monitors (since codes cleared)") }
                        clearCard
                    }
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("Trouble Codes")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await obd.refreshStatus() } } label: {
                        if obd.isBusy { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(!obd.state.isConnected || obd.isBusy)
                }
            }
            .refreshable { await obd.refreshStatus() }
            .navigationDestination(for: DTCEntry.self) { DTCDetailView(entry: $0) }
            .confirmationDialog("Clear all trouble codes?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear Codes", role: .destructive) {
                    Task {
                        let ok = await obd.clearCodes()
                        clearResult = ok ? "Codes cleared. Readiness monitors were reset — drive normally for a few days so they complete." : (obd.lastError ?? "Clear failed.")
                    }
                }
            } message: {
                Text("This turns off the check-engine light, erases freeze-frame data and resets all readiness monitors (your car will fail an emissions test until they complete). Run a Full Scan first so you keep a record. Engine OFF, ignition ON is best.")
            }
            .alert("Clear codes", isPresented: Binding(get: { clearResult != nil }, set: { if !$0 { clearResult = nil } })) {
                Button("OK") { clearResult = nil }
            } message: { Text(clearResult ?? "") }
        }
    }

    private var milBanner: some View {
        let mil = obd.monitor?.milOn ?? false
        return HStack(spacing: 14) {
            Image(systemName: "engine.combustion.fill")
                .font(.system(size: 30))
                .foregroundStyle(mil ? Theme.warn : Theme.good)
                .symbolEffect(.pulse, isActive: mil)
            VStack(alignment: .leading, spacing: 3) {
                Text(mil ? "Check Engine Light is ON" : "Check Engine Light is OFF").font(.headline)
                Text("ECU reports \(obd.monitor?.dtcCount ?? 0) confirmed code(s)").font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer()
        }
        .card()
    }

    private func dtcSection(_ kind: DTCKind) -> some View {
        let list = obd.dtcs.filter { $0.kind == kind }
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "\(kind.rawValue) Codes", systemImage: icon(kind), trailing: "\(list.count)")
            if list.isEmpty {
                Text(emptyText(kind)).font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            ForEach(list) { e in
                NavigationLink(value: e) { DTCRow(entry: e) }.buttonStyle(.plain)
            }
        }
        .card()
    }

    private func icon(_ k: DTCKind) -> String {
        switch k {
        case .stored: return "exclamationmark.octagon"
        case .pending: return "clock.badge.exclamationmark"
        case .permanent: return "lock.circle"
        }
    }

    private func emptyText(_ k: DTCKind) -> String {
        switch k {
        case .stored: return "No confirmed codes."
        case .pending: return "No pending codes (faults seen once but not yet confirmed)."
        case .permanent: return "No permanent codes (or not supported by this vehicle)."
        }
    }

    private var clearCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Clear Codes", systemImage: "eraser")
            Text("Only clear after a repair. Clearing doesn't fix anything — the light comes back if the fault is still there.")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            Button(role: .destructive) { confirmClear = true } label: { Label("Clear Codes & Reset Monitors", systemImage: "trash") }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(obd.isBusy)
        }
        .card()
    }
}

struct DTCRow: View {
    let entry: DTCEntry

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(entry.code)
                .font(.system(.headline, design: .monospaced))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.color(entry.info.severity).opacity(0.18)))
                .foregroundStyle(Theme.color(entry.info.severity))
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.info.description).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    SeverityBadge(severity: entry.info.severity)
                    Text("ECU \(entry.ecu) · \(entry.info.system)").font(.caption2).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .contentShape(Rectangle())
    }
}

struct DTCDetailView: View {
    @EnvironmentObject var obd: OBDManager
    @EnvironmentObject var settings: SettingsStore
    let entry: DTCEntry

    private var searchURL: URL? {
        let q = "\(entry.code) \(settings.vehicle.displayName == "My Vehicle" ? "" : settings.vehicle.displayName)"
        return URL(string: "https://www.google.com/search?q=" + (q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? entry.code))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(entry.code).font(.system(size: 40, weight: .heavy, design: .monospaced))
                            .foregroundStyle(Theme.color(entry.info.severity))
                        Spacer()
                        SeverityBadge(severity: entry.info.severity)
                    }
                    Text(entry.info.description).font(.title3.weight(.semibold))
                    if entry.info.manufacturerSpecific {
                        Label("Manufacturer-specific code: the exact meaning depends on your make. Use the AI analysis or a make-specific lookup.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(Theme.warn)
                    }
                }
                .card()

                VStack(alignment: .leading, spacing: 10) {
                    KeyValueRow(key: "Status", value: entry.kind.rawValue)
                    KeyValueRow(key: "System", value: entry.info.system)
                    KeyValueRow(key: "Reported by ECU", value: "\(entry.ecu) — \(ECUInfo.guessRole(entry.ecu))")
                    KeyValueRow(key: "Definition", value: entry.info.isGenericDefinition ? "Generic SAE J2012" : "Not in offline database")
                }
                .card()

                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(title: "What the status means", systemImage: "questionmark.circle")
                    Text(kindExplanation).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                }
                .card()

                if let ff = obd.freezeFrames.first(where: { $0.triggerDTC == entry.code }) {
                    FreezeFrameCard(frame: ff, units: settings.units)
                }

                if let url = searchURL {
                    Link(destination: url) { Label("Search the web for this code", systemImage: "safari") }
                        .buttonStyle(SecondaryButtonStyle())
                }
                Text("For repair steps and cost estimates, run a Full Scan and tap “Send to Claude” on the report — Claude gets every sensor reading, not just the code.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle(entry.code)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var kindExplanation: String {
        switch entry.kind {
        case .stored: return "Confirmed: the fault was detected on consecutive drive cycles and the ECU turned on (or requested) the check-engine light."
        case .pending: return "Pending: the fault was seen once. If it happens again on the next drive cycle it becomes a confirmed code. Pending codes are an early warning."
        case .permanent: return "Permanent: can't be erased with a scan tool. It clears itself after the repair, once the related monitor runs and passes."
        }
    }
}

struct FreezeFrameCard: View {
    let frame: FreezeFrame
    let units: UnitSystem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Freeze Frame", systemImage: "camera.metering.center.weighted", trailing: frame.triggerDTC.map { "Trigger: \($0)" })
            Text("Snapshot of sensor values at the moment the code was set (ECU \(frame.ecu)).")
                .font(.caption).foregroundStyle(Theme.secondaryText)
            ForEach(frame.readings) { r in
                ReadingRow(reading: r, units: units)
            }
            if frame.readings.isEmpty {
                Text("The ECU didn't return freeze-frame values.").font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .card()
    }
}

struct ReadingRow: View {
    let reading: PIDReading
    let units: UnitSystem

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(reading.name).font(.subheadline).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
            Spacer(minLength: 10)
            VStack(alignment: .trailing, spacing: 2) {
                ForEach(Array(reading.values.enumerated()), id: \.offset) { _, v in
                    let d = Units.display(v, system: units)
                    Text((v.label.isEmpty ? "" : "\(v.label): ") + d.0 + (d.1.isEmpty ? "" : " \(d.1)"))
                        .font(.subheadline.monospacedDigit())
                        .multilineTextAlignment(.trailing)
                }
            }
        }
    }
}

struct MonitorsCard: View {
    let status: MonitorStatus
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: title, systemImage: "checklist", trailing: status.ignition == .compression ? "Diesel" : "Gasoline")
            ForEach(status.monitors.filter(\.available)) { m in
                HStack {
                    Image(systemName: m.complete ? "checkmark.circle.fill" : "hourglass.circle.fill")
                        .foregroundStyle(m.complete ? Theme.good : Theme.warn)
                    Text(m.name)
                    if m.continuous { Text("continuous").font(.caption2).foregroundStyle(Theme.secondaryText) }
                    Spacer()
                    Text(m.complete ? "Ready" : "Not ready").font(.caption.weight(.semibold))
                        .foregroundStyle(m.complete ? Theme.good : Theme.warn)
                }
                .font(.subheadline)
            }
            let unsupported = status.monitors.filter { !$0.available }.map(\.name)
            if !unsupported.isEmpty {
                Text("Not used on this vehicle: " + unsupported.joined(separator: ", ")).font(.caption2).foregroundStyle(Theme.secondaryText)
            }
            Label(status.readyForInspection ? "Likely to pass an emissions readiness check" : "Not ready for an emissions test yet",
                  systemImage: status.readyForInspection ? "checkmark.seal" : "xmark.seal")
                .font(.caption).foregroundStyle(status.readyForInspection ? Theme.good : Theme.warn)
        }
        .card()
    }
}
