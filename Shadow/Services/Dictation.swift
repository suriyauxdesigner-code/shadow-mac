import Foundation
import AppKit
import SwiftData

/// Dictation anywhere: press the shortcut, speak, and the text is typed into the app in front.
/// Rewrite mode: select text anywhere, press the rewrite shortcut and say how to change it.
@MainActor
@Observable
final class DictationController {
    static let shared = DictationController()

    enum Phase: Equatable {
        case idle
        case listening(rewrite: Bool)
        case transcribing
        case polishing
        case done(String)
        case failed(String)
    }

    enum Style: String, CaseIterable, Identifiable {
        case asSpoken, clean, polished
        var id: String { rawValue }
        var title: String {
            switch self {
            case .asSpoken: return "As spoken"
            case .clean: return "Clean up"
            case .polished: return "Polished"
            }
        }
        var detail: String {
            switch self {
            case .asSpoken: return "Exactly what Whisper heard, with your word list applied."
            case .clean: return "Removes ums and false starts, fixes punctuation."
            case .polished: return "Turns speech into clear written English for work messages."
            }
        }
    }

    private(set) var phase: Phase = .idle
    private(set) var level: Float = 0
    private(set) var startedAt: Date?
    private var recorder: MicRecorder?
    private var levelTimer: Timer?
    private var selection: String?
    private var targetApp = ""
    private var noteTarget: ((String) -> Void)?
    var container: ModelContainer?

    // Live ("type as I speak")
    private(set) var liveText = ""
    private var liveActive = false
    private var liveTimer: Timer?
    private var liveSamples: [Float] = []
    private var liveBusy = false
    private var typed = ""
    static var live: Bool { UserDefaults.standard.object(forKey: "dictationLive") as? Bool ?? true }
    static var tidyAfter: Bool { UserDefaults.standard.object(forKey: "dictationTidyAfter") as? Bool ?? true }

    var isListening: Bool {
        switch phase {
        case .listening: return true
        default: return false
        }
    }

    var isActive: Bool {
        switch phase {
        case .listening, .transcribing, .polishing: return true
        default: return false
        }
    }

    static var holdToTalk: Bool { UserDefaults.standard.object(forKey: "dictationHold") as? Bool ?? false }
    static var style: Style { Style(rawValue: UserDefaults.standard.string(forKey: "dictationStyle") ?? "") ?? .clean }
    static var enabled: Bool { UserDefaults.standard.object(forKey: "dictationEnabled") as? Bool ?? true }

    // MARK: Shortcuts

    func registerShortcuts() {
        let center = HotKeyCenter.shared
        center.register(.dictate, shortcut: Self.enabled ? Shortcut.load(HotKeyCenter.Action.dictate.defaultsKey, default: .dictateDefault) : nil) { pressed in
            MainActor.assumeIsolated { DictationController.shared.dictateKey(pressed: pressed) }
        }
        center.register(.rewrite, shortcut: Self.enabled ? Shortcut.load(HotKeyCenter.Action.rewrite.defaultsKey, default: .rewriteDefault) : nil) { pressed in
            MainActor.assumeIsolated { if pressed { DictationController.shared.rewriteKey() } }
        }
        center.register(.capture, shortcut: Shortcut.load(HotKeyCenter.Action.capture.defaultsKey, default: .captureDefault)) { pressed in
            MainActor.assumeIsolated { if pressed { FloatingPanels.shared.toggleQuickCapture() } }
        }
        center.register(.writingBar, shortcut: Shortcut.load(HotKeyCenter.Action.writingBar.defaultsKey, default: .writingDefault)) { pressed in
            MainActor.assumeIsolated { if pressed { Task { await WritingBar.shared.showForSelection() } } }
        }
        center.register(.meeting, shortcut: Shortcut.load(HotKeyCenter.Action.meeting.defaultsKey, default: .meetingDefault)) { pressed in
            MainActor.assumeIsolated {
                guard pressed else { return }
                let rec = MeetingRecorder.shared
                Task {
                    if rec.isRecording { await rec.stop() } else { await rec.start() }
                }
            }
        }
    }

    private func dictateKey(pressed: Bool) {
        if Self.holdToTalk {
            if pressed, !isActive { start(rewrite: false) }
            if !pressed, case .listening = phase { finish() }
        } else if pressed {
            if case .listening = phase { finish() } else if !isActive { start(rewrite: false) }
        }
    }

    private func rewriteKey() {
        if case .listening(rewrite: true) = phase { finish(); return }
        guard !isActive else { return }
        Task {
            guard TextInserter.isTrusted else {
                TextInserter.requestTrust()
                phase = .failed("Allow Shadow in Accessibility to rewrite selected text.")
                FloatingPanels.shared.showDictationHUD()
                scheduleHide()
                return
            }
            selection = await TextInserter.copySelection()
            guard let s = selection, !s.isEmpty else {
                phase = .failed("Select some text first, then press the rewrite shortcut.")
                FloatingPanels.shared.showDictationHUD()
                scheduleHide()
                return
            }
            start(rewrite: true)
        }
    }

    /// Dictate straight into a note inside Shadow.
    func dictateInto(_ handler: @escaping (String) -> Void) {
        if case .listening = phase { finish(); return }
        guard !isActive else { return }
        noteTarget = handler
        start(rewrite: false)
    }

    func cancel() {
        liveTimer?.invalidate()
        liveActive = false
        recorder?.stop()
        recorder = nil
        levelTimer?.invalidate()
        noteTarget = nil
        HotKeyCenter.shared.unregister(.cancel)
        phase = .idle
        FloatingPanels.shared.hideDictationHUD()
    }

    // MARK: Flow

    private var tempURL: URL { FileManager.default.temporaryDirectory.appendingPathComponent("shadow-dictation.wav") }

    private func start(rewrite: Bool) {
        Task {
            guard await MicRecorder.requestAccess() else {
                phase = .failed("Shadow needs microphone access (System Settings → Privacy & Security → Microphone).")
                FloatingPanels.shared.showDictationHUD()
                scheduleHide()
                return
            }
            targetApp = TextInserter.frontAppName
            let rec = MicRecorder()
            do {
                try rec.start(to: tempURL)
            } catch {
                phase = .failed(error.localizedDescription)
                return
            }
            recorder = rec
            startedAt = Date()
            phase = .listening(rewrite: rewrite)
            liveText = ""
            typed = ""
            liveSamples = []
            // Live typing needs Accessibility. Without it, dictate normally and leave the text on the clipboard.
            liveActive = !rewrite && noteTarget == nil && Self.live && TextInserter.isTrusted
            if liveActive {
                rec.fileSink?.keepLive = true
                liveTimer?.invalidate()
                liveTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: true) { _ in
                    MainActor.assumeIsolated { DictationController.shared.liveTick() }
                }
            }
            if noteTarget == nil { FloatingPanels.shared.showDictationHUD() }
            levelTimer?.invalidate()
            levelTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let c = DictationController.shared
                    c.level = c.recorder?.level ?? 0
                    if let s = c.startedAt, Date().timeIntervalSince(s) > 300 { c.finish() }
                }
            }
            HotKeyCenter.shared.register(.cancel, shortcut: Shortcut(keyCode: 53, modifiers: 0)) { pressed in
                MainActor.assumeIsolated { if pressed { DictationController.shared.cancel() } }
            }
            Task { await SpeechEngine.shared.prepare() }
        }
    }

    // MARK: Live typing

    private func liveTick() {
        guard liveActive, let rec = recorder else { return }
        liveSamples.append(contentsOf: rec.fileSink?.takeLive() ?? [])
        guard SpeechEngine.shared.isReady, !liveBusy, liveSamples.count > 16000 * 3 / 2 else { return }
        liveBusy = true
        let samples = liveSamples
        Task {
            defer { liveBusy = false }
            guard liveActive, let segs = try? await SpeechEngine.shared.transcribe(samples: samples), !segs.isEmpty else { return }
            let total = Double(samples.count) / 16000
            let pause = Self.rms(Array(samples.suffix(12800))) < 0.006
            // Phrases that ended a while ago won't change any more: type them now.
            var stable = segs.filter { $0.end < total - 1.4 }
            if pause { stable = segs }
            if stable.count == segs.count && !pause, stable.count > 0 { stable.removeLast() }
            if let last = stable.last {
                commit(stable.map(\.text).joined(separator: " "))
                let cut = min(samples.count, Int(last.end * 16000))
                liveSamples.removeFirst(min(cut, liveSamples.count))
            }
            let pending = segs.filter { s in !stable.contains { $0.start == s.start } }.map(\.text).joined(separator: " ")
            liveText = (typed.suffix(60) + (pending.isEmpty ? "" : " " + pending)).trimmingCharacters(in: .whitespaces)
        }
    }

    private func commit(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let words = (try? container?.mainContext.fetch(FetchDescriptor<VocabWord>())) ?? []
        text = Self.applyVocabulary(text, words: words)
        if typed.isEmpty { text = text.prefix(1).uppercased() + text.dropFirst() }
        let chunk = (typed.isEmpty || typed.hasSuffix(" ") ? "" : " ") + text
        TextInserter.type(chunk)
        typed += chunk
    }

    private static func rms(_ s: [Float]) -> Float {
        guard !s.isEmpty else { return 0 }
        var sum: Float = 0
        for v in s { sum += v * v }
        return sqrt(sum / Float(s.count))
    }

    private func finishLive() {
        guard let recorder else { return }
        liveTimer?.invalidate()
        liveSamples.append(contentsOf: recorder.fileSink?.takeLive() ?? [])
        recorder.stop()
        self.recorder = nil
        levelTimer?.invalidate()
        HotKeyCenter.shared.unregister(.cancel)
        let seconds = Date().timeIntervalSince(startedAt ?? Date())
        phase = .transcribing
        Task {
            while liveBusy { try? await Task.sleep(for: .milliseconds(100)) }
            liveActive = false
            if liveSamples.count > 8000, let segs = try? await SpeechEngine.shared.transcribe(samples: liveSamples) {
                commit(segs.map(\.text).joined(separator: " "))
            }
            liveSamples = []
            var output = typed
            if !typed.isEmpty && Self.style != .asSpoken && Self.tidyAfter {
                phase = .polishing
                let system = Self.style == .polished ? Prompts.formalDictationSystem : Prompts.dictationSystem
                if let polished = try? await AISettings.fast.chat(system: system, user: typed, json: false, numCtx: 4096),
                   !polished.isEmpty, polished != typed.trimmingCharacters(in: .whitespaces) {
                    let words = (try? container?.mainContext.fetch(FetchDescriptor<VocabWord>())) ?? []
                    let fixed = Self.applyVocabulary(polished, words: words)
                    TextInserter.selectBackward(typed.count)
                    try? await Task.sleep(for: .milliseconds(80))
                    TextInserter.insert(fixed)
                    output = fixed
                }
            }
            if output.isEmpty {
                phase = .failed("Didn’t catch anything. Try again a little closer to the mic.")
            } else if !TextInserter.isTrusted {
                // Accessibility was switched off mid-way: keep the words safe on the clipboard.
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(output, forType: .string)
                phase = .done("Copied — press ⌘V to paste. (Allow Shadow in Accessibility to type it for you.)")
            } else {
                phase = .done(output)
            }
            if !output.isEmpty, let context = container?.mainContext {
                context.insert(DictationEntry(text: output, raw: typed, mode: "dictate", appName: targetApp, seconds: seconds))
                try? context.save()
            }
            liveText = ""
            typed = ""
            scheduleHide()
        }
    }

    private func finish() {
        if liveActive, case .listening = phase { finishLive(); return }
        guard case .listening(let rewrite) = phase, let recorder else { return }
        recorder.stop()
        self.recorder = nil
        levelTimer?.invalidate()
        HotKeyCenter.shared.unregister(.cancel)
        let seconds = Date().timeIntervalSince(startedAt ?? Date())
        phase = .transcribing
        Task {
            do {
                guard seconds > 0.4 else { cancel(); return }
                let context = container?.mainContext
                let wasNote = noteTarget != nil
                var words: [VocabWord] = []
                if let context, let found = try? context.fetch(FetchDescriptor<VocabWord>()) { words = found }
                let segments = try await SpeechEngine.shared.transcribe(tempURL, vocabulary: words.map(\.word))
                var raw = segments.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                raw = Self.applyVocabulary(raw, words: words)
                guard !raw.isEmpty else {
                    phase = .failed("Didn’t catch that. Try again a little closer to the mic.")
                    scheduleHide()
                    return
                }
                var output = raw
                if rewrite, let selected = selection {
                    phase = .polishing
                    output = try await AISettings.fast.chat(system: Prompts.rewriteSystem,
                                                             user: "Instruction: \(raw)\n\nText:\n\(selected)", json: false, numCtx: 8192)
                } else if Self.style != .asSpoken {
                    phase = .polishing
                    let system = Self.style == .polished ? Prompts.formalDictationSystem : Prompts.dictationSystem
                    if let polished = try? await AISettings.fast.chat(system: system, user: raw, json: false, numCtx: 4096),
                       !polished.isEmpty {
                        output = Self.applyVocabulary(polished, words: words)
                    }
                }
                if let target = noteTarget {
                    target(output)
                    noteTarget = nil
                    phase = .idle
                } else {
                    let typed = TextInserter.insert(output)
                    phase = .done(typed ? output : "Copied — press ⌘V to paste. (Allow Shadow in Accessibility to type it for you.)")
                    if !typed { TextInserter.requestTrust() }
                    scheduleHide()
                    if typed && !rewrite && WritingBar.afterDictation {
                        let inserted = output
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(900))
                            WritingBar.shared.showAfterInsert(inserted)
                        }
                    }
                }
                if let context {
                    context.insert(DictationEntry(text: output, raw: raw, mode: rewrite ? "rewrite" : (wasNote ? "note" : "dictate"),
                                                  appName: targetApp, seconds: seconds))
                    try? context.save()
                }
            } catch {
                noteTarget = nil
                phase = .failed(error.localizedDescription)
                scheduleHide()
            }
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    private func scheduleHide() {
        Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if !isActive {
                phase = .idle
                FloatingPanels.shared.hideDictationHUD()
            }
        }
    }

    /// Your word list: fixes spellings ("heard as" → word) and casing of names.
    static func applyVocabulary(_ text: String, words: [VocabWord]) -> String {
        var t = text
        for w in words {
            let word = w.word.trimmingCharacters(in: .whitespaces)
            guard !word.isEmpty else { continue }
            var variants = w.heardAs.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            variants.append(word)
            for v in variants {
                let pattern = "\\b" + NSRegularExpression.escapedPattern(for: v) + "\\b"
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    t = regex.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t),
                                                       withTemplate: NSRegularExpression.escapedTemplate(for: word))
                }
            }
        }
        return t
    }
}
