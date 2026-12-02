import SwiftUI

struct ConnectView: View {
    @EnvironmentObject var obd: OBDManager
    @Environment(\.dismiss) private var dismiss
    @State private var showAll = false

    private var visible: [DiscoveredDevice] {
        showAll ? obd.devices : obd.devices.filter { $0.likelyOBD || ($0.hasName && $0.rssi > -85) }
    }

    var body: some View {
        NavigationStack {
            List {
                if obd.state.isConnected || obd.state.isWorking || obd.state.isFailed {
                    Section("Current") { currentRow }
                }

                if let msg = obd.bluetoothMessage {
                    Section { Label(msg, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warn) }
                }

                Section {
                    if visible.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(obd.bluetoothReady ? "Searching for adapters…" : "Waiting for Bluetooth…")
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    ForEach(visible) { d in
                        Button {
                            Task {
                                await obd.connect(d)
                                if obd.state.isConnected { dismiss() }
                            }
                        } label: { deviceRow(d) }
                        .disabled(obd.state.isWorking)
                    }
                } header: {
                    HStack {
                        Text("Bluetooth LE adapters")
                        Spacer()
                        Toggle("Show all", isOn: $showAll).toggleStyle(.button).font(.caption)
                    }
                } footer: {
                    Text("The HT500 / Innova dongles advertise as “Dongle” plus a number. They pair inside this app — don't pair them in iOS Settings. Only one app can use the adapter at a time.")
                }

                Section("No adapter handy?") {
                    Button {
                        Task {
                            await obd.connectDemo()
                            dismiss()
                        }
                    } label: {
                        Label("Use the Demo Car (simulated ELM327)", systemImage: "play.circle")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationTitle("Connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .onAppear { obd.startBLEScan() }
            .onDisappear { obd.stopBLEScan() }
        }
    }

    @ViewBuilder private var currentRow: some View {
        switch obd.state {
        case .ready:
            VStack(alignment: .leading, spacing: 6) {
                Label(obd.adapter?.name ?? "Adapter", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.good)
                if let a = obd.adapter {
                    Text([a.elmVersion, a.protocolName].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Button(role: .destructive) { obd.disconnect() } label: { Text("Disconnect") }
                    .padding(.top, 4)
            }
        case .connecting(let n):
            HStack { ProgressView(); Text("Connecting to \(n)…") }
        case .initializing(let s):
            HStack { ProgressView(); Text(s) }
        case .failed(let e):
            VStack(alignment: .leading, spacing: 8) {
                Label("Couldn't connect", systemImage: "xmark.octagon.fill").foregroundStyle(Theme.bad)
                Text(e).font(.footnote)
                if obd.hasSession {
                    Text("The Bluetooth link is up. Use Settings → Terminal or Adapter Self-Test to see what the adapter is saying.")
                        .font(.caption).foregroundStyle(Theme.secondaryText)
                }
            }
        case .idle:
            EmptyView()
        }
    }

    private func deviceRow(_ d: DiscoveredDevice) -> some View {
        HStack(spacing: 12) {
            Image(systemName: d.likelyOBD ? "car.circle.fill" : "dot.radiowaves.right")
                .font(.title2)
                .foregroundStyle(d.likelyOBD ? Theme.accent2 : Theme.secondaryText)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(d.name).font(.body.weight(.semibold)).foregroundStyle(.white)
                    if d.id == obd.lastDeviceID { StatusPill(text: "Last used", color: Theme.info) }
                }
                Text(d.likelyOBD ? "Likely OBD adapter" : "Bluetooth device")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            signalBars(d.rssi)
        }
        .padding(.vertical, 4)
    }

    private func signalBars(_ rssi: Int) -> some View {
        let level = rssi > -60 ? 3 : (rssi > -75 ? 2 : (rssi > -90 ? 1 : 0))
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < level ? Theme.good : Color.white.opacity(0.15))
                    .frame(width: 4, height: CGFloat(6 + i * 4))
            }
        }
    }
}
