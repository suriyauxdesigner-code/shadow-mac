import SwiftUI

/// Writing tools → "Grammar & tone": check grammar with fixes you accept one by one,
/// or rephrase, change tone, shorten, expand and summarize.
struct TextEditorTool: View {
    @AppStorage("editorToolText") private var text = ""
    @State private var fixes: [GrammarFix] = []
    @State private var checked = false
    @State private var busy = false
    @State private var output = ""
    @State private var action: WritingAction?
    @State private var error: String?

    struct GrammarFix: Identifiable, Hashable, Decodable {
        var id = UUID()
        var original: String
        var replacement: String
        var reason: String
        var status = "open"   // open, accepted, rejected
        enum CodingKeys: String, CodingKey { case original, replacement, reason }
    }
    private struct GrammarReply: Decodable { var fixes: [GrammarFix]? }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Card("Your text", subtitle: "Paste or type. Shadow never sends it anywhere.", trailing: {
                Text("\(text.split(whereSeparator: \.isWhitespace).count) words").font(.sCaption).foregroundStyle(Theme.muted)
            }) {
                TextEditor(text: $text).editorBox(minHeight: 320)
                    .onChange(of: text) { checked = false }
                FlowLayout(spacing: 8) {
                    Button { checkGrammar() } label: { Label("Check grammar", systemImage: "checkmark.seal") }.buttonStyle(.shadowPrimarySmall)
                    ForEach([WritingAction.rephrase, .shorter, .longer, .summarize]) { a in
                        Button { run(a) } label: { Label(a.title, systemImage: a.icon) }.buttonStyle(.shadowSecondarySmall)
                    }
                }
                HStack(spacing: 8) {
                    Text("Tone").font(.sCaption).foregroundStyle(Theme.muted)
                    ForEach(WritingAction.tones) { t in
                        Button(t.title) { run(t) }.buttonStyle(.shadowGhostSmall)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            Card(rightTitle, subtitle: rightSubtitle) {
                if let error { Text(error).font(.sBodyS).foregroundStyle(Theme.amber) }
                if busy && output.isEmpty && fixes.isEmpty {
                    HStack(spacing: 8) { Spinner(size: 12); Text("Working on it…").font(.sBodyS).foregroundStyle(Theme.gray) }
                }
                if action != nil {
                    resultPane
                } else if checked {
                    fixesPane
                } else if !busy {
                    Text("Pick an action on the left. Grammar fixes show one by one so you choose what to keep; rewrites appear here as they’re written.")
                        .font(.sBodyS).foregroundStyle(Theme.gray)
                }
            }
            .frame(width: 420)
        }
    }

    private var rightTitle: String { action?.title ?? (checked ? "Grammar" : "Result") }
    private var rightSubtitle: String? {
        if checked && action == nil {
            let open = fixes.filter { $0.status == "open" }.count
            return fixes.isEmpty ? nil : "\(fixes.count) suggestion\(fixes.count == 1 ? "" : "s") · \(open) to review"
        }
        return nil
    }

    private var fixesPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            if fixes.isEmpty {
                Label("No problems found.", systemImage: "checkmark.circle.fill").font(.sBodySStrong).foregroundStyle(Theme.accentText)
            } else {
                HStack {
                    Button("Accept all") { for f in fixes where f.status == "open" { accept(f) } }.buttonStyle(.shadowSecondarySmall)
                    Spacer()
                }
            }
            ForEach(fixes) { f in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(f.original).font(.sBodyS).strikethrough().foregroundStyle(Theme.redText)
                        Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(Theme.muted)
                        Text(f.replacement).font(.sBodySStrong).foregroundStyle(Theme.accentText)
                    }
                    if !f.reason.isEmpty { Text(f.reason).font(.sCaption).foregroundStyle(Theme.gray) }
                    HStack(spacing: 8) {
                        switch f.status {
                        case "accepted": Pill(text: "Accepted", color: Theme.accentText)
                        case "rejected": Pill(text: "Ignored", color: Theme.gray)
                        default:
                            Button("Accept") { accept(f) }.buttonStyle(.shadowPrimarySmall)
                            Button("Ignore") { setStatus(f, "rejected") }.buttonStyle(.shadowGhostSmall)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
            }
        }
    }

    private var resultPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(output.isEmpty ? " " : output).font(.sBody).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
            HStack(spacing: 8) {
                Button("Use this") { text = output; action = nil; output = "" }.buttonStyle(.shadowPrimarySmall).disabled(busy || output.isEmpty)
                Button("Copy") { copyToClipboard(output) }.buttonStyle(.shadowSecondarySmall).disabled(output.isEmpty)
                Button("Try again") { if let a = action { run(a) } }.buttonStyle(.shadowGhostSmall).disabled(busy)
                Spacer()
                if busy { Spinner(size: 11) }
            }
        }
    }

    private func setStatus(_ f: GrammarFix, _ s: String) {
        if let i = fixes.firstIndex(where: { $0.id == f.id }) { fixes[i].status = s }
    }

    private func accept(_ f: GrammarFix) {
        if let r = text.range(of: f.original) {
            text.replaceSubrange(r, with: f.replacement)
            setStatus(f, "accepted")
            checked = true
        } else {
            setStatus(f, "rejected")
        }
    }

    private func checkGrammar() {
        let input = text
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        action = nil; output = ""; error = nil; fixes = []; busy = true
        Task {
            do {
                let reply = try await AISettings.fast.json(GrammarReply.self, system: Prompts.grammarSystem, user: input, numCtx: 8192)
                // Keep only fixes whose original text is really in the text (word for word).
                fixes = (reply.fixes ?? []).filter { !$0.original.isEmpty && $0.original != $0.replacement && input.contains($0.original) }
                checked = true
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    private func run(_ a: WritingAction) {
        let input = text
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        action = a; output = ""; error = nil; checked = false; busy = true
        Task {
            do {
                output = try await AISettings.fast.stream(system: a.system, user: input, numCtx: 8192, temperature: 0.3) { partial in
                    output = partial
                }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
