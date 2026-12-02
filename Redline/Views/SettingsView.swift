import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var obd: OBDManager

    var body: some View {
        NavigationStack {
            Form {
                Section("Vehicle") {
                    NavigationLink { VehicleProfileView() } label: {
                        Label(settings.vehicle.displayName, systemImage: "car.fill")
                    }
                }
                Section("Claude") {
                    NavigationLink { AISettingsView() } label: {
                        HStack {
                            Label("Ask Claude", systemImage: "sparkles")
                            Spacer()
                            Text(settings.useInAppAI ? (settings.hasAPIKey ? "Claude app + API key" : "API key not set") : "Claude app")
                                .foregroundStyle(settings.useInAppAI && !settings.hasAPIKey ? Theme.warn : Theme.secondaryText)
                        }
                    }
                }
                Section("Display") {
                    Picker("Units", selection: $settings.units) {
                        ForEach(UnitSystem.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Keep screen on while connected", isOn: $settings.keepScreenOn)
                }
                Section {
                    Toggle("Auto-connect to last adapter", isOn: $settings.autoConnect)
                    NavigationLink { TerminalView() } label: { Label("Terminal (raw ELM327)", systemImage: "terminal") }
                        .disabled(!obd.hasSession)
                    NavigationLink { SelfTestView() } label: { Label("Adapter Self-Test", systemImage: "stethoscope") }
                        .disabled(!obd.hasSession)
                    if obd.state.isConnected || obd.hasSession {
                        Button("Disconnect", role: .destructive) { obd.disconnect() }
                    }
                    if obd.lastDeviceID != nil {
                        Button("Forget last adapter") { obd.lastDeviceID = nil }
                    }
                } header: {
                    Text("Adapter")
                } footer: {
                    if let a = obd.adapter {
                        Text("\(a.name) · \(a.elmVersion ?? "?") · \(a.protocolName) · multi-PID \(a.multiPIDRequests ? "on" : "off")")
                    }
                }
                Section {
                    Toggle("Include raw adapter log in exports", isOn: $settings.includeAdapterLog)
                } header: { Text("Export") } footer: {
                    Text("The raw log helps diagnose adapter or protocol problems. It is never sent to the in-app AI.")
                }
                Section("About") {
                    KeyValueRow(key: "Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                    KeyValueRow(key: "Offline code definitions", value: "\(DTCDatabase.count)")
                    KeyValueRow(key: "Decoded sensors (PIDs)", value: "\(PIDRegistry.all.count)")
                    Text("Redline reads standard OBD-II (SAE J1979) data through any ELM327-compatible Bluetooth LE adapter. Manufacturer-specific modules (ABS, SRS, BCM) need proprietary protocols and aren't covered. AI estimates are guidance, not a substitute for an inspection.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationTitle("Settings")
        }
    }
}

struct VehicleProfileView: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        Form {
            Section {
                TextField("Year", text: $settings.vehicle.year).keyboardType(.numberPad)
                TextField("Make", text: $settings.vehicle.make)
                TextField("Model", text: $settings.vehicle.model)
                TextField("Engine (e.g. 1.6L I4 turbo)", text: $settings.vehicle.engine)
                TextField("Transmission (e.g. 6-speed automatic)", text: $settings.vehicle.transmission)
                TextField("Odometer (e.g. 142,000 km)", text: $settings.vehicle.odometer)
            } footer: { Text("Added to every new scan. The VIN is read automatically, but these details help the AI.") }
            Section {
                TextField("Current symptoms", text: $settings.vehicle.symptoms, axis: .vertical).lineLimit(3...8)
                TextField("Recent repairs / maintenance", text: $settings.vehicle.notes, axis: .vertical).lineLimit(3...8)
            } header: { Text("Symptoms & history") } footer: {
                Text("Example: “Rough idle when cold, hesitation at 2,000 rpm, new spark plugs last month.”")
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Vehicle")
    }
}

struct AISettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var testing = false
    @State private var testResult: (Bool, String)?

    private let skills = ["Beginner — basic hand tools", "Intermediate — I do my own brakes and oil changes",
                          "Advanced — I can replace sensors, coils, and do diagnostics with a multimeter", "Professional mechanic"]

    var body: some View {
        Form {
            Section {
                Label("Scans are sent to the Claude app on your iPhone, so Claude answers using your own Claude account. Install the Claude app and sign in once. Redline never sees your account.", systemImage: "sparkles")
                    .font(.subheadline)
                Link(destination: ClaudeHandoff.newChatURL) {
                    Label("Open the Claude app", systemImage: "arrow.up.forward.app")
                }
            } header: { Text("How it works") }

            Section {
                TextField("City / country (e.g. Córdoba, Argentina)", text: $settings.aiPrefs.location)
                TextField("Currency (e.g. ARS, USD)", text: $settings.aiPrefs.currency)
                    .textInputAutocapitalization(.characters)
                TextField("Local shop labor rate (optional)", text: $settings.aiPrefs.shopLaborRate)
                Picker("DIY skill", selection: $settings.aiPrefs.skillLevel) {
                    ForEach(skills, id: \.self) { Text($0).tag($0) }
                }
            } header: { Text("For cost estimates") } footer: {
                Text("Included with every scan you send to Claude. Parts and labor prices vary a lot by country, so location and currency make the estimates realistic.")
            }

            Section {
                Toggle("In-app chat with an API key", isOn: $settings.useInAppAI)
            } header: { Text("Advanced (optional)") } footer: {
                Text("Off by default. Only for chatting inside Redline with a pay-as-you-go Anthropic API key, which is billed separately from your Claude subscription.")
            }

            if settings.useInAppAI {
                apiKeySection
                modelSection
            }
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Claude")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var apiKeySection: some View {
        Section {
            SecureField(settings.hasAPIKey ? "•••••••• (saved)" : "sk-ant-…", text: $key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
            HStack {
                Button("Save key") {
                    settings.setAPIKey(key)
                    key = ""
                }
                .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
                Button {
                    Task { await test() }
                } label: { testing ? AnyView(ProgressView()) : AnyView(Text("Test")) }
                .disabled(!settings.hasAPIKey || testing)
            }
            if let r = testResult {
                Label(r.1, systemImage: r.0 ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(r.0 ? Theme.good : Theme.bad).font(.caption)
            }
            if settings.hasAPIKey {
                Button("Remove key", role: .destructive) { settings.setAPIKey(""); testResult = nil }
            }
        } header: { Text("Anthropic API key") } footer: {
            Text("Create a key at console.anthropic.com → API Keys. It's stored only in this iPhone's Keychain and sent only to api.anthropic.com.")
        }
    }

    private var modelSection: some View {
        Section("Model (in-app chat)") {
            Picker("Model", selection: $settings.aiModel) {
                ForEach(AIModelOption.options) { m in
                    VStack(alignment: .leading) {
                        Text(m.label)
                        Text(m.detail).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .tag(m.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            try await AnthropicClient(apiKey: settings.apiKey, model: settings.aiModel).validate()
            testResult = (true, "Key works with \(settings.aiModel)")
        } catch {
            testResult = (false, error.localizedDescription)
        }
    }
}

struct TerminalView: View {
    @EnvironmentObject var obd: OBDManager
    @State private var command = ""
    @State private var confirmClear = false
    @State private var sending = false
    @FocusState private var focused: Bool

    private let quick = ["ATI", "AT@1", "ATRV", "ATDPN", "0100", "010C", "03", "07", "0902"]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(obd.log.suffix(600)) { e in
                            Text(prefix(e.direction) + e.text)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(color(e.direction))
                                .textSelection(.enabled)
                                .id(e.id)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: obd.log.count) { _, _ in
                    if let last = obd.log.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(quick, id: \.self) { q in
                        Button(q) { submit(q) }
                            .font(.caption.monospaced())
                            .buttonStyle(.bordered)
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.vertical, 6)
            HStack {
                TextField("AT or OBD command", text: $command)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                    .focused($focused)
                    .onSubmit { submit(command) }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
                Button { submit(command) } label: { Image(systemName: "paperplane.fill") }
                    .disabled(command.isEmpty || sending)
            }
            .padding(12)
            .background(.ultraThinMaterial)
        }
        .screenBackground()
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { UIPasteboard.general.string = obd.logText } label: { Label("Copy log", systemImage: "doc.on.doc") }
                    Button(role: .destructive) { obd.log.removeAll() } label: { Label("Clear log", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .confirmationDialog("Send 04 (clear codes)?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear codes", role: .destructive) { actuallySend("04") }
        } message: { Text("This erases trouble codes and resets readiness monitors.") }
    }

    private func submit(_ raw: String) {
        let cmd = raw.uppercased().trimmingCharacters(in: .whitespaces)
        guard !cmd.isEmpty else { return }
        if cmd.replacingOccurrences(of: " ", with: "") == "04" { confirmClear = true; return }
        actuallySend(cmd)
    }

    private func actuallySend(_ cmd: String) {
        command = ""
        sending = true
        Task {
            _ = await obd.sendRaw(cmd)
            sending = false
        }
    }

    private func prefix(_ d: ELMLogEntry.Direction) -> String {
        switch d {
        case .tx: return "› "
        case .rx: return "‹ "
        case .info: return "· "
        case .error: return "! "
        }
    }

    private func color(_ d: ELMLogEntry.Direction) -> Color {
        switch d {
        case .tx: return Theme.accent2
        case .rx: return .white
        case .info: return Theme.secondaryText
        case .error: return Theme.bad
        }
    }
}

struct SelfTestView: View {
    @EnvironmentObject var obd: OBDManager
    @State private var results: [SelfTestResult] = []
    @State private var running = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Checks that your adapter speaks ELM327 and that the vehicle answers. If something fails, copy the report and share it — it shows exactly what the adapter replied.")
                    .font(.subheadline).foregroundStyle(Theme.secondaryText)
                Button {
                    Task {
                        running = true
                        results = await obd.runSelfTest()
                        running = false
                    }
                } label: { Label(running ? "Testing…" : "Run Self-Test", systemImage: "stethoscope") }
                    .buttonStyle(PrimaryButtonStyle(enabled: !running))
                    .disabled(running)
                ForEach(results) { r in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: r.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(r.passed ? Theme.good : Theme.bad)
                            Text(r.name).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(r.command).font(.caption.monospaced()).foregroundStyle(Theme.secondaryText)
                        }
                        Text(r.detail).font(.caption.monospaced()).foregroundStyle(.white.opacity(0.8)).textSelection(.enabled)
                    }
                    .card(padding: 12)
                }
                if !results.isEmpty {
                    Button {
                        var text = "Redline adapter self-test\nAdapter: \(obd.adapter?.name ?? "?")\n\n"
                        text += results.map { "[\($0.passed ? "PASS" : "FAIL")] \($0.name) (\($0.command)): \($0.detail)" }.joined(separator: "\n")
                        text += "\n\n--- log ---\n" + obd.logText.split(separator: "\n").suffix(150).joined(separator: "\n")
                        UIPasteboard.general.string = text
                    } label: { Label("Copy self-test report", systemImage: "doc.on.doc") }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("Adapter Self-Test")
        .navigationBarTitleDisplayMode(.inline)
    }
}
