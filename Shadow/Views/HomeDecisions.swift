import SwiftUI
import SwiftData
import AVFoundation

/// Home (Figma "Home – Today"): decisions due for review, needing attention, and recently captured.
struct HomeDecisions: View {
    let space: Space
    @Query(sort: \Decision.createdAt, order: .reverse) private var all: [Decision]
    @State private var nav = AppNav.shared

    private var mine: [Decision] { all.filter { $0.spaceRaw == space.rawValue } }

    var body: some View {
        let due = mine.filter(\.isReviewDue).sorted { ($0.reviewDate ?? .distantFuture) < ($1.reviewDate ?? .distantFuture) }
        let attention = mine.filter { $0.needsAttention }
        let recent = mine.filter { $0.createdAt > Date().addingTimeInterval(-7 * 86400) }.prefix(6)
        if !mine.isEmpty {
            HStack(alignment: .top, spacing: 24) {
                column("Due for review", icon: "clock", tint: Theme.orange, items: Array(due.prefix(5)),
                       empty: "Nothing due this week.")
                column("Needs attention", icon: "exclamationmark.triangle", tint: Theme.amber, items: Array(attention.prefix(5)),
                       empty: "No changed assumptions or conflicts.")
                column("Recently captured", icon: "sparkles", tint: Theme.accentText, items: Array(recent),
                       empty: "Decisions from this week’s meetings land here.")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func column(_ title: String, icon: String, tint: Color, items: [Decision], empty: String) -> some View {
        Card(title, trailing: {
            Button("All") { nav.go(.decisions) }.buttonStyle(.shadowGhostSmall)
        }) {
            VStack(alignment: .leading, spacing: 4) {
                if items.isEmpty {
                    Text(empty).font(.sBodyS).foregroundStyle(Theme.gray)
                }
                ForEach(items) { d in
                    HoverRow(height: 40) {
                        HStack(spacing: 8) {
                            Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint).frame(width: 14)
                            MonoID(text: d.displayID)
                            Text(d.displayTitle).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(1)
                            Spacer(minLength: 4)
                            if d.needsCheck { Pill(text: "Check", color: Theme.accentText) }
                        }
                    } action: { nav.openDecision(d.id) }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// First-run checklist: AI engine, speech model, permissions, shortcuts. Hides when everything is done.
struct SetupChecklist: View {
    @AppStorage("setupDismissed") private var dismissed = false
    @State private var runtime = AIRuntime.shared
    @State private var speech = SpeechEngine.shared
    @State private var tick = 0
    @State private var nav = AppNav.shared

    private struct Step: Identifiable {
        var id: String
        var title: String
        var detail: String
        var done: Bool
        var button: String
        var action: () -> Void
    }

    private var steps: [Step] {
        _ = tick
        return [
            Step(id: "ai", title: "Local AI", detail: runtime.isReady ? "Ready on this Mac" : "Setting up in the background",
                 done: runtime.isReady, button: "Retry", action: { runtime.retry() }),
            Step(id: "speech", title: "Speech model", detail: speech.isReady ? "Ready for meetings and dictation" : speech.statusText,
                 done: speech.isReady, button: "Download", action: { Task { await speech.prepare() } }),
            Step(id: "mic", title: "Microphone", detail: "To record your side of meetings and dictate",
                 done: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, button: "Allow",
                 action: { Task { _ = await MicRecorder.requestAccess(); tick += 1 } }),
            Step(id: "screen", title: "Screen & system audio", detail: "To hear the other people in a call and record video",
                 done: SystemCapture.hasPermission, button: "Allow", action: {
                    if !SystemCapture.hasPermission { LocalSigner.resetOwnPermissions("ScreenCapture") }
                    SystemCapture.requestPermission(); tick += 1
                 }),
            Step(id: "ax", title: "Accessibility", detail: "To type dictation and fix text in any app",
                 done: TextInserter.isTrusted, button: "Allow", action: {
                    // Clear a leftover entry from an older build (it shows "on" but doesn't work), then ask.
                    LocalSigner.resetOwnPermissions("Accessibility")
                    TextInserter.requestTrust(); tick += 1
                 }),
        ]
    }

    var body: some View {
        let list = steps
        let remaining = list.filter { !$0.done }.count
        if !dismissed && remaining > 0 {
            Card("Finish setting up Shadow",
                 subtitle: "\(list.count - remaining) of \(list.count) done" + (LocalSigner.runningIsLocallySigned ? " · allow these once — updates keep them" : ""),
                 trailing: {
                Button("Hide") { dismissed = true }.buttonStyle(.shadowGhostSmall)
            }) {
                HStack(spacing: 12) {
                    ForEach(list) { s in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: s.done ? "checkmark.circle.fill" : "circle").foregroundStyle(s.done ? Theme.accent : Theme.muted)
                                Text(s.title).font(.sBodySStrong)
                            }
                            Text(s.detail).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                            Spacer(minLength: 0)
                            if !s.done { Button(s.button, action: s.action).buttonStyle(.shadowSecondarySmall) }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(s.done ? Theme.accentSoft : Theme.soft))
                    }
                }
            }
            .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in tick += 1 }
        }
    }
}
