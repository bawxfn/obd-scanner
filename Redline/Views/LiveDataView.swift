import Charts
import SwiftUI

struct LiveDataView: View {
    @EnvironmentObject var obd: OBDManager
    @EnvironmentObject var settings: SettingsStore
    @State private var showPicker = false
    @State private var detailPID: UInt8?

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if !obd.state.isConnected {
                        EmptyStateView(systemImage: "waveform.path.ecg", title: "Not connected",
                                       message: "Connect an adapter (or the Demo Car) from the Home tab to see live sensor data.")
                            .card()
                    } else {
                        controlBar
                        if obd.isRecording, let rec = obd.activeRecording { recordingBanner(rec) }
                        if obd.effectiveLivePIDs.isEmpty {
                            EmptyStateView(systemImage: "slider.horizontal.3", title: "No sensors selected",
                                           message: "Tap the sensors button to choose what to watch.")
                                .card()
                        }
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(obd.effectiveLivePIDs, id: \.self) { pid in
                                Button { detailPID = pid } label: {
                                    GaugeTile(pid: pid, reading: obd.live[pid], points: obd.history[pid] ?? [], units: settings.units)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if !obd.recordings.isEmpty { recordingsCard }
                    }
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("Live Data")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showPicker = true } label: { Image(systemName: "slider.horizontal.3") }
                        .disabled(!obd.state.isConnected)
                }
            }
            .sheet(isPresented: $showPicker) { PIDPickerView() }
            .sheet(item: Binding(get: { detailPID.map { PIDBox(pid: $0) } }, set: { detailPID = $0?.pid })) { box in
                PIDDetailView(pid: box.pid)
                    .presentationDetents([.medium, .large])
            }
            .onAppear {
                if obd.state.isConnected && !obd.liveRunning && !obd.isBusy { obd.startLive() }
            }
            .onDisappear {
                // Keep polling only while recording; saves adapter bandwidth for other screens.
                if !obd.isRecording && obd.liveRunning { obd.stopLive() }
            }
        }
    }

    private var controlBar: some View {
        HStack(spacing: 10) {
            Button { obd.toggleLive() } label: {
                Label(obd.liveRunning ? "Pause" : "Start", systemImage: obd.liveRunning ? "pause.fill" : "play.fill")
            }
            .buttonStyle(PrimaryButtonStyle(enabled: !obd.isBusy))
            .disabled(obd.isBusy)

            Button {
                obd.isRecording ? obd.stopRecording() : obd.startRecording()
            } label: {
                Label(obd.isRecording ? "Stop" : "Record", systemImage: obd.isRecording ? "stop.fill" : "record.circle")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(obd.isBusy)

            VStack(spacing: 2) {
                Text(String(format: "%.1f", obd.refreshHz)).font(.headline.monospacedDigit())
                Text("Hz").font(.caption2).foregroundStyle(Theme.secondaryText)
            }
            .frame(width: 54)
        }
    }

    private func recordingBanner(_ rec: Recording) -> some View {
        HStack {
            Circle().fill(Theme.bad).frame(width: 10, height: 10)
            Text("REC").font(.caption.weight(.heavy)).foregroundStyle(Theme.bad)
            Text(String(format: "%02d:%02d · %d samples", Int(rec.duration) / 60, Int(rec.duration) % 60, rec.samples.count))
                .font(.caption.monospacedDigit())
            Spacer()
            Text("Attached to next scan").font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .card(padding: 12)
    }

    private var recordingsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Recordings this session", systemImage: "record.circle", trailing: "\(obd.recordings.count)")
            ForEach(obd.recordings) { r in
                HStack {
                    Text(r.startedAt.formatted(date: .omitted, time: .shortened))
                    Spacer()
                    Text(String(format: "%.0f s · %d samples · %d channels", r.duration, r.samples.count, r.channels.count))
                        .font(.caption.monospacedDigit()).foregroundStyle(Theme.secondaryText)
                }
            }
            Text("Recordings are included in the next Full Scan report and its JSON export, so the AI can see how sensors behave over time.")
                .font(.caption2).foregroundStyle(Theme.secondaryText)
            Button(role: .destructive) { obd.recordings.removeAll() } label: { Text("Discard recordings") }
                .font(.caption)
        }
        .card()
    }
}

struct PIDBox: Identifiable {
    let pid: UInt8
    var id: UInt8 { pid }
}

// MARK: - Sensor picker

struct PIDPickerView: View {
    @EnvironmentObject var obd: OBDManager
    @Environment(\.dismiss) private var dismiss

    private struct PIDGroup: Identifiable {
        let category: PIDCategory
        let defs: [PIDDefinition]
        var id: String { category.rawValue }
    }

    private var grouped: [PIDGroup] {
        let defs = obd.availableLivePIDs.compactMap { PIDRegistry.definition($0) }
        return PIDCategory.allCases.compactMap { cat in
            let list = defs.filter { $0.category == cat }
            return list.isEmpty ? nil : PIDGroup(category: cat, defs: list)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Fewer sensors = faster updates. On CAN vehicles Redline asks for up to 6 sensors per request.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                ForEach(grouped) { group in
                    Section(group.category.rawValue) {
                        ForEach(group.defs, id: \.pid) { d in
                            Button { toggle(d.pid) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(d.name).foregroundStyle(.white)
                                        Text("PID \(d.hex)\(d.unit.isEmpty ? "" : " · \(d.unit)")").font(.caption).foregroundStyle(Theme.secondaryText)
                                    }
                                    Spacer()
                                    Image(systemName: obd.livePIDs.contains(d.pid) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(obd.livePIDs.contains(d.pid) ? Theme.accent2 : Theme.secondaryText)
                                }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationTitle("Sensors (\(obd.effectiveLivePIDs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Menu("Presets") {
                        Button("Essentials") { obd.livePIDs = OBDManager.defaultLivePIDs }
                        Button("Fuel trims & O2") { obd.livePIDs = [0x0C, 0x06, 0x07, 0x08, 0x09, 0x14, 0x15, 0x18, 0x19, 0x10, 0x05, 0x44, 0x24, 0x34] }
                        Button("Temperatures") { obd.livePIDs = [0x05, 0x0F, 0x5C, 0x46, 0x3C, 0x3D, 0x67, 0x68] }
                        Button("Everything supported") { obd.livePIDs = obd.availableLivePIDs }
                        Button("Clear", role: .destructive) { obd.livePIDs = [] }
                    }
                }
            }
        }
    }

    private func toggle(_ pid: UInt8) {
        if let i = obd.livePIDs.firstIndex(of: pid) { obd.livePIDs.remove(at: i) } else { obd.livePIDs.append(pid) }
    }
}

// MARK: - Detail chart

struct PIDDetailView: View {
    @EnvironmentObject var obd: OBDManager
    @EnvironmentObject var settings: SettingsStore
    let pid: UInt8

    private var def: PIDDefinition? { PIDRegistry.definition(pid) }
    private var points: [ChartPoint] {
        let unit = def?.unit ?? ""
        return (obd.history[pid] ?? []).map { ChartPoint(t: $0.t, v: Units.convert($0.v, unit: unit, to: settings.units).0) }
    }
    private var unit: String { Units.convert(0, unit: def?.unit ?? "", to: settings.units).1 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let r = obd.live[pid] {
                        ForEach(Array(r.values.enumerated()), id: \.offset) { _, v in
                            let d = Units.display(v, system: settings.units)
                            HStack(alignment: .firstTextBaseline) {
                                Text(v.label.isEmpty ? "Value" : v.label).foregroundStyle(Theme.secondaryText)
                                Spacer()
                                Text(d.0).font(.system(size: v.label.isEmpty ? 40 : 20, weight: .bold, design: .rounded)).monospacedDigit()
                                Text(d.1).foregroundStyle(Theme.secondaryText)
                            }
                        }
                    }
                    if points.count > 1 {
                        Chart(points) { p in
                            AreaMark(x: .value("Time", p.t), y: .value(unit, p.v))
                                .foregroundStyle(LinearGradient(colors: [Theme.accent.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                                .interpolationMethod(.monotone)
                            LineMark(x: .value("Time", p.t), y: .value(unit, p.v))
                                .foregroundStyle(Theme.gradient)
                                .interpolationMethod(.monotone)
                        }
                        .chartYScale(domain: .automatic(includesZero: false))
                        .frame(height: 220)
                        .card()

                        let vals = points.map(\.v)
                        HStack {
                            stat("Min", vals.min() ?? 0)
                            stat("Avg", vals.reduce(0, +) / Double(vals.count))
                            stat("Max", vals.max() ?? 0)
                        }
                    } else {
                        Text("Start live data to build a chart.").foregroundStyle(Theme.secondaryText)
                    }
                    if let r = obd.live[pid] {
                        KeyValueRow(key: "PID", value: "01 \(r.pidHex)", mono: true)
                        KeyValueRow(key: "Raw bytes", value: r.raw, mono: true)
                        KeyValueRow(key: "ECU", value: r.ecu, mono: true)
                    }
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle(def?.name ?? "Sensor")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func stat(_ label: String, _ v: Double) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Theme.secondaryText)
            Text(Units.format(v, unit: unit)).font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .card(padding: 10)
    }
}
