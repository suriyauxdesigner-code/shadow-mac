import SwiftUI
import AppKit
import ApplicationServices

enum WritingAction: String, CaseIterable, Identifiable {
    case grammar, rephrase, shorter, longer, professional, friendly, confident, concise, casual, summarize
    var id: String { rawValue }
    var title: String {
        switch self {
        case .grammar: return "Fix grammar"
        case .rephrase: return "Rephrase"
        case .shorter: return "Shorter"
        case .longer: return "Longer"
        case .professional: return "Professional"
        case .friendly: return "Friendly"
        case .confident: return "Confident"
        case .concise: return "Concise"
        case .casual: return "Casual"
        case .summarize: return "Summarize"
        }
    }
    var icon: String {
        switch self {
        case .grammar: return "checkmark.seal"
        case .rephrase: return "arrow.triangle.2.circlepath"
        case .shorter: return "arrow.down.right.and.arrow.up.left"
        case .longer: return "arrow.up.left.and.arrow.down.right"
        case .summarize: return "text.redaction"
        default: return "theatermasks"
        }
    }
    static let tones: [WritingAction] = [.professional, .friendly, .confident, .concise, .casual]

    var instruction: String {
        switch self {
        case .grammar: return "Fix spelling, grammar and punctuation only. Keep the wording, tone and meaning. Change as little as possible."
        case .rephrase: return "Rephrase it so it reads more clearly and naturally. Keep the meaning and roughly the same length."
        case .shorter: return "Make it noticeably shorter. Keep every important point."
        case .longer: return "Expand it a little with helpful detail that follows from the text. Do not invent facts, names or numbers."
        case .professional: return "Rewrite it in a polished, professional tone."
        case .friendly: return "Rewrite it in a warm, friendly tone."
        case .confident: return "Rewrite it so it sounds confident and direct, without hedging."
        case .concise: return "Rewrite it to be concise and to the point."
        case .casual: return "Rewrite it in a relaxed, casual tone."
        case .summarize: return "Summarize it in one to three short sentences."
        }
    }

    var system: String {
        """
        You edit text for the user. \(instruction)
        Keep the same language. Keep names, numbers, links and formatting such as line breaks and lists.
        Reply with the edited text only: no quotes, no explanations, no preamble.
        """
    }
}

/// The small floating bar that appears after dictation (or on ⌥⌘W with text selected) to fix grammar,
/// rephrase, change tone or length — then replace the text in place, with undo.
@MainActor
@Observable
final class WritingBar {
    static let shared = WritingBar()
    static var afterDictation: Bool { UserDefaults.standard.object(forKey: "writingBarAfterDictation") as? Bool ?? true }

    enum Source: Equatable { case inserted, selection, range(NSRange) }

    var original = ""
    var result = ""
    var busy = false
    var action: WritingAction?
    var showTones = false
    var error: String?
    var replaced = false
    private(set) var source: Source = .inserted
    private var panel: ShadowPanel?
    private var hideTask: Task<Void, Never>?
    private var runTask: Task<Void, Never>?
    private var anchor: NSPoint = .zero
    private var targetElement: AXUIElement?
    private(set) var hovering = false

    func setHovering(_ value: Bool) {
        hovering = value
        if value { hideTask?.cancel() } else { scheduleHide(after: 6) }
    }

    func showAfterInsert(_ text: String) {
        guard text.count > 3 else { return }
        reset(text, source: .inserted)
        present()
        scheduleHide(after: 9)
    }

    /// From the writing assistant: rewrite part of a field, then put it back in place.
    func showForRange(_ text: String, range: NSRange, element: AXUIElement, action: WritingAction) {
        reset(text, source: .range(range))
        targetElement = element
        present()
        run(action)
    }

    func showForSelection() async {
        guard TextInserter.isTrusted else { TextInserter.requestTrust(); return }
        guard let text = await TextInserter.copySelection(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        reset(text, source: .selection)
        present()
    }

    private func reset(_ text: String, source: Source) {
        runTask?.cancel()
        original = text
        result = ""
        busy = false
        action = nil
        showTones = false
        error = nil
        replaced = false
        self.source = source
    }

    func run(_ a: WritingAction) {
        runTask?.cancel()
        action = a
        showTones = false
        result = ""
        error = nil
        busy = true
        hideTask?.cancel()
        resize()
        let text = original
        runTask = Task {
            do {
                let out = try await AISettings.fast.stream(system: a.system, user: text, numCtx: 4096, temperature: 0.2) { partial in
                    WritingBar.shared.result = partial
                }
                if !Task.isCancelled { result = out }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            busy = false
        }
    }

    func replace() {
        guard !result.isEmpty else { return }
        if source == .inserted { TextInserter.selectBackward(original.count) }
        if case .range(let r) = source, let el = targetElement { WritingAssistant.select(el, r) }
        let new = result
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            TextInserter.insert(new)
        }
        replaced = true
        resize()
        scheduleHide(after: 6)
    }

    /// Puts the original text back after a replace.
    func undo() {
        guard replaced else { return }
        TextInserter.selectBackward(result.count)
        let old = original
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { TextInserter.insert(old) }
        replaced = false
        result = ""
        action = nil
        resize()
    }

    func copyResult() { copyToClipboard(result) }

    func toggleTones() {
        showTones.toggle()
        resize()
    }

    func hide() {
        runTask?.cancel()
        hideTask?.cancel()
        panel?.orderOut(nil)
    }

    private func scheduleHide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled && !busy && !hovering && (action == nil || replaced) { hide() }
        }
    }

    private var size: NSSize {
        if action != nil && !replaced { return NSSize(width: 560, height: 250) }
        if showTones { return NSSize(width: 560, height: 104) }
        return NSSize(width: 560, height: 60)
    }

    private func present() {
        if panel == nil {
            let p = ShadowPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = false
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isMovableByWindowBackground = true
            let host = NSHostingView(rootView: WritingBarView().font(.sBody).foregroundStyle(Theme.ink))
            p.contentView = host
            panel = p
        }
        let caret = TextInserter.caretRect()
        let mouse = NSEvent.mouseLocation
        anchor = caret.map { NSPoint(x: $0.minX, y: $0.minY) } ?? NSPoint(x: mouse.x - 40, y: mouse.y - 24)
        resize()
        panel?.orderFrontRegardless()
    }

    private func resize() {
        guard let panel else { return }
        let s = size
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var x = anchor.x - 10
        var top = anchor.y - 8
        if top - s.height < screen.minY { top = anchor.y + 34 + s.height }
        x = min(max(screen.minX + 8, x), screen.maxX - s.width - 8)
        top = min(top, screen.maxY - 4)
        panel.setFrame(NSRect(x: x, y: top - s.height, width: s.width, height: s.height), display: true, animate: panel.isVisible)
    }
}

private struct WritingBarView: View {
    @State private var bar = WritingBar.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar.frame(height: 44)
            if bar.showTones && bar.action == nil {
                HStack(spacing: 6) {
                    Text("Tone").font(.sCaption).foregroundStyle(Theme.muted)
                    ForEach(WritingAction.tones) { t in chip(t.title, icon: nil) { bar.run(t) } }
                    Spacer()
                }
                .padding(.horizontal, 12).frame(height: 44)
            }
            if bar.action != nil && !bar.replaced {
                Hairline()
                resultView
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.16), radius: 14, y: 6)
        .padding(8)
        .onHover { bar.setHovering($0) }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Text("s.").font(.sBodyStrong).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 7).fill(Theme.inv))
            if bar.replaced {
                Label("Replaced", systemImage: "checkmark").font(.sBodySStrong).foregroundStyle(Theme.accentText)
                Spacer()
                chip("Undo", icon: "arrow.uturn.backward") { bar.undo() }
            } else {
                chip("Fix grammar", icon: "checkmark.seal") { bar.run(.grammar) }
                chip("Rephrase", icon: "arrow.triangle.2.circlepath") { bar.run(.rephrase) }
                chip("Tone", icon: "theatermasks", on: bar.showTones) { bar.toggleTones() }
                chip("Shorter", icon: nil) { bar.run(.shorter) }
                chip("Longer", icon: nil) { bar.run(.longer) }
                Spacer(minLength: 0)
            }
            Button { bar.hide() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
    }

    private var resultView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(bar.action?.title ?? "").font(.sCaptionStrong).foregroundStyle(Theme.gray)
                if bar.busy { Spinner(size: 10) }
                Spacer()
            }
            ScrollView {
                Text(bar.error ?? (bar.result.isEmpty ? "Working on it…" : bar.result))
                    .font(.sBodyS).foregroundStyle(bar.error != nil ? Theme.amber : (bar.result.isEmpty ? Theme.muted : Theme.ink))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 6) {
                Button("Back") { bar.action = nil; bar.result = "" }.buttonStyle(.shadowGhostSmall)
                Spacer()
                Button("Copy") { bar.copyResult() }.buttonStyle(.shadowSecondarySmall).disabled(bar.result.isEmpty)
                Button("Try again") { if let a = bar.action { bar.run(a) } }.buttonStyle(.shadowSecondarySmall).disabled(bar.busy)
                Button("Replace") { bar.replace() }.buttonStyle(.shadowPrimarySmall).disabled(bar.busy || bar.result.isEmpty)
            }
        }
        .padding(12)
    }

    private func chip(_ title: String, icon: String?, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).font(.system(size: 10)) }
                Text(title).font(.sCaptionStrong)
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 9).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Theme.soft2 : Theme.soft))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
