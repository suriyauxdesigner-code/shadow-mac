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
    private func place(_ panel: ShadowPanel, top: CGFloat, centered: Bool = true, right: CGFloat? = nil, bottom: CGFloat? = nil,
                       on target: NSScreen? = nil) {
        let screen = target ?? ActiveScreen.current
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
        if follow, let caret = TextInserter.caretRect(), let screen = NSScreen.screens.first(where: { $0.frame.contains(caret.origin) }) ?? Optional(ActiveScreen.current) {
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

    private var activationObserver: NSObjectProtocol?

    /// When you switch to an app on the other display, the pill and the "Take notes?" prompt move there
    /// (to the spot you last left them on that display).
    func followActiveScreen() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            Task { @MainActor in
                // Give the app a moment to bring its window forward.
                try? await Task.sleep(for: .milliseconds(300))
                FloatingPanels.shared.moveToActiveScreen(pid: pid)
            }
        }
    }

    func moveToActiveScreen(pid: pid_t?) {
        guard let pid, pid != ProcessInfo.processInfo.processIdentifier,
              let target = ActiveScreen.screen(ofApp: pid) else { return }
        if let pill, pill.isVisible, pill.screen != target, pill.frame.height < 100 {
            PanelPositions.save(pill)
            place(pill, top: 10, right: 16, on: target)
        }
        if let prompt, prompt.isVisible, prompt.screen != target {
            place(prompt, top: 12, right: 16, on: target)
        }
    }

    /// Grows the pill into the live panel towards free space: the pill's corner nearest the
    /// screen corner stays put, so a pill at the bottom-left opens up and to the right.
    func resizePill(expanded: Bool) {
        guard let pill else { return }
        let size = expanded ? NSSize(width: 400, height: 560) : NSSize(width: 300, height: 56)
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
                        if let event = CalendarLink.shared.current() {
                            Text(event.title).font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                            Text("\(appName) is using your mic · take notes? No bot joins.").font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1)
                        } else {
                            Text("\(appName) is using your mic").font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                            Text("Take notes for this call? No bot joins.").font(.sCaption).foregroundStyle(Theme.gray)
                        }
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
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @Query private var tasks: [TaskItem]
    @Query private var decisions: [Decision]
    @State private var showBrief = true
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
                        if let last = lastTime {
                            VStack(alignment: .leading, spacing: 8) {
                                Button { withAnimation(.easeOut(duration: 0.15)) { showBrief.toggle() } } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 11)).foregroundStyle(Theme.accentText)
                                        Text("Last time this met").font(.sCaptionStrong).foregroundStyle(Theme.gray)
                                        Spacer()
                                        Image(systemName: showBrief ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if showBrief {
                                    LastTimeBrief(meeting: last, tasks: tasks, decisions: decisions, limit: 2)
                                }
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.soft))
                        }
                        HStack {
                            Text("Live transcript").font(.sCaptionStrong).foregroundStyle(Theme.gray)
                            Spacer()
                            Button("Copy consent line") { copyToClipboard(RecordingEtiquette.consentLine) }
                                .buttonStyle(.shadowGhostSmall)
                                .help("A short line to paste in the meeting chat")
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
            .accessibilityLabel(recorder.isPaused ? "Resume recording" : "Pause recording")
            Button {
                Task { await MeetingRecorder.shared.stop() }
            } label: {
                Image(systemName: "stop.fill").font(.system(size: 10)).foregroundStyle(Theme.bg)
                    .frame(width: 26, height: 26).background(Circle().fill(Theme.ink))
            }
            .buttonStyle(.plain)
            .help("Stop and write notes")
            .accessibilityLabel("Stop recording and write notes")
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                .help(expanded ? "Close the live panel" : "Open the live panel · drag anywhere to move")
        }
    }

    /// The previous recording of this same meeting, so you walk in knowing what was promised.
    private var lastTime: Meeting? {
        guard let current = recorder.current else { return nil }
        return NextMeeting.lastTime(of: current.title, in: meetings.filter { $0.id != current.id }, before: current.startedAt)
    }

    private func setExpanded(_ value: Bool) {
        withAnimation(.easeOut(duration: 0.18)) { expanded = value }
        FloatingPanels.shared.resizePill(expanded: value)
    }
}

/// The one capture box (⌘N in Shadow, ⌃⌥N anywhere). Type or dictate; Shadow suggests whether it's a
/// commitment, a decision or a note, and you can switch before saving.
enum CaptureKind: String, CaseIterable {
    case commitment = "Commitment", decision = "Decision", note = "Note"

    var icon: String {
        switch self {
        case .commitment: return "checkmark.circle"
        case .decision: return "signpost.right"
        case .note: return "note.text"
        }
    }

    /// Plain-language rules, instant and on this Mac.
    static func guess(_ text: String) -> CaptureKind {
        let t = " " + text.lowercased() + " "
        let decided = [" we decided", " decided ", " decision:", " going with ", " agreed ", " we'll go with", " final call", " approved "]
        if decided.contains(where: t.contains) { return .decision }
        let promise = [" i'll ", " i will ", " i’ll ", " need to ", " todo", " to do:", " follow up", " send ", " share ", " review ",
                       " by monday", " by tuesday", " by wednesday", " by thursday", " by friday", " by tomorrow", " by eod", " remind me", "!", "^"]
        if promise.contains(where: t.contains) { return .commitment }
        return .note
    }
}

private struct QuickCaptureView: View {
    @Environment(\.modelContext) private var context
    @State private var text = ""
    @State private var chosen: CaptureKind?
    @State private var dictating = false
    @FocusState private var focused: Bool

    private var kind: CaptureKind { chosen ?? CaptureKind.guess(text) }

    var body: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "bolt.fill").font(.system(size: 13)).foregroundStyle(Theme.accentText)
                        .frame(width: 28, height: 28).background(Circle().fill(Theme.accentSoft))
                    TextField("Capture a promise, decision or note…", text: $text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.sTitleM)
                        .lineLimit(1...4)
                        .focused($focused)
                        .onSubmit(save)
                        .padding(.top, 4)
                    Button {
                        dictating.toggle()
                        DictationController.shared.dictateInto { heard in
                            text = text.isEmpty ? heard : text + " " + heard
                            dictating = false
                        }
                    } label: {
                        Image(systemName: dictating ? "stop.fill" : "mic").font(.system(size: 12))
                            .foregroundStyle(dictating ? Theme.redText : Theme.gray)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(dictating ? Theme.redSoft : .clear))
                            .overlay(Circle().stroke(dictating ? .clear : Theme.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(dictating ? "Stop and add what you said" : "Speak instead of typing")
                }
                HStack(spacing: 8) {
                    Text("Save as").font(.sCaption).foregroundStyle(Theme.gray)
                    ForEach(CaptureKind.allCases, id: \.self) { k in
                        Button { chosen = k } label: {
                            HStack(spacing: 4) {
                                Image(systemName: k.icon).font(.system(size: 11))
                                Text(k.rawValue).font(.sCaptionStrong)
                            }
                            .foregroundStyle(k == kind ? Theme.bg : Theme.ink)
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(Capsule().fill(k == kind ? Theme.ink : Theme.soft))
                        }
                        .buttonStyle(.plain)
                    }
                    if chosen == nil && !text.isEmpty {
                        Text("suggested").font(.sCaption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Save", action: save).buttonStyle(.shadowPrimarySmall)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text(hint).font(.sCaption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            .padding(16)
        }
        .onAppear { focused = true }
        .onExitCommand { FloatingPanels.shared.hideQuickCapture() }
    }

    private var hint: String {
        switch kind {
        case .commitment: return "↩ save · due dates like “by fri” or ^fri work · esc close"
        case .decision: return "↩ save · lands in Decisions for you to add the why · esc close"
        case .note: return "↩ save · searchable in Ask · esc close"
        }
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let saved = kind
        switch saved {
        case .note:
            context.insert(Note(title: "", body: t, space: .work))
        case .decision:
            let d = Decision(title: t, space: .work)
            d.origin = "capture"
            d.needsCheck = true
            context.insert(d)
        case .commitment:
            if let task = TaskService.makeTask(from: t, space: .work, origin: "quick", context: context), task.dueDate == nil {
                if let range = t.range(of: "by ", options: [.caseInsensitive, .backwards]) {
                    task.dueDate = Commitments.parseDue(String(t[range.upperBound...]), from: .now)
                }
            }
        }
        try? context.save()
        text = ""
        chosen = nil
        FloatingPanels.shared.hideQuickCapture()
        Notifier.post(title: "Saved to Shadow", body: "\(saved.rawValue) saved.")
    }
}


// MARK: - Which display you're using

/// The display you're working on: where the front app's front window is, else where the mouse is.
/// Floating windows open there, so on a two-monitor setup they appear on the screen you're using.
enum ActiveScreen {
    @MainActor
    static var current: NSScreen {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           let s = screen(ofApp: front.processIdentifier) {
            return s
        }
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Screen holding the app's frontmost normal window (from the window list, no Accessibility needed).
    @MainActor
    static func screen(ofApp pid: pid_t) -> NSScreen? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        // The list is front to back, so the first big enough window of the app is its front window.
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let w = b["Width"], let h = b["Height"], w > 120, h > 80,
                  let x = b["X"], let y = b["Y"] else { continue }
            return screen(containingCGPoint: CGPoint(x: x + w / 2, y: y + h / 2))
        }
        return nil
    }

    /// Window-list coordinates start at the top-left of the main display; AppKit's start at the bottom-left.
    @MainActor
    static func screen(containingCGPoint p: CGPoint) -> NSScreen? {
        guard let primary = NSScreen.screens.first else { return nil }
        let flipped = NSPoint(x: p.x, y: primary.frame.maxY - p.y)
        return NSScreen.screens.first { NSMouseInRect(flipped, $0.frame, false) }
    }
}
