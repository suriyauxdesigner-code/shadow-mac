import SwiftUI
import AppKit
import SwiftData

/// Borderless floating windows drawn in Shadow's style: dictation HUD, meeting prompt,
/// recording pill and the global quick-capture box.
final class ShadowPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingPanels {
    static let shared = FloatingPanels()

    private var hud: ShadowPanel?
    private var prompt: ShadowPanel?
    private var pill: ShadowPanel?
    private var capture: ShadowPanel?
    private var promptApp = ""

    private func makePanel<V: View>(size: NSSize, key: Bool, @ViewBuilder content: () -> V) -> ShadowPanel {
        let panel = ShadowPanel(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.allowsKey = key
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovableByWindowBackground = true
        let root = content()
            .font(.sBody)
            .foregroundStyle(Theme.ink)
            .modelContainer(Persistence.container)
            .overlayHost()
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        return panel
    }

    private func place(_ panel: NSPanel, top: CGFloat, centered: Bool = true, right: CGFloat? = nil) {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let size = panel.frame.size
        let x = right.map { screen.maxX - size.width - $0 } ?? (screen.midX - size.width / 2)
        panel.setFrameOrigin(NSPoint(x: x, y: screen.maxY - size.height - top))
    }

    // MARK: Dictation HUD

    func showDictationHUD() {
        if hud == nil {
            hud = makePanel(size: NSSize(width: 360, height: 84), key: false) { DictationHUD() }
            hud?.ignoresMouseEvents = false
        }
        guard let hud else { return }
        if let screen = NSScreen.main?.visibleFrame {
            hud.setFrameOrigin(NSPoint(x: screen.midX - 180, y: screen.minY + 70))
        }
        hud.orderFrontRegardless()
    }

    func hideDictationHUD() { hud?.orderOut(nil) }

    // MARK: Meeting prompt

    func showMeetingPrompt(appName: String) {
        promptApp = appName
        prompt?.orderOut(nil)
        prompt = makePanel(size: NSSize(width: 380, height: 132), key: false) { MeetingPromptView(appName: appName) }
        if let prompt {
            place(prompt, top: 12, right: 16)
            prompt.orderFrontRegardless()
        }
    }

    func hideMeetingPrompt() { prompt?.orderOut(nil) }

    // MARK: Recording pill

    func showRecordingPill() {
        guard UserDefaults.standard.object(forKey: "meetingPill") as? Bool ?? true else { return }
        if pill == nil { pill = makePanel(size: NSSize(width: 250, height: 52), key: false) { RecordingPill() } }
        if let pill {
            place(pill, top: 10, right: 16)
            pill.orderFrontRegardless()
        }
    }

    func hideRecordingPill() { pill?.orderOut(nil) }

    // MARK: Quick capture

    func toggleQuickCapture() {
        if let capture, capture.isVisible { hideQuickCapture(); return }
        capture?.orderOut(nil)
        capture = makePanel(size: NSSize(width: 600, height: 230), key: true) { QuickCaptureView() }
        guard let capture else { return }
        place(capture, top: 140)
        capture.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func hideQuickCapture() { capture?.orderOut(nil) }
}

// MARK: - Panel views

private struct PanelCard<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        content
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
            .padding(8)
    }
}

struct LevelBars: View {
    var level: Float
    var color: Color = Theme.accent
    var count = 18

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<count, id: \.self) { i in
                let center = Float(count) / 2
                let falloff = 1 - abs(Float(i) - center) / center * 0.65
                let h = max(3, CGFloat(min(1, level * falloff * Float.random(in: 0.75...1.15))) * 26)
                Capsule().fill(color).frame(width: 3, height: h)
            }
        }
        .frame(height: 28)
        .animation(.easeOut(duration: 0.08), value: level)
    }
}

private struct DictationHUD: View {
    @State private var dictation = DictationController.shared
    @State private var speech = SpeechEngine.shared

    var body: some View {
        PanelCard {
            HStack(spacing: 14) {
                icon
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                    Text(subtitle).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2)
                }
                Spacer(minLength: 6)
                if case .listening = dictation.phase {
                    LevelBars(level: dictation.level, count: 10)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var icon: some View {
        switch dictation.phase {
        case .listening:
            Circle().fill(Theme.red).frame(width: 10, height: 10)
                .frame(width: 34, height: 34).background(Circle().fill(Theme.redSoft))
        case .transcribing, .polishing:
            Spinner(size: 16).frame(width: 34, height: 34).background(Circle().fill(Theme.soft))
        case .done:
            Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.accentText)
                .frame(width: 34, height: 34).background(Circle().fill(Theme.accentSoft))
        case .failed:
            Image(systemName: "exclamationmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.amber)
                .frame(width: 34, height: 34).background(Circle().fill(Theme.amberSoft))
        case .idle:
            Image(systemName: "mic").frame(width: 34, height: 34)
        }
    }

    private var title: String {
        switch dictation.phase {
        case .listening(let rewrite): return rewrite ? "Say how to change it…" : "Listening…"
        case .transcribing: return speech.isReady ? "Transcribing…" : speech.statusText
        case .polishing: return "Tidying up…"
        case .done: return "Typed"
        case .failed: return "Couldn’t finish"
        case .idle: return "Dictation"
        }
    }

    private var subtitle: String {
        switch dictation.phase {
        case .listening: return DictationController.holdToTalk ? "Release the shortcut to finish · Esc cancels" : "Press the shortcut again to finish · Esc cancels"
        case .transcribing, .polishing: return "On this Mac, nothing is sent online"
        case .done(let text): return text
        case .failed(let message): return message
        case .idle: return ""
        }
    }
}

private struct MeetingPromptView: View {
    var appName: String

    var body: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "waveform").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accentText)
                        .frame(width: 34, height: 34).background(Circle().fill(Theme.accentSoft))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(appName) is using your mic").font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                        Text("Take notes for this call? No bot joins.").font(.sCaption).foregroundStyle(Theme.gray)
                    }
                    Spacer()
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button("Not now") { MeetingRecorder.shared.dismissDetection() }.buttonStyle(.shadowSecondarySmall)
                    Button {
                        MeetingRecorder.shared.acceptDetection()
                    } label: {
                        Label("Start notes", systemImage: "record.circle")
                    }
                    .buttonStyle(.shadowPrimarySmall)
                }
            }
            .padding(16)
        }
    }
}

private struct RecordingPill: View {
    @State private var recorder = MeetingRecorder.shared

    var body: some View {
        PanelCard {
            HStack(spacing: 10) {
                Circle().fill(Theme.red).frame(width: 8, height: 8)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(formatClock(Date().timeIntervalSince(recorder.startedAt ?? Date())))
                        .font(.sBodySStrong).monospacedDigit().foregroundStyle(Theme.ink)
                }
                LevelBars(level: max(recorder.level, recorder.othersLevel), count: 8)
                Spacer(minLength: 4)
                Button {
                    Task { await MeetingRecorder.shared.stop() }
                } label: {
                    Image(systemName: "stop.fill").font(.system(size: 10)).foregroundStyle(Theme.bg)
                        .frame(width: 26, height: 26).background(Circle().fill(Theme.ink))
                }
                .buttonStyle(.plain)
                .help("Stop and write notes")
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Global quick capture (⌃⌥N by default): task, note or feedback from anywhere.
private struct QuickCaptureView: View {
    @Environment(\.modelContext) private var context
    @AppStorage("currentSpace") private var spaceRaw = Space.work.rawValue
    @State private var kind = "Task"
    @State private var text = ""
    @State private var screen = ""
    @FocusState private var focused: Bool

    private var space: Space { Space(rawValue: spaceRaw) ?? .work }

    var body: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    PillTabs(options: ["Task", "Note", "Feedback"], selection: $kind, title: { $0 })
                    Spacer()
                    PillTabs(options: Space.allCases, selection: Binding(get: { space }, set: { spaceRaw = $0.rawValue }), title: { $0.title })
                }
                TextField(placeholder, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.sTitleM)
                    .lineLimit(1...3)
                    .focused($focused)
                    .onSubmit(save)
                if kind == "Feedback" {
                    TextField("Screen or area (optional)", text: $screen).textFieldStyle(.shadow)
                }
                HStack {
                    Text(kind == "Task" ? TaskService.quickAddHint : "↩ save · esc close")
                        .font(.sCaption).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer()
                    Button("Close") { FloatingPanels.shared.hideQuickCapture() }.buttonStyle(.shadowGhostSmall)
                    Button("Save", action: save).buttonStyle(.shadowPrimarySmall)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(18)
        }
        .onAppear { focused = true }
        .onExitCommand { FloatingPanels.shared.hideQuickCapture() }
    }

    private var placeholder: String {
        switch kind {
        case "Note": return "Write a quick note…"
        case "Feedback": return "What did they say?"
        default: return "What needs doing?  e.g. Fix empty state !high ^fri #lune"
        }
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        switch kind {
        case "Note":
            context.insert(Note(title: "", body: t, space: space))
        case "Feedback":
            context.insert(FeedbackEntry(screen: screen, comment: t, fromWho: "", space: space))
        default:
            _ = TaskService.makeTask(from: t, space: space, origin: "quick", context: context)
        }
        try? context.save()
        text = ""
        screen = ""
        FloatingPanels.shared.hideQuickCapture()
        Notifier.post(title: "Saved to Shadow", body: "\(kind) added to \(space.title).")
    }
}
