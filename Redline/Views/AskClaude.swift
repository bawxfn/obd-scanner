import SwiftUI
import UIKit

/// Hands a scan to the official Claude app, so the analysis runs on the owner's own Claude account
/// (Free/Pro/Max) instead of an API key. Anthropic doesn't allow third-party apps to sign in with a
/// Claude account, so Redline never sees the account: it only prepares the message and passes it over.
enum ClaudeHandoff {
    /// Opens a new chat in the Claude app (a universal link the Claude iOS app claims), or claude.ai in Safari.
    static let newChatURL = URL(string: "https://claude.ai/new")!

    static func message(for report: ScanReport, prefs: AIPreferences) -> String? {
        try? AIPrompt.claudeAppMessage(report: report, prefs: prefs)
    }
}

/// Copies the message and opens the iOS Share menu, where the owner picks the Claude app.
struct SendToClaudeButton: View {
    @EnvironmentObject var settings: SettingsStore
    let report: ScanReport
    var title = "Send to Claude"

    @State private var share: ShareItem?

    var body: some View {
        Button {
            guard let text = ClaudeHandoff.message(for: report, prefs: settings.aiPrefs) else { return }
            UIPasteboard.general.string = text
            share = ShareItem(items: [text])
        } label: {
            Label(title, systemImage: "paperplane.fill")
        }
        .sheet(item: $share) { item in ShareSheet(items: item.items).ignoresSafeArea() }
    }
}

/// The "Ask Claude" card on a report: share to the Claude app, or copy + open the app and paste.
struct AskClaudeCard: View {
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.openURL) private var openURL
    let report: ScanReport
    /// Shown only when the optional API-key chat is turned on in Settings.
    var onInAppChat: (() -> Void)?

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Ask Claude", systemImage: "sparkles")
            Text("Sends this scan to the Claude app on your own account. You get likely causes, repair steps, cost estimates and DIY-or-shop advice, and you can keep asking follow-ups there. No API key needed.")
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            SendToClaudeButton(report: report, title: "Send to Claude")
                .buttonStyle(PrimaryButtonStyle())
            Text("In the Share menu, tap Claude. Don't see it? Tap More (…) at the end of the app row.")
                .font(.caption2)
                .foregroundStyle(Theme.secondaryText)

            Button {
                guard let text = ClaudeHandoff.message(for: report, prefs: settings.aiPrefs) else { return }
                UIPasteboard.general.string = text
                copied = true
                openURL(ClaudeHandoff.newChatURL)
            } label: {
                Label("Copy & open Claude app", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(SecondaryButtonStyle())
            if copied {
                Label("Copied. In Claude, touch and hold the message box, tap Paste, then send.", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.good)
            }

            if settings.useInAppAI, let onInAppChat {
                Button(action: onInAppChat) {
                    Label("In-app chat (API key)", systemImage: "key.horizontal")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        .card()
    }
}
