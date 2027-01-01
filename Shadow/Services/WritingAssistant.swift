import SwiftUI
import AppKit
import ApplicationServices

/// Shadow's writing assistant in every app: when you click into a text field anywhere, a small
/// Shadow dot appears at its corner. While you type it checks grammar on this Mac (fast model) and
/// shows how many fixes it has; click it to accept fixes, rephrase, change tone or length.
/// Nothing leaves the Mac. Password fields and skipped apps are never read.
@MainActor
@Observable
final class WritingAssistant {
    static let shared = WritingAssistant()

    struct Fix: Identifiable, Hashable, Decodable {
        var id = UUID()
        var original: String
        var replacement: String
        var reason: String
        enum CodingKeys: String, CodingKey { case original, replacement, reason }
    }
    private struct Reply: Decodable { var fixes: [Fix]? }

    enum State: Equatable { case idle, typing, checking, ok, issues(Int) }

    static var enabled: Bool { UserDefaults.standard.object(forKey: "assistEnabled") as? Bool ?? true }
    static var liveCheck: Bool { UserDefaults.standard.object(forKey: "assistLive") as? Bool ?? true }
    static var skipped: [String] {
        let raw = UserDefaults.standard.string(forKey: "assistSkip") ?? ""
        let user = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        return user + ["terminal", "iterm2", "1password", "keychain access", "xcode", "visual studio code", "code"]
    }

    private(set) var state: State = .idle
    private(set) var fixes: [Fix] = []
    private(set) var text = ""
    private(set) var appName = ""
    var panelOpen = false

    private var element: AXUIElement?
    private var dismissed: AXUIElement?
    private var timer: Timer?
    private var checkTask: Task<Void, Never>?
    private var lastEdit = Date.distantPast
    private var checkedText = ""
    private var badge: ShadowPanel?
    private var panel: ShadowPanel?
    private var fieldFrame: NSRect = .zero
    private var enhancedPIDs: Set<pid_t> = []
    private var missCount = 0

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { _ in
            MainActor.assumeIsolated { WritingAssistant.shared.tick() }
        }
    }

    // MARK: Watching the focused field

    /// What the focused field looks like right now, read off the main thread.
    private struct FieldRead: @unchecked Sendable {
        var element: AXUIElement
        var value: String
        var frame: CGRect?
    }

    private var reading = false

    private func tick() {
        guard Self.enabled, TextInserter.isTrusted, !DictationController.shared.isActive else {
            if !DictationController.shared.isActive { hideAll() }
            return
        }
        // During a call the browser is busy; stay out of its way (and out of screen shares).
        if MeetingRecorder.shared.isRecording || MeetingRecorder.shared.detectedApp != nil {
            if !panelOpen { hideAll() }
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            if !panelOpen { hideAll() }
            return
        }
        let name = (app.localizedName ?? "").lowercased()
        if Self.skipped.contains(where: { name == $0 }) { hideAll(); return }
        guard !reading else { return }
        reading = true
        enableAccessibility(app.processIdentifier)
        let appName = app.localizedName ?? ""
        // Accessibility calls can block while an app is busy, so they never run on the main thread.
        Task.detached(priority: .userInitiated) {
            var read: FieldRead?
            if let el = Self.focusedElement(), Self.isEditableText(el), let value = Self.string(el, kAXValueAttribute) {
                read = FieldRead(element: el, value: value, frame: Self.axFrame(el))
            }
            let result = read
            await MainActor.run {
                WritingAssistant.shared.reading = false
                WritingAssistant.shared.apply(result, appName: appName)
            }
        }
    }

    private func apply(_ read: FieldRead?, appName name: String) {
        guard let read else {
            missCount += 1
            if missCount > 2 && !panelOpen { hideAll() }
            return
        }
        let el = read.element
        let value = read.value
        missCount = 0
        if let d = dismissed, CFEqual(d, el) { hideBadge(); return }

        if element == nil || !CFEqual(element!, el) {
            element = el
            appName = name
            text = value
            fixes = []
            checkedText = ""
            state = value.isEmpty ? .idle : .typing
            closePanel()
            lastEdit = Date().addingTimeInterval(-10)
            if !value.isEmpty { scheduleCheck(after: 0.6) }
        } else if value != text {
            text = value
            lastEdit = Date()
            fixes = fixes.filter { value.contains($0.original) }
            state = .typing
            scheduleCheck(after: 1.3)
        }
        if let frame = read.frame { fieldFrame = Self.flip(frame) }
        showBadge()
    }

    private func scheduleCheck(after delay: Double) {
        guard Self.liveCheck else { state = .idle; return }
        checkTask?.cancel()
        checkTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await check()
        }
    }

    func check() async {
        let current = text
        guard current != checkedText else {
            state = fixes.isEmpty ? .ok : .issues(fixes.count)
            return
        }
        let letters = current.filter(\.isLetter).count
        guard letters >= 6, current.count < 4000 else {
            fixes = []
            state = current.isEmpty ? .idle : .ok
            return
        }
        state = .checking
        let reply = try? await AISettings.fast.json(Reply.self, system: Prompts.grammarSystem, user: current, numCtx: 6144)
        guard !Task.isCancelled, current == text else { return }
        checkedText = current
        fixes = (reply?.fixes ?? []).filter { !$0.original.isEmpty && $0.original != $0.replacement && current.contains($0.original) }
        state = fixes.isEmpty ? .ok : .issues(fixes.count)
    }

    // MARK: Actions

    func accept(_ fix: Fix) {
        guard let el = element else { return }
        let ns = text as NSString
        let r = ns.range(of: fix.original)
        guard r.location != NSNotFound else { fixes.removeAll { $0.id == fix.id }; return }
        Self.select(el, NSRange(location: r.location, length: r.length))
        TextInserter.insert(fix.replacement)
        fixes.removeAll { $0.id == fix.id }
        text = ns.replacingCharacters(in: r, with: fix.replacement)
        checkedText = text
        state = fixes.isEmpty ? .ok : .issues(fixes.count)
    }

    func acceptAll() {
        // Apply from the end of the text so earlier positions stay valid.
        let ordered = fixes.sorted { (text as NSString).range(of: $0.original).location > (text as NSString).range(of: $1.original).location }
        for f in ordered { accept(f) }
    }

    func ignore(_ fix: Fix) {
        fixes.removeAll { $0.id == fix.id }
        state = fixes.isEmpty ? .ok : .issues(fixes.count)
    }

    /// Rephrase / tone / length on the selection, or the whole field when nothing is selected.
    func rewrite(_ action: WritingAction) {
        guard let el = element else { return }
        let ns = text as NSString
        var range = NSRange(location: 0, length: ns.length)
        if let sel = Self.selectedRange(el), sel.length > 0, sel.location + sel.length <= ns.length {
            range = NSRange(location: sel.location, length: sel.length)
        }
        let piece = ns.substring(with: range)
        closePanel()
        WritingBar.shared.showForRange(piece, range: range, element: el, action: action)
    }

    func dismissField() {
        dismissed = element
        hideAll()
    }

    func togglePanel() {
        if panelOpen { closePanel() } else { openPanel() }
    }

    // MARK: Panels

    private func showBadge() {
        if badge == nil {
            badge = Self.makePanel(size: NSSize(width: 40, height: 40)) { AssistBadge() }
        }
        guard let badge else { return }
        let size = badge.frame.size
        var origin = NSPoint(x: fieldFrame.maxX - size.width + 6, y: fieldFrame.minY - 6)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(fieldFrame) })?.visibleFrame {
            origin.x = min(max(screen.minX, origin.x), screen.maxX - size.width)
            origin.y = min(max(screen.minY, origin.y), screen.maxY - size.height)
        }
        if badge.frame.origin != origin { badge.setFrameOrigin(origin) }
        if !badge.isVisible { badge.orderFrontRegardless() }
    }

    private func openPanel() {
        if panel == nil {
            panel = Self.makePanel(size: NSSize(width: 400, height: 420)) { AssistPanelView() }
        }
        guard let panel, let badge else { return }
        let size = panel.frame.size
        var origin = NSPoint(x: badge.frame.maxX - size.width, y: badge.frame.minY - size.height - 4)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(badge.frame) })?.visibleFrame {
            if origin.y < screen.minY { origin.y = badge.frame.maxY + 4 }
            origin.x = min(max(screen.minX + 6, origin.x), screen.maxX - size.width - 6)
            origin.y = min(origin.y, screen.maxY - size.height)
        }
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        panelOpen = true
        if state == .typing || state == .idle { Task { await check() } }
    }

    func closePanel() {
        panel?.orderOut(nil)
        panelOpen = false
    }

    private func hideBadge() {
        badge?.orderOut(nil)
    }

    private func hideAll() {
        hideBadge()
        closePanel()
        element = nil
        checkTask?.cancel()
        state = .idle
    }

    private static func makePanel<V: View>(size: NSSize, @ViewBuilder content: () -> V) -> ShadowPanel {
        let p = ShadowPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.contentView = NSHostingView(rootView: content().font(.sBody).foregroundStyle(Theme.ink))
        return p
    }

    // MARK: Accessibility helpers

    private func enableAccessibility(_ pid: pid_t) {
        guard !enhancedPIDs.contains(pid) else { return }
        enhancedPIDs.insert(pid)
        // Electron apps (Slack, Notion, Figma…) only expose their text when asked.
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }

    nonisolated static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    nonisolated static func string(_ el: AXUIElement, _ attr: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success else { return nil }
        return value as? String
    }

    nonisolated static func isEditableText(_ el: AXUIElement) -> Bool {
        let role = string(el, kAXRoleAttribute) ?? ""
        let subrole = string(el, kAXSubroleAttribute) ?? ""
        if subrole == (kAXSecureTextFieldSubrole as String) || role.contains("Secure") { return false }
        guard ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) || selectedRange(el) != nil else { return false }
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable)
        return settable.boolValue || role == "AXTextArea" || role == "AXTextField"
    }

    nonisolated static func selectedRange(_ el: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    static func select(_ el: AXUIElement, _ r: NSRange) {
        var range = CFRange(location: r.location, length: r.length)
        if let v = AXValueCreate(.cfRange, &range) {
            AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v)
        }
    }

    static func frame(_ el: AXUIElement) -> NSRect? {
        axFrame(el).map(flip)
    }

    /// AppKit coordinates (bottom-left origin) for an Accessibility rect (top-left origin).
    static func flip(_ r: CGRect) -> NSRect {
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: r.minX, y: screenHeight - r.minY - r.height, width: r.width, height: r.height)
    }

    /// The element's rect as Accessibility reports it. Safe off the main thread.
    nonisolated static func axFrame(_ el: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        var s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        guard s.width > 20, s.height > 10 else { return nil }
        return CGRect(origin: p, size: s)
    }
}

// MARK: - Views

private struct AssistBadge: View {
    @State private var assistant = WritingAssistant.shared
    @State private var hover = false

    var body: some View {
        Button { assistant.togglePanel() } label: {
            ZStack {
                Circle().fill(fill).frame(width: 26, height: 26)
                    .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                content
            }
            .frame(width: 40, height: 40)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }

    private var fill: Color {
        switch assistant.state {
        case .issues: return Theme.orange
        case .ok: return Theme.accent
        default: return Theme.inv
        }
    }

    @ViewBuilder private var content: some View {
        switch assistant.state {
        case .issues(let n): Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
        case .ok: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
        case .checking: Spinner(size: 10).colorInvert()
        default: Text("s.").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
        }
    }

    private var help: String {
        switch assistant.state {
        case .issues(let n): return "\(n) suggestion\(n == 1 ? "" : "s") from Shadow"
        case .ok: return "Looks good"
        case .checking: return "Checking…"
        default: return "Shadow writing assistant"
        }
    }
}

private struct AssistPanelView: View {
    @State private var assistant = WritingAssistant.shared
    @State private var showTones = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("s.").font(.sBodyStrong).foregroundStyle(.white)
                    .frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 7).fill(Theme.inv))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Writing assistant").font(.sBodySStrong)
                    Text(assistant.appName.isEmpty ? "On this Mac" : "In \(assistant.appName) · on this Mac").font(.sCaption).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button("Hide here") { assistant.dismissField() }.buttonStyle(.shadowGhostSmall)
                Button { assistant.closePanel() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted).frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    switch assistant.state {
                    case .checking, .typing:
                        HStack(spacing: 8) { Spinner(size: 11); Text("Checking your writing…").font(.sCaption).foregroundStyle(Theme.gray) }
                    case .ok, .idle:
                        Label(assistant.text.isEmpty ? "Start typing and Shadow checks as you go." : "No grammar or spelling problems found.",
                              systemImage: "checkmark.circle.fill").font(.sBodyS).foregroundStyle(Theme.accentText)
                    case .issues:
                        HStack {
                            Text("\(assistant.fixes.count) suggestion\(assistant.fixes.count == 1 ? "" : "s")").font(.sBodySStrong)
                            Spacer()
                            Button("Accept all") { assistant.acceptAll() }.buttonStyle(.shadowSecondarySmall)
                        }
                    }
                    ForEach(assistant.fixes) { f in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(f.original).font(.sBodyS).strikethrough().foregroundStyle(Theme.redText).lineLimit(2)
                                Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(Theme.muted)
                                Text(f.replacement).font(.sBodySStrong).foregroundStyle(Theme.accentText).lineLimit(2)
                            }
                            if !f.reason.isEmpty { Text(f.reason).font(.sCaption).foregroundStyle(Theme.gray) }
                            HStack(spacing: 6) {
                                Button("Accept") { assistant.accept(f) }.buttonStyle(.shadowPrimarySmall)
                                Button("Ignore") { assistant.ignore(f) }.buttonStyle(.shadowGhostSmall)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.soft))
                    }
                }
                .padding(12)
            }
            Hairline()
            VStack(alignment: .leading, spacing: 8) {
                Text("Rewrite the selection, or the whole field").font(.sCaption).foregroundStyle(Theme.muted)
                HStack(spacing: 6) {
                    chip("Rephrase") { assistant.rewrite(.rephrase) }
                    chip("Tone", on: showTones) { showTones.toggle() }
                    chip("Shorter") { assistant.rewrite(.shorter) }
                    chip("Longer") { assistant.rewrite(.longer) }
                }
                if showTones {
                    HStack(spacing: 6) {
                        ForEach(WritingAction.tones) { t in chip(t.title) { assistant.rewrite(t) } }
                    }
                }
            }
            .padding(12)
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
        .padding(8)
    }

    private func chip(_ title: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.sCaptionStrong).foregroundStyle(Theme.ink)
                .padding(.horizontal, 9).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 8).fill(on ? Theme.soft2 : Theme.soft))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
