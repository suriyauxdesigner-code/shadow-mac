import SwiftUI
import AppKit
import SwiftData

/// Borderless floating windows drawn in Shadow's style: dictation HUD, meeting prompt,
/// recording pill and the global quick-capture box.
final class ShadowPanel: NSPanel {
    var allowsKey = false
    /// Name used to remember where this panel was dragged ("pill", "prompt", "hud", "capture").
    var positionID = ""
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

// MARK: - Moving floating panels

/// Remembers where each floating panel was dragged, per display.
enum PanelPositions {
    static func screenKey(_ screen: NSScreen) -> String {
        let n = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? 0
        return "\(n)-\(Int(screen.frame.width))x\(Int(screen.frame.height))"
    }
    private static func key(_ id: String, _ screen: NSScreen) -> String { "panelPos.\(id).\(screenKey(screen))" }

    static func saved(_ id: String, on screen: NSScreen) -> NSPoint? {
        guard let s = UserDefaults.standard.string(forKey: key(id, screen)) else { return nil }
        let p = NSPointFromString(s)
        return p == .zero ? nil : p
    }

    static func save(_ panel: ShadowPanel) {
        guard !panel.positionID.isEmpty, let screen = panel.screen ?? NSScreen.main else { return }
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: key(panel.positionID, screen))
    }

    static func resetAll() {
        for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("panelPos.") {
            UserDefaults.standard.removeObject(forKey: k)
        }
    }

    /// Keeps a frame fully inside the visible area (clear of the menu bar and Dock).
    static func clamp(_ frame: NSRect, in visible: NSRect) -> NSRect {
        var f = frame
        f.origin.x = min(max(f.origin.x, visible.minX + 4), visible.maxX - f.width - 4)
        f.origin.y = min(max(f.origin.y, visible.minY + 4), visible.maxY - f.height - 4)
        return f
    }

    /// Within 24 pt of an edge, settle 12 pt from it.
    static func snap(_ frame: NSRect, in visible: NSRect) -> NSRect {
        var f = clamp(frame, in: visible)
        let gap: CGFloat = 12, reach: CGFloat = 24
        if f.minX - visible.minX < reach { f.origin.x = visible.minX + gap }
        if visible.maxX - f.maxX < reach { f.origin.x = visible.maxX - f.width - gap }
        if f.minY - visible.minY < reach { f.origin.y = visible.minY + gap }
        if visible.maxY - f.maxY < reach { f.origin.y = visible.maxY - f.height - gap }
        return f
    }
}

/// Put behind a panel's content: dragging any empty area moves the panel; a click without movement
/// calls `onClick`. Buttons above it keep working as buttons.
struct PanelDragArea: NSViewRepresentable {
    var onClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) { view.onClick = onClick }

    final class DragView: NSView {
        var onClick: (() -> Void)?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let start = NSEvent.mouseLocation
            let origin = window.frame.origin
            var moved = false
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                let now = NSEvent.mouseLocation
                let dx = now.x - start.x, dy = now.y - start.y
                if !moved && hypot(dx, dy) > 3 { moved = true }
                if moved { window.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy)) }
                if next.type == .leftMouseUp { break }
            }
            if moved {
                if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                    let snapped = PanelPositions.snap(window.frame, in: visible)
                    window.setFrame(snapped, display: true, animate: true)
                }
                if let panel = window as? ShadowPanel { PanelPositions.save(panel) }
            } else {
                onClick?()
            }
        }
    }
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
        panel.isMovableByWindowBackground = false
        // Left out of screen shares and recordings unless the user turns that off.
        panel.sharingType = (UserDefaults.standard.object(forKey: "overlaysHiddenFromShares") as? Bool ?? true) ? .none : .readOnly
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

    /// Puts a panel where it was last dragged on this display, or at its default spot.
    private func place(_ panel: ShadowPanel, top: CGFloat, centered: Bool = true, right: CGFloat? = nil, bottom: CGFloat? = nil) {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        if let saved = PanelPositions.saved(panel.positionID, on: screen) {
            panel.setFrame(PanelPositions.clamp(NSRect(origin: saved, size: size), in: visible), display: false)
            return
        }
        let x = right.map { visible.maxX - size.width - $0 } ?? (visible.midX - size.width / 2)
        let y = bottom.map { visible.minY + $0 } ?? (visible.maxY - size.height - top)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    /// Settings → Meetings & recording → Reset positions.
    func resetPositions() {
        PanelPositions.resetAll()
        if let pill, pill.isVisible { place(pill, top: 10, right: 16) }
        if let prompt, prompt.isVisible { place(prompt, top: 12, right: 16) }
        if let hud, hud.isVisible { place(hud, top: 0, bottom: 70) }
    }

    /// Fades the pill when the mouse isn't near it (Settings option).
    func setPillHover(_ inside: Bool) {
        guard let pill else { return }
        let fades = UserDefaults.standard.object(forKey: "pillFades") as? Bool ?? true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            pill.animator().alphaValue = (inside || !fades) ? 1 : 0.4
        }
    }

    // MARK: Dictation HUD

    func showDictationHUD() {
        if hud == nil {
            hud = makePanel(size: NSSize(width: 360, height: 84), key: false) { DictationHUD() }
            hud?.ignoresMouseEvents = false
            hud?.positionID = "hud"
        }
        guard let hud else { return }
        let follow = UserDefaults.standard.bool(forKey: "hudFollowsField")
        if follow, let caret = TextInserter.caretRect(), let screen = NSScreen.screens.first(where: { $0.frame.contains(caret.origin) }) ?? NSScreen.main {
            // Just below the text you're typing into.
            let frame = NSRect(x: caret.minX - 24, y: caret.minY - hud.frame.height - 8, width: hud.frame.width, height: hud.frame.height)
            hud.setFrame(PanelPositions.clamp(frame, in: screen.visibleFrame), display: false)
        } else {
            place(hud, top: 0, bottom: 70)
        }
        hud.orderFrontRegardless()
    }

    func hideDictationHUD() { hud?.orderOut(nil) }

    // MARK: Meeting prompt

    func showMeetingPrompt(appName: String) {
        promptApp = appName
        prompt?.orderOut(nil)
        prompt = makePanel(size: NSSize(width: 400, height: 132), key: false) { MeetingPromptView(appName: appName) }
        prompt?.positionID = "prompt"
        if let prompt {
            place(prompt, top: 12, right: 16)
            prompt.orderFrontRegardless()
        }
    }

    func hideMeetingPrompt() { prompt?.orderOut(nil) }

    // MARK: Recording pill

    func showRecordingPill() {
        guard UserDefaults.standard.object(forKey: "meetingPill") as? Bool ?? true else { return }
        if pill == nil {
            pill = makePanel(size: NSSize(width: 300, height: 56), key: false) { RecordingPill() }
            pill?.positionID = "pill"
        }
        if let pill {
            place(pill, top: 10, right: 16)
            pill.orderFrontRegardless()
            setPillHover(false)
        }
    }

    func hideRecordingPill() {
        pill?.orderOut(nil)
        pill = nil
    }

    /// Grows the pill into the live panel towards free space: the pill's corner nearest the
    /// screen corner stays put, so a pill at the bottom-left opens up and to the right.
    func resizePill(expanded: Bool) {
        guard let pill else { return }
        let size = expanded ? NSSize(width: 400, height: 520) : NSSize(width: 300, height: 56)
        let old = pill.frame
        let visible = (pill.screen ?? NSScreen.main)?.visibleFrame ?? old
        let anchorRight = old.midX > visible.midX
        let anchorTop = old.midY > visible.midY
        var frame = NSRect(origin: .zero, size: size)
        frame.origin.x = anchorRight ? old.maxX - size.width : old.minX
        frame.origin.y = anchorTop ? old.maxY - size.height : old.minY
        pill.setFrame(PanelPositions.clamp(frame, in: visible), display: true, animate: true)
        if !expanded { PanelPositions.save(pill) }
    }

    // MARK: Quick capture

    func toggleQuickCapture() {
        if let capture, capture.isVisible { hideQuickCapture(); return }
        capture?.orderOut(nil)
        capture = makePanel(size: NSSize(width: 600, height: 230), key: true) { QuickCaptureView() }
        capture?.positionID = "capture"
        guard let capture else { return }
        place(capture, top: 140)
        capture.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func hideQuickCapture() { capture?.orderOut(nil) }
}

// MARK: - Panel views

private struct PanelCard<C: View>: View {
    var onClick: (() -> Void)? = nil
    @ViewBuilder var content: C
    var body: some View {
        content
            .background(PanelDragArea(onClick: onClick))
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
            .padding(8)
    }
}

struct LevelBars: View {
    var level: Float
    var color: Color = Theme.accent
    var count = 18
    /// Keep a gentle movement even when quiet, so it's obvious Shadow is listening.
    var alive = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<count, id: \.self) { i in
                    Capsule().fill(color).frame(width: 3, height: height(i, t))
                }
            }
            .frame(height: 28)
        }
    }

    private func height(_ i: Int, _ t: Double) -> CGFloat {
        let center = Double(count - 1) / 2
        let falloff = 1 - abs(Double(i) - center) / max(center, 1) * 0.55
        let wave = (sin(t * 9 + Double(i) * 0.9) + 1) / 2
        let jitter = (sin(t * 23 + Double(i) * 2.3) + 1) / 2
        let l = Double(level)
        let idle = alive ? 0.10 + 0.08 * wave : 0
        let v = max(idle, l * falloff * (0.55 + 0.3 * wave + 0.15 * jitter))
        return max(3, CGFloat(min(1, v)) * 26)
    }
}

private struct DictationHUD: View {
    @State private var dictation = DictationController.shared
    @State private var speech = SpeechEngine.shared

    var body: some View {
        PanelCard {
            HStack(spacing: 16) {
                icon
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                    Text(subtitle).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2)
                }
                Spacer(minLength: 6)
                if dictation.isListening {
                    LevelBars(level: dictation.level, color: dictation.level > 0.12 ? Theme.accent : Theme.muted, count: 14)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var icon: some View {
        switch dictation.phase {
        case .listening:
            TimelineView(.animation(minimumInterval: 1 / 24)) { ctx in
                let pulse: CGFloat = CGFloat((sin(ctx.date.timeIntervalSinceReferenceDate * 5) + 1) / 2)
                let ring: CGFloat = 22 + CGFloat(dictation.level) * 14 + pulse * 4
                ZStack {
                    Circle().fill(Theme.red.opacity(0.18)).frame(width: ring)
                    Circle().fill(Theme.red).frame(width: 10, height: 10)
                }
                .frame(width: 34, height: 34).background(Circle().fill(Theme.redSoft))
            }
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
        case .listening:
            if !dictation.liveText.isEmpty { return "…" + String(dictation.liveText.suffix(90)) }
            return DictationController.holdToTalk ? "Release the shortcut to finish · Esc cancels" : "Press the shortcut again to finish · Esc cancels"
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
                    Button("Not now") { MeetingRecorder.shared.dismissDetection() }.buttonStyle(.shadowGhostSmall)
                    Spacer()
                    Button {
                        MeetingRecorder.shared.acceptDetection(video: false)
                    } label: {
                        Label("Audio", systemImage: "waveform")
                    }
                    .buttonStyle(.shadowSecondarySmall)
                    Button {
                        MeetingRecorder.shared.acceptDetection(video: true)
                    } label: {
                        Label("Audio + video", systemImage: "video.fill")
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
    @State private var expanded = false
    @State private var pinned = false
    @State private var collapseTask: Task<Void, Never>?

    @AppStorage("pillHoverOpens") private var hoverOpens = false

    var body: some View {
        PanelCard(onClick: { pinned = !expanded; setExpanded(!expanded) }) {
            VStack(alignment: .leading, spacing: 0) {
                topRow
                    .frame(height: 40)
                if expanded {
                    Hairline().padding(.horizontal, -14)
                    VStack(alignment: .leading, spacing: 12) {
                        RecordingControls(compact: true)
                        HStack {
                            Text("Live transcript").font(.sCaptionStrong).foregroundStyle(Theme.gray)
                            Spacer()
                            Button(pinned ? "Unpin" : "Keep open") { pinned.toggle() }.buttonStyle(.shadowGhostSmall)
                        }
                        LiveTranscriptList(maxHeight: .infinity)
                        HStack(spacing: 8) {
                            Button("Open in Shadow") {
                                NSApp.activate()
                                AppNav.shared.go(.meetings)
                            }
                            .buttonStyle(.shadowSecondarySmall)
                            Spacer()
                            Button("Discard") { recorder.discard() }.buttonStyle(.shadowGhostSmall)
                            Button { Task { await MeetingRecorder.shared.stop() } } label: { Label("Stop & write notes", systemImage: "stop.fill") }
                                .buttonStyle(.shadowPrimarySmall)
                        }
                    }
                    .padding(.top, 12)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, expanded ? 14 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onHover { inside in
            FloatingPanels.shared.setPillHover(inside)
            guard hoverOpens else { return }
            if inside {
                collapseTask?.cancel()
                if !expanded { setExpanded(true) }
            } else if !pinned {
                collapseTask?.cancel()
                collapseTask = Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    if !Task.isCancelled { setExpanded(false) }
                }
            }
        }
    }

    private var topRow: some View {
        HStack(spacing: 12) {
            Circle().fill(recorder.isPaused ? Theme.orange : Theme.red).frame(width: 8, height: 8)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(recorder.isPaused ? "Paused" : formatClock(Date().timeIntervalSince(recorder.startedAt ?? Date())))
                    .font(.sBodySStrong).monospacedDigit().foregroundStyle(Theme.ink)
            }
            LevelBars(level: max(recorder.level, recorder.othersLevel), count: 9)
            if recorder.videoOn {
                Image(systemName: "video.fill").font(.system(size: 10)).foregroundStyle(Theme.redText).help("Recording video")
            }
            Spacer(minLength: 4)
            Button { recorder.togglePause() } label: {
                Image(systemName: recorder.isPaused ? "play.fill" : "pause.fill").font(.system(size: 10)).foregroundStyle(Theme.ink)
                    .frame(width: 26, height: 26).background(Circle().fill(Theme.soft))
            }
            .buttonStyle(.plain)
            .help(recorder.isPaused ? "Resume" : "Pause")
            Button {
                Task { await MeetingRecorder.shared.stop() }
            } label: {
                Image(systemName: "stop.fill").font(.system(size: 10)).foregroundStyle(Theme.bg)
                    .frame(width: 26, height: 26).background(Circle().fill(Theme.ink))
            }
            .buttonStyle(.plain)
            .help("Stop and write notes")
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                .help(expanded ? "Close the live panel" : "Open the live panel · drag anywhere to move")
        }
    }

    private func setExpanded(_ value: Bool) {
        withAnimation(.easeOut(duration: 0.18)) { expanded = value }
        FloatingPanels.shared.resizePill(expanded: value)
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
            .padding(16)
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
