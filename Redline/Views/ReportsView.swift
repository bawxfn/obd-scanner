import SwiftUI
import UIKit

struct ReportsView: View {
    @EnvironmentObject var store: ReportStore

    var body: some View {
        NavigationStack {
            Group {
                if store.reports.isEmpty {
                    ScrollView {
                        EmptyStateView(systemImage: "doc.text.magnifyingglass", title: "No reports yet",
                                       message: "Run a Full Scan from the Home tab. Every scan is saved here and can be exported as JSON or analyzed by AI.")
                            .card()
                            .padding(16)
                    }
                } else {
                    List {
                        ForEach(store.reports) { r in
                            NavigationLink(value: r.id) { ReportRow(report: r) }
                                .listRowBackground(Theme.card)
                        }
                        .onDelete { idx in
                            let doomed = idx.map { store.reports[$0] }
                            for r in doomed { store.delete(r) }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .screenBackground()
            .navigationTitle("Reports")
            .navigationDestination(for: UUID.self) { ReportDetailView(reportID: $0) }
        }
    }
}

struct ReportRow: View {
    let report: ScanReport

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(report.title).font(.headline)
                Spacer()
                Text(report.createdAt.shortStamp).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            HStack(spacing: 6) {
                let stored = report.dtcs(.stored)
                if stored.isEmpty {
                    StatusPill(text: "No codes", color: Theme.good)
                } else {
                    ForEach(stored.prefix(3)) { d in StatusPill(text: d.code, color: Theme.color(d.info.severity)) }
                    if stored.count > 3 { Text("+\(stored.count - 3)").font(.caption).foregroundStyle(Theme.secondaryText) }
                }
                if !report.dtcs(.pending).isEmpty { StatusPill(text: "\(report.dtcs(.pending).count) pending", color: Theme.info) }
            }
            if report.notes.contains(where: { $0.hasPrefix("DEMO") }) {
                Text("Demo data").font(.caption2).foregroundStyle(Theme.warn)
            }
        }
        .padding(.vertical, 4)
    }
}

struct ReportDetailView: View {
    @EnvironmentObject var store: ReportStore
    @EnvironmentObject var settings: SettingsStore
    let reportID: UUID

    @State private var share: ShareItem?
    @State private var showAI = false
    @State private var toast: String?
    @State private var editingNotes = false

    private var report: ScanReport? { store.report(id: reportID) }

    var body: some View {
        Group {
            if let r = report {
                content(r)
            } else {
                EmptyStateView(systemImage: "questionmark.folder", title: "Report not found", message: "It may have been deleted.")
            }
        }
        .screenBackground()
        .navigationTitle("Scan Report")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { exportJSON() } label: { Label("Share JSON file", systemImage: "square.and.arrow.up") }
                    Button { copyJSON() } label: { Label("Copy JSON", systemImage: "doc.on.doc") }
                    Button { copyPrompt() } label: { Label("Copy prompt for Claude chat", systemImage: "text.bubble") }
                } label: { Image(systemName: "square.and.arrow.up") }
            }
        }
        .sheet(item: $share) { item in ShareSheet(items: item.items).ignoresSafeArea() }
        .sheet(isPresented: $showAI) { NavigationStack { AIChatView(reportID: reportID) } }
        .sheet(isPresented: $editingNotes) { if let r = report { EditSymptomsView(report: r) } }
        .overlay(alignment: .bottom) {
            if let t = toast {
                Text(t).font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: toast)
    }

    private func content(_ r: ScanReport) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                summaryCard(r)
                actionsCard(r)
                symptomsCard(r)
                ForEach(DTCKind.allCases, id: \.self) { k in
                    let list = r.dtcs(k)
                    if !list.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionTitle(title: "\(k.rawValue) Codes", systemImage: "exclamationmark.triangle", trailing: "\(list.count)")
                            ForEach(list) { DTCRow(entry: $0) }
                        }
                        .card()
                    }
                }
                ForEach(r.freezeFrames) { FreezeFrameCard(frame: $0, units: settings.units) }
                if let m = r.monitorStatus { MonitorsCard(status: m, title: "Readiness (since codes cleared)") }
                if let m = r.monitorsThisDriveCycle { MonitorsCard(status: m, title: "Readiness (this drive cycle)") }
                if !r.mode06.isEmpty { mode06Card(r) }
                if !r.liveData.isEmpty { snapshotCard(r) }
                vehicleCard(r)
                if !r.inUsePerformance.isEmpty { iuprCard(r) }
                if !r.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionTitle(title: "Notes", systemImage: "note.text")
                        ForEach(r.notes, id: \.self) { Text("• " + $0).font(.caption).foregroundStyle(Theme.secondaryText) }
                    }
                    .card()
                }
            }
            .padding(16)
        }
    }

    private func summaryCard(_ r: ScanReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(r.title).font(.title2.weight(.bold))
            Text(r.createdAt.shortStamp + String(format: " · scan took %.0f s", r.durationSeconds))
                .font(.caption).foregroundStyle(Theme.secondaryText)
            HStack(spacing: 10) {
                stat("\(r.dtcs(.stored).count)", "Stored", r.dtcs(.stored).isEmpty ? Theme.good : Theme.warn)
                stat("\(r.dtcs(.pending).count)", "Pending", Theme.info)
                stat("\(r.failedMode06.count)", "Failed tests", r.failedMode06.isEmpty ? Theme.good : Theme.bad)
                stat("\(r.liveData.count)", "Sensors", Theme.accent2)
            }
        }
        .card()
    }

    private func stat(_ v: String, _ label: String, _ c: Color) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.title2.weight(.bold)).monospacedDigit().foregroundStyle(c)
            Text(label).font(.caption2).foregroundStyle(Theme.secondaryText).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private func actionsCard(_ r: ScanReport) -> some View {
        VStack(spacing: 10) {
            Button { showAI = true } label: { Label("Analyze with AI — repairs, costs, DIY vs shop", systemImage: "sparkles") }
                .buttonStyle(PrimaryButtonStyle())
            HStack(spacing: 10) {
                Button { exportJSON() } label: { Label("Export JSON", systemImage: "square.and.arrow.up") }
                    .buttonStyle(SecondaryButtonStyle())
                Button { copyPrompt() } label: { Label("Copy for Claude", systemImage: "doc.on.clipboard") }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func symptomsCard(_ r: ScanReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Symptoms & notes", systemImage: "text.bubble")
            if r.vehicle.symptoms.isEmpty && r.vehicle.notes.isEmpty {
                Text("Describe what you notice (noises, smells, when it happens). This makes the AI diagnosis much more accurate.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            } else {
                if !r.vehicle.symptoms.isEmpty { Text(r.vehicle.symptoms).font(.subheadline) }
                if !r.vehicle.notes.isEmpty { Text(r.vehicle.notes).font(.caption).foregroundStyle(Theme.secondaryText) }
            }
            Button { editingNotes = true } label: { Label("Edit vehicle & symptoms", systemImage: "pencil") }
                .font(.subheadline)
        }
        .card()
    }

    private func mode06Card(_ r: ScanReport) -> some View {
        let sorted = r.mode06.sorted { a, b in a.passed == b.passed ? a.mid < b.mid : !a.passed }
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "On-board Tests (Mode 06)", systemImage: "testtube.2", trailing: "\(r.failedMode06.count) failed")
            ForEach(sorted) { t in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: t.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(t.passed ? Theme.good : Theme.bad)
                        Text(t.monitor).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(t.midHex)/\(t.tidHex)").font(.caption2.monospaced()).foregroundStyle(Theme.secondaryText)
                    }
                    Text(t.test).font(.caption).foregroundStyle(Theme.secondaryText)
                    Text("Value \(fmt(t.value)) \(t.unit)  ·  limits \(fmt(t.min)) – \(fmt(t.max))")
                        .font(.caption.monospacedDigit())
                }
                Divider().opacity(0.4)
            }
        }
        .card()
    }

    private func fmt(_ v: Double) -> String {
        v == v.rounded() && abs(v) < 1e7 ? String(format: "%.0f", v) : String(format: "%.3f", v)
    }

    private func snapshotCard(_ r: ScanReport) -> some View {
        let groups = Dictionary(grouping: r.liveData, by: \.category)
        let order = PIDCategory.allCases.map(\.rawValue).filter { groups[$0] != nil }
        return VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Sensor Snapshot", systemImage: "gauge.with.dots.needle.50percent", trailing: "\(r.liveData.count)")
            ForEach(order, id: \.self) { cat in
                Text(cat.uppercased()).font(.caption.weight(.heavy)).foregroundStyle(Theme.accent2).padding(.top, 4)
                ForEach(groups[cat] ?? []) { ReadingRow(reading: $0, units: settings.units) }
            }
        }
        .card()
    }

    private func vehicleCard(_ r: ScanReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Vehicle & Adapter", systemImage: "car")
            if let v = r.vin {
                KeyValueRow(key: "VIN", value: v.vin, mono: true)
                if let m = v.manufacturer { KeyValueRow(key: "Manufacturer", value: m) }
                if !v.modelYears.isEmpty { KeyValueRow(key: "Model year", value: v.modelYears.map(String.init).joined(separator: " or ")) }
                if let ok = v.checkDigitValid, v.region == "North America" { KeyValueRow(key: "Check digit", value: ok ? "Valid" : "Mismatch") }
            }
            ForEach(r.ecus) { e in
                Divider().opacity(0.4)
                KeyValueRow(key: "ECU \(e.address)", value: e.name ?? e.role)
                if !e.calibrationIDs.isEmpty { KeyValueRow(key: "Calibration", value: e.calibrationIDs.joined(separator: ", "), mono: true) }
                if !e.cvns.isEmpty { KeyValueRow(key: "CVN", value: e.cvns.joined(separator: ", "), mono: true) }
            }
            Divider().opacity(0.4)
            KeyValueRow(key: "Adapter", value: r.adapter.name)
            if let v = r.adapter.elmVersion { KeyValueRow(key: "Firmware", value: v) }
            KeyValueRow(key: "Protocol", value: r.adapter.protocolName)
            if let b = r.adapter.batteryVoltage { KeyValueRow(key: "Battery", value: String(format: "%.1f V", b)) }
        }
        .card()
    }

    private func iuprCard(_ r: ScanReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Monitor Run Counts (IUPR)", systemImage: "chart.bar")
            ForEach(r.inUsePerformance) { p in
                KeyValueRow(key: "Ignition cycles", value: "\(p.ignitionCycles)")
                KeyValueRow(key: "OBD drive cycles", value: "\(p.obdConditionsCount)")
                ForEach(p.counters, id: \.monitor) { c in
                    KeyValueRow(key: c.monitor, value: "\(c.completions) / \(c.conditionsMet)" + (c.ratio.map { String(format: "  (%.2f)", $0) } ?? ""))
                }
            }
        }
        .card()
    }

    // MARK: Export

    private func exportJSON() {
        guard let r = report else { return }
        do {
            let url = try store.exportFile(r, includeLog: settings.includeAdapterLog)
            share = ShareItem(items: [url])
        } catch {
            flash("Export failed: \(error.localizedDescription)")
        }
    }

    private func copyJSON() {
        guard let r = report, let d = try? r.jsonData(includeLog: settings.includeAdapterLog) else { return }
        UIPasteboard.general.string = String(decoding: d, as: UTF8.self)
        flash("JSON copied")
    }

    private func copyPrompt() {
        guard let r = report, let d = try? r.jsonData(includeLog: false) else { return }
        UIPasteboard.general.string = AIPrompt.clipboardPrompt(reportJSON: String(decoding: d, as: UTF8.self), prefs: settings.aiPrefs)
        flash("Prompt + report copied — paste into Claude")
    }

    private func flash(_ s: String) {
        toast = s
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toast == s { toast = nil }
        }
    }
}

struct EditSymptomsView: View {
    @EnvironmentObject var store: ReportStore
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State var report: ScanReport

    var body: some View {
        NavigationStack {
            Form {
                Section("Vehicle") {
                    TextField("Year", text: $report.vehicle.year).keyboardType(.numberPad)
                    TextField("Make", text: $report.vehicle.make)
                    TextField("Model", text: $report.vehicle.model)
                    TextField("Engine (e.g. 2.4L I4)", text: $report.vehicle.engine)
                    TextField("Transmission", text: $report.vehicle.transmission)
                    TextField("Odometer (with unit)", text: $report.vehicle.odometer)
                }
                Section {
                    TextField("e.g. rough idle when cold, smells like fuel, started after filling up…", text: $report.vehicle.symptoms, axis: .vertical)
                        .lineLimit(4...10)
                } header: { Text("Symptoms") } footer: { Text("When does it happen? Cold/warm, idle/highway, noises, smells, recent repairs.") }
                Section("Other notes") {
                    TextField("Recent repairs, maintenance, modifications…", text: $report.vehicle.notes, axis: .vertical)
                        .lineLimit(3...8)
                }
                Section {
                    Button("Also save as my default vehicle profile") {
                        settings.vehicle = report.vehicle
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationTitle("Vehicle & Symptoms")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.save(report)
                        dismiss()
                    }
                }
            }
        }
    }
}
