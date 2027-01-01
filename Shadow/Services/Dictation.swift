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
    /// Live: what the last pass heard after the committed point (buffer time), and where committed words end.
    private var liveHyp: [SpeechWord] = []
    private var committedUntil: Double = 0
    private var lastRunSamples = 0
    private var typedKeys: [String] = []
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

    /// Start or finish dictation into the front app (menu bar "Dictate").
    func toggle() {
        if case .listening = phase { finish() } else if !isActive { start(rewrite: false) }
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
            liveHyp = []
            typedKeys = []
            committedUntil = 0
            lastRunSamples = 0
            // Live typing needs Accessibility. Without it, dictate normally and leave the text on the clipboard.
            liveActive = !rewrite && noteTarget == nil && Self.live && TextInserter.isTrusted
            if liveActive {
                rec.fileSink?.keepLive = true
                liveTimer?.invalidate()
                liveTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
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

    /// Live typing, "local agreement" style: the growing audio is transcribed again and again, and a word
    /// is typed only once two passes in a row agree on it. Typed audio is dropped so each pass stays short,
    /// which keeps up with fast speech. Words at the moving edge are never typed from a single guess.
    private func liveTick() {
        guard liveActive, let rec = recorder else { return }
        liveSamples.append(contentsOf: rec.fileSink?.takeLive() ?? [])
        guard SpeechEngine.shared.isReady, !liveBusy,
              liveSamples.count > 16000,                                     // at least 1 s
              liveSamples.count - lastRunSamples > 16000 / 2 else { return }  // 0.5 s new audio since last pass
        liveBusy = true
        lastRunSamples = liveSamples.count
        let samples = liveSamples
        Task {
            defer { liveBusy = false }
            guard liveActive, let words = try? await SpeechEngine.shared.transcribeWords(samples: samples) else { return }
            let total = Double(samples.count) / 16000
            // Only words after what's already typed (with a little overlap for timing wobble).
            var fresh = words.filter { $0.end > committedUntil + 0.08 }
            if let last = typedKeys.last, let first = fresh.first, first.key == last, first.start < committedUntil + 0.4 {
                fresh.removeFirst()
            }
            let paused = Self.rms(Array(samples.suffix(12800))) < 0.006        // ~0.8 s of quiet
            var agreed = 0
            while agreed < min(fresh.count, liveHyp.count), fresh[agreed].key == liveHyp[agreed].key { agreed += 1 }
            // Never type the last word while still talking: it's often cut in half.
            if paused || total > 24 { agreed = fresh.count } else { agreed = min(agreed, max(0, fresh.count - 1)) }
            if agreed > 0 {
                let batch = Array(fresh.prefix(agreed))
                commit(batch.map(\.text).joined(separator: " "))
                committedUntil = batch[batch.count - 1].end
                typedKeys.append(contentsOf: batch.map(\.key))
                fresh.removeFirst(agreed)
            }
            liveHyp = fresh
            // Keep the buffer short: drop audio that's already typed once it's more than a few seconds.
            if committedUntil > 4, liveSamples.count > 16000 * 8 {
                let cut = min(liveSamples.count, Int((committedUntil - 0.2) * 16000))
                liveSamples.removeFirst(cut)
                lastRunSamples = max(0, lastRunSamples - cut)
                let shift = Double(cut) / 16000
                committedUntil -= shift
                liveHyp = liveHyp.map { SpeechWord(text: $0.text, start: $0.start - shift, end: $0.end - shift) }
            }
            let pending = fresh.map(\.text).joined(separator: " ")
            liveText = (String(typed.suffix(60)) + (pending.isEmpty ? "" : " " + pending)).trimmingCharacters(in: .whitespaces)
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
        recorder.stop()
        self.recorder = nil
        levelTimer?.invalidate()
        HotKeyCenter.shared.unregister(.cancel)
        let seconds = Date().timeIntervalSince(startedAt ?? Date())
        phase = .transcribing
        Task {
            while liveBusy { try? await Task.sleep(for: .milliseconds(100)) }
            liveActive = false
            liveSamples = []
            liveHyp = []
            let words = (try? container?.mainContext.fetch(FetchDescriptor<VocabWord>())) ?? []
            // Second pass over the whole recording: full context, your word list, silence skipped.
            // This is the accurate version; the live text was a preview.
            var full = ""
            if seconds > 0.4, let segs = try? await SpeechEngine.shared.transcribe(tempURL, vocabulary: words.map(\.word)) {
                full = Self.applyVocabulary(segs.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines), words: words)
            }
            let live = typed.trimmingCharacters(in: .whitespaces)
            if full.isEmpty { full = live }
            var output = full
            if !full.isEmpty && Self.style != .asSpoken && Self.tidyAfter {
                phase = .polishing
                let system = Self.style == .polished ? Prompts.formalDictationSystem : Prompts.dictationSystem
                if let polished = try? await AISettings.fast.chat(system: system, user: full, json: false, numCtx: 4096) {
                    let p = Self.stripWrapper(polished)
                    if Self.keepsWords(original: full, polished: p) { output = Self.applyVocabulary(p, words: words) }
                }
            }
            if !output.isEmpty && TextInserter.isTrusted && output != live {
                if !typed.isEmpty {
                    TextInserter.selectBackward(typed.count)
                    try? await Task.sleep(for: .milliseconds(80))
                }
                TextInserter.insert(output)
            }
            if output.isEmpty {
                phase = .failed("Didn’t catch anything. Try again a little closer to the mic.")
            } else if !TextInserter.isTrusted {
                // Accessibility is off: keep the words safe on the clipboard.
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(output, forType: .string)
                phase = .done("Copied — press ⌘V to paste. (Allow Shadow in Accessibility to type it for you.)")
            } else {
                phase = .done(output)
            }
            if !output.isEmpty, let context = container?.mainContext {
                context.insert(DictationEntry(text: output, raw: full, mode: "dictate", appName: targetApp, seconds: seconds))
                try? context.save()
            }
            liveText = ""
            typed = ""
            typedKeys = []
            committedUntil = 0
            scheduleHide()
        }
    }

    /// Removes quotes or a "Here is…:" line some models wrap around the answer.
    static func stripWrapper(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = t.split(separator: "\n", maxSplits: 1).first, first.lowercased().hasPrefix("here"), first.hasSuffix(":") {
            t = String(t.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if t.count > 1, t.hasPrefix("\""), t.hasSuffix("\"") { t = String(t.dropFirst().dropLast()) }
        return t
    }

    /// The tidy step may fix punctuation, drop fillers and correct a few mis-heard words — never add content.
    /// Rejects a rewrite that brings in new words or grows the text; the plain transcript is used instead.
    static func keepsWords(original: String, polished: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
        }
        let a = words(original), b = words(polished)
        guard !b.isEmpty else { return false }
        if b.count > a.count + max(2, a.count / 10) { return false }   // grew
        if b.count < a.count / 2 { return false }                     // cut too much
        let known = Set(a)
        let small: Set<String> = ["a", "an", "the", "i", "i'm", "it's", "is", "are", "was", "to", "of", "and", "in", "on",
                                  "it", "that", "we", "you", "be", "will", "would", "can", "for", "with"]
        let added = b.filter { !known.contains($0) && !small.contains($0) }
        return added.count <= max(2, a.count / 12)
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
                    if let polished = try? await AISettings.fast.chat(system: system, user: raw, json: false, numCtx: 4096) {
                        let p = Self.stripWrapper(polished)
                        if Self.keepsWords(original: raw, polished: p) { output = Self.applyVocabulary(p, words: words) }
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
