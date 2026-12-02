import SwiftUI
import UIKit

struct AIChatView: View {
    @EnvironmentObject var store: ReportStore
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    let reportID: UUID

    @State private var turns: [ChatTurn] = []
    @State private var input = ""
    @State private var streaming = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @State private var showSettings = false
    @FocusState private var focused: Bool

    private var report: ScanReport? { store.report(id: reportID) }

    var body: some View {
        VStack(spacing: 0) {
            if !settings.hasAPIKey {
                noKeyView
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            contextChip
                            ForEach(turns.filter { !$0.hidden }) { t in
                                bubble(t).id(t.id)
                            }
                            if streaming && (turns.last?.text.isEmpty ?? true) {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("Analyzing your scan…").font(.subheadline).foregroundStyle(Theme.secondaryText)
                                }
                            }
                            if let error {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.bad).font(.subheadline)
                                    Button("Retry") { retry() }.buttonStyle(SecondaryButtonStyle())
                                }
                                .card()
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(16)
                    }
                    .onChange(of: turns.last?.text.count ?? 0) { _, _ in
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
                inputBar
            }
        }
        .screenBackground()
        .navigationTitle("AI Mechanic")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { task?.cancel(); dismiss() } }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { copyConversation() } label: { Label("Copy conversation", systemImage: "doc.on.doc") }
                    Button(role: .destructive) { restart() } label: { Label("Start over", systemImage: "arrow.counterclockwise") }
                        .disabled(streaming)
                    Button { showSettings = true } label: { Label("AI settings", systemImage: "gearshape") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $showSettings) { NavigationStack { AISettingsView() } }
        .onAppear(perform: start)
        .onDisappear { task?.cancel() }
    }

    private var contextChip: some View {
        HStack(spacing: 8) {
            Image(systemName: "paperclip")
            Text("Scan report attached · \(report?.dtcs.count ?? 0) codes · \(report?.liveData.count ?? 0) sensors")
            Spacer()
            Text(AIModelOption.options.first { $0.id == settings.aiModel }?.label ?? settings.aiModel)
                .foregroundStyle(Theme.secondaryText)
        }
        .font(.caption)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
    }

    @ViewBuilder private func bubble(_ t: ChatTurn) -> some View {
        if t.role == .user {
            HStack {
                Spacer(minLength: 40)
                Text(t.text)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.accent.opacity(0.85)))
                    .textSelection(.enabled)
            }
        } else if !t.text.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").foregroundStyle(Theme.gradient)
                    Text("AI Mechanic").font(.caption.weight(.bold)).foregroundStyle(Theme.secondaryText)
                }
                MarkdownView(text: t.text)
            }
            .card()
        }
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Ask a follow-up (e.g. how do I test the MAF?)", text: $input, axis: .vertical)
                .lineLimit(1...4)
                .focused($focused)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
            if streaming {
                Button { task?.cancel(); streaming = false } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 30)).foregroundStyle(Theme.bad)
                }
            } else {
                Button { send() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                        .foregroundStyle(input.trimmingCharacters(in: .whitespaces).isEmpty ? AnyShapeStyle(Color.white.opacity(0.3)) : AnyShapeStyle(Theme.gradient))
                }
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private var noKeyView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                EmptyStateView(systemImage: "key.horizontal", title: "Add an API key",
                               message: "In-app analysis uses your own Anthropic API key (pay-as-you-go, usually a few cents per scan).")
                Button { showSettings = true } label: { Label("Set up AI", systemImage: "gearshape") }
                    .buttonStyle(PrimaryButtonStyle())
                Text("No key? Use “Copy for Claude” on the report and paste it into a Claude chat instead — same analysis, no API key needed.")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
                Button { copyPromptForChat() } label: { Label("Copy prompt + report", systemImage: "doc.on.clipboard") }
                    .buttonStyle(SecondaryButtonStyle())
            }
            .card()
            .padding(16)
        }
    }

    // MARK: Logic

    private func start() {
        guard turns.isEmpty else { return }
        let saved = store.chat(for: reportID)
        if !saved.isEmpty {
            turns = saved
            if turns.last?.role == .user, settings.hasAPIKey { runStream() }
            return
        }
        guard settings.hasAPIKey, let r = report, let d = try? r.jsonData(includeLog: false) else { return }
        let first = AIPrompt.firstMessage(reportJSON: String(decoding: d, as: UTF8.self), prefs: settings.aiPrefs)
        turns = [ChatTurn(role: .user, text: first, hidden: true)]
        runStream()
    }

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !streaming else { return }
        input = ""
        focused = false
        if turns.isEmpty { start() }
        turns.append(ChatTurn(role: .user, text: text))
        runStream()
    }

    private func retry() {
        error = nil
        if turns.last?.role == .assistant { turns.removeLast() }
        runStream()
    }

    private func restart() {
        task?.cancel()
        turns = []
        error = nil
        store.saveChat([], for: reportID)
        start()
    }

    private func runStream() {
        error = nil
        let history = turns.filter { !($0.role == .assistant && $0.text.isEmpty) }
        turns = history
        turns.append(ChatTurn(role: .assistant, text: ""))
        let idx = turns.count - 1
        let client = AnthropicClient(apiKey: settings.apiKey, model: settings.aiModel)
        streaming = true
        task = Task {
            do {
                for try await chunk in client.stream(turns: history) {
                    if idx < turns.count { turns[idx].text += chunk }
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            streaming = false
            if idx < turns.count, turns[idx].text.isEmpty { turns.remove(at: idx) }
            store.saveChat(turns, for: reportID)
        }
    }

    private func copyConversation() {
        UIPasteboard.general.string = turns.filter { !$0.hidden }
            .map { ($0.role == .user ? "Me: " : "AI: ") + $0.text }
            .joined(separator: "\n\n")
    }

    private func copyPromptForChat() {
        guard let r = report, let d = try? r.jsonData(includeLog: false) else { return }
        UIPasteboard.general.string = AIPrompt.clipboardPrompt(reportJSON: String(decoding: d, as: UTF8.self), prefs: settings.aiPrefs)
    }
}
