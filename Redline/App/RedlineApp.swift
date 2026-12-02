import SwiftUI

@main
struct RedlineApp: App {
    @StateObject private var settings = SettingsStore()
    @StateObject private var obd = OBDManager()
    @StateObject private var store = ReportStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(obd)
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent2)
                .onAppear { obd.settings = settings }
        }
    }
}

enum AppTab: Hashable { case home, live, codes, reports, settings }

struct RootView: View {
    @EnvironmentObject var obd: OBDManager
    @State private var tab: AppTab = .home

    var body: some View {
        TabView(selection: $tab) {
            DashboardView(tab: $tab)
                .tabItem { Label("Home", systemImage: "gauge.open.with.lines.needle.33percent") }
                .tag(AppTab.home)
            LiveDataView()
                .tabItem { Label("Live", systemImage: "waveform.path.ecg") }
                .tag(AppTab.live)
            CodesView()
                .tabItem { Label("Codes", systemImage: "exclamationmark.triangle") }
                .badge(obd.dtcs.filter { $0.kind == .stored }.count)
                .tag(AppTab.codes)
            ReportsView()
                .tabItem { Label("Reports", systemImage: "doc.text.magnifyingglass") }
                .tag(AppTab.reports)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
    }
}
