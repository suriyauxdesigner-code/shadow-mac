import SwiftUI
import SwiftData
import AppKit

struct DictationView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query(sort: \DictationEntry.createdAt, order: .reverse) private var history: [DictationEntry]
    @Query(sort: \VocabWord.word) private var vocab: [VocabWord]
    @State private var dictation = DictationController.shared
    @State private var speech = SpeechEngine.shared
    @AppStorage("dictationEnabled") private var enabled = true
    @AppStorage("dictationHold") private var hold = false
    @AppStorage("dictationStyle") private var styleRaw = DictationController.Style.clean.rawValue
    @State private var newWord = ""
    @State private var newHeard = ""
    @State private var tryText = ""
    @State private var trusted = TextInserter.isTrusted

    private var words: Int { history.reduce(0) { $0 + $1.words } }
    private var minutesSaved: Int {
        // Typing ~40 wpm vs speaking time actually used.
        let typing = Double(words) / 40
        let speaking = history.reduce(0) { $0 + $1.seconds } / 60
        return max(0, Int(typing - speaking))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "Dictation", subtitle: "Talk instead of typing, in any app. Whisper runs on this Mac; nothing is sent online.")
                HStack(spacing: 12) {
                    StatTile(value: "\(words)", label: "Words dictated", icon: "text.word.spacing")
                    StatTile(value: "\(minutesSaved) min", label: "Time saved", tint: Theme.accentText, icon: "clock")
                    StatTile(value: "\(history.count)", label: "Dictations", icon: "mic")
                }
                if !trusted { accessibilityBanner }
                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 18) {
                        shortcutsCard
                        styleCard
                    }
                    VStack(spacing: 18) {
                        tryCard
                        vocabularyCard
                    }
                }
                historyCard
            }
            .padding(32)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear { trusted = TextInserter.isTrusted }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in trusted = TextInserter.isTrusted }
    }

    private var accessibilityBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "accessibility").foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Allow Shadow in Accessibility to type into other apps").font(.sBodyStrong)
                Text("Without it, dictated text is copied and you press ⌘V. After allowing, you may need to reopen Shadow.").font(.sCaption).foregroundStyle(Theme.gray)
            }
            Spacer()
            Button("Open settings") { Task { await Permissions.request(.accessibility) } }.buttonStyle(.shadowSecondarySmall)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.amberSoft))
    }

    private var shortcutsCard: some View {
        Card("Shortcuts", subtitle: "Work in every app, even when Shadow is in the background.") {
            VStack(spacing: 0) {
                SettingSwitchRow(title: "Dictation anywhere", detail: "Turn the dictation and rewrite shortcuts on or off.", isOn: $enabled)
                Hairline()
                SettingRow(title: "Dictate", detail: hold ? "Hold to talk, release to type." : "Press to start, press again to type.") {
                    ShortcutRecorder(action: .dictate, fallback: .dictateDefault)
                }
                Hairline()
                SettingRow(title: "Rewrite selection", detail: "Select text anywhere, press, and say how to change it.") {
                    ShortcutRecorder(action: .rewrite, fallback: .rewriteDefault)
                }
                Hairline()
                SettingRow(title: "How the dictate key works") {
                    PillTabs(options: [false, true], selection: $hold, title: { $0 ? "Hold to talk" : "Press to toggle" })
                }
            }
        }
        .onChange(of: enabled) { DictationController.shared.registerShortcuts() }
    }

    private var styleCard: some View {
        Card("Writing style", subtitle: "How much Shadow tidies what you say (with the local AI).") {
            VStack(spacing: 8) {
                ForEach(DictationController.Style.allCases) { style in
                    let on = style.rawValue == styleRaw
                    HStack(spacing: 12) {
                        Circle().stroke(on ? Theme.ink : Theme.line2, lineWidth: on ? 5 : 1.5).frame(width: 16, height: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(style.title).font(.sBodyStrong)
                            Text(style.detail).font(.sCaption).foregroundStyle(Theme.gray)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(on ? Theme.soft : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? Theme.line2 : Theme.line, lineWidth: 1))
                    .contentShape(Rectangle())
                    .onTapGesture { styleRaw = style.rawValue }
                }
            }
        }
    }

    private var tryCard: some View {
        Card("Try it here", subtitle: speech.isReady ? "Press the mic and talk." : speech.statusText) {
            VStack(alignment: .leading, spacing: 10) {
                TextEditor(text: $tryText).editorBox(minHeight: 110)
                HStack {
                    Button {
                        dictation.dictateInto { text in tryText += (tryText.isEmpty ? "" : " ") + text }
                    } label: {
                        if case .listening = dictation.phase {
                            Label("Stop", systemImage: "stop.fill")
                        } else if dictation.isActive {
                            HStack(spacing: 6) { Spinner(size: 12, color: Theme.bg); Text("Working…") }
                        } else {
                            Label("Dictate", systemImage: "mic.fill")
                        }
                    }
                    .buttonStyle(.shadowPrimarySmall)
                    if case .listening = dictation.phase { LevelBars(level: dictation.level, count: 12) }
                    Spacer()
                    if !speech.isReady {
                        Button("Get speech model") { Task { await speech.prepare() } }.buttonStyle(.shadowSecondarySmall)
                    }
                }
            }
        }
    }

    private var vocabularyCard: some View {
        Card("Your words", subtitle: "Names and terms Whisper should spell your way (e.g. Lune, Pulse, Figma).") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("Word", text: $newWord).textFieldStyle(.shadow)
                    TextField("Often heard as (optional)", text: $newHeard).textFieldStyle(.shadow)
                    Button("Add") { addWord() }.buttonStyle(.shadowSecondarySmall)
                        .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                FlowLayout(spacing: 6) {
                    ForEach(vocab) { w in
                        HStack(spacing: 5) {
                            Text(w.word).font(.sCaptionStrong)
                            if !w.heardAs.isEmpty { Text("← \(w.heardAs)").font(.sCaption).foregroundStyle(Theme.muted) }
                            Button { context.delete(w); try? context.save() } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                                .buttonStyle(.plain).foregroundStyle(Theme.muted)
                        }
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(Capsule().fill(Theme.soft))
                    }
                }
            }
        }
    }

    private var historyCard: some View {
        Card("Recent dictations", trailing: {
            if !history.isEmpty {
                Button("Clear") {
                    overlay?.confirm("Clear dictation history?", message: "Removes the saved text of past dictations from Shadow.", confirmTitle: "Clear", destructive: true) {
                        history.forEach { context.delete($0) }
                        try? context.save()
                    }
                }
                .buttonStyle(.shadowGhostSmall)
            }
        }) {
            if history.isEmpty {
                Text("Nothing yet. Press \(Shortcut.load(HotKeyCenter.Action.dictate.defaultsKey, default: .dictateDefault)?.display ?? "the shortcut") in any app and start talking.")
                    .font(.sBodyS).foregroundStyle(Theme.gray)
            }
            VStack(spacing: 0) {
                ForEach(history.prefix(30)) { e in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: e.mode == "rewrite" ? "wand.and.stars" : "mic").font(.system(size: 12)).foregroundStyle(Theme.gray)
                            .frame(width: 28, height: 28).background(Circle().fill(Theme.soft))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.text).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(3).textSelection(.enabled)
                            Text("\(e.appName.isEmpty ? "Shadow" : e.appName) · \(e.createdAt.formatted(.relative(presentation: .named))) · \(e.words) words")
                                .font(.sCaption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        RoundIconButton(icon: "doc.on.doc", help: "Copy") {
                            copyToClipboard(e.text)
                            overlay?.showToast("Copied")
                        }
                    }
                    .padding(.vertical, 10)
                    Hairline()
                }
            }
        }
    }

    private func addWord() {
        let w = newWord.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return }
        context.insert(VocabWord(word: w, heardAs: newHeard.trimmingCharacters(in: .whitespaces)))
        try? context.save()
        newWord = ""
        newHeard = ""
    }
}

/// Click, then press the keys you want. Saved and registered right away.
struct ShortcutRecorder: View {
    let action: HotKeyCenter.Action
    let fallback: Shortcut
    @State private var shortcut: Shortcut?
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            Text(recording ? "Press keys…" : (shortcut?.display ?? "Off"))
                .font(.sBodySStrong)
                .foregroundStyle(recording ? Theme.accentText : (shortcut == nil ? Theme.muted : Theme.ink))
                .frame(minWidth: 90)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 10).fill(recording ? Theme.accentSoft : (hover ? Theme.soft : Theme.bg)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(recording ? Theme.accent : Theme.line, lineWidth: 1))
                .contentShape(Rectangle())
                .onHover { hover = $0 }
                .onTapGesture { recording ? stopRecording() : startRecording() }
            Menu {
                Button("Reset to \(fallback.display)") { save(fallback) }
                Button("Turn off") { save(nil) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.gray)
                    .frame(width: 26, height: 32)
            }
        }
        .onAppear { shortcut = Shortcut.load(action.defaultsKey, default: fallback) }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                MainActor.assumeIsolated { stopRecording() }
                return nil
            }
            if let s = Shortcut.from(event: event) {
                MainActor.assumeIsolated {
                    save(s)
                    stopRecording()
                }
                return nil
            }
            return nil
        }
    }

    private func stopRecording() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func save(_ s: Shortcut?) {
        shortcut = s
        Shortcut.save(s, key: action.defaultsKey)
        DictationController.shared.registerShortcuts()
    }
}
