import SwiftUI
import SwiftData

struct AskView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query(sort: \AskEntry.createdAt, order: .reverse) private var history: [AskEntry]
    @State private var indexer = Indexer.shared
    @State private var question = ""
    @State private var busy = false
    @State private var error: String?
    @State private var scope = "Everything"
    @State private var currentID: UUID?
    @FocusState private var focused: Bool

    private let scopes = ["Everything", "Documents", "Meetings", "Notes", "Decisions"]
    private var entries: [AskEntry] { history.filter { $0.spaceRaw == space.rawValue } }
    private var current: AskEntry? { entries.first { $0.id == currentID } }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    PageHeader(title: "Ask", subtitle: "Find anything from your meetings, decisions, commitments and documents. Press Return for a written answer with sources you can check.")
                    askBox
                    if !busy && question.trimmingCharacters(in: .whitespaces).count >= 2 {
                        InstantSearch(query: question, scope: scope)
                    }
                    if busy {
                        HStack(spacing: 12) {
                            Spinner(size: 14)
                            Text(indexer.phase == .ready || indexer.phase == .idle ? "Reading your sources…" : indexer.statusText)
                                .font(.sBodyS).foregroundStyle(Theme.gray)
                        }
                    }
                    if let error { ErrorBanner(message: error) { self.error = nil } }
                    if !question.isEmpty && !busy {
                        EmptyView()
                    } else if let entry = current ?? (busy ? nil : entries.first) {
                        AnswerCard(entry: entry)
                    } else if !busy {
                        suggestions
                    }
                }
                .padding(32)
                .frame(maxWidth: 960, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            Rectangle().fill(Theme.line).frame(width: 1)
            historyPanel.frame(width: 290)
        }
        .onAppear { focused = true }
        .navActions(seed: { text in
            question = text
            Task { await run() }
        })
    }

    private var askBox: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sparkle.magnifyingglass").font(.system(size: 16)).foregroundStyle(Theme.accentText).padding(.top, 4)
                TextField("Search or ask about your work…", text: $question, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.sTitleM)
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit { Task { await run() } }
                Button { Task { await run() } } label: { Label("Answer", systemImage: "arrow.up") }
                    .buttonStyle(.shadowPrimarySmall)
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || busy)
            }
            HStack(spacing: 12) {
                PillTabs(options: scopes, selection: $scope, title: { $0 })
                Spacer()
                indexStatus
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    @ViewBuilder private var indexStatus: some View {
        switch indexer.phase {
        case .preparing(let f):
            Text("Search model \(Int(f * 100))%").font(.sCaption).foregroundStyle(Theme.muted)
        case .indexing(let d, let t):
            HStack(spacing: 8) { Spinner(size: 10); Text("Indexing \(d)/\(t)").font(.sCaption).foregroundStyle(Theme.muted) }
        case .failed:
            Button("Index paused · retry") { Task { await indexer.refresh(context: context) } }
                .buttonStyle(.plain).font(.sCaption).foregroundStyle(Theme.amber)
        case .ready:
            Label("Index up to date", systemImage: "checkmark.circle").font(.sCaption).foregroundStyle(Theme.muted)
        case .idle:
            Button("Build search index") { Task { await indexer.refresh(context: context) } }
                .buttonStyle(.plain).font(.sCaption).foregroundStyle(Theme.blue)
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Try asking").font(.sCaptionStrong).foregroundStyle(Theme.muted)
            ForEach(["What did we decide about the onboarding flow?",
                     "Which requirements are still unclear in the latest PRD?",
                     "What did I promise to deliver in last week’s meetings?",
                     "Why did we change the pricing screen?"], id: \.self) { s in
                HoverRow(height: 40) {
                    HStack {
                        Image(systemName: "text.bubble").font(.system(size: 12)).foregroundStyle(Theme.gray)
                        Text(s).font(.sBodyS).foregroundStyle(Theme.ink)
                        Spacer()
                    }
                } action: {
                    question = s
                    Task { await run() }
                }
                .background(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
            }
        }
    }

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("History").font(.sBodyStrong)
                Spacer()
                if !entries.isEmpty {
                    Button("Clear") {
                        overlay?.confirm("Clear Ask history?", message: "Removes past questions and answers. Your sources are not touched.", confirmTitle: "Clear", destructive: true) {
                            entries.forEach { context.delete($0) }
                            try? context.save()
                            currentID = nil
                        }
                    }
                    .buttonStyle(.shadowGhostSmall)
                }
            }
            .padding(16)
            Hairline()
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(entries) { e in
                        HoverRow(selected: e.id == (current ?? entries.first)?.id, height: 52) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(e.question).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(2)
                                Text(e.createdAt.formatted(.relative(presentation: .named))).font(.sCaption).foregroundStyle(Theme.muted)
                            }
                            .padding(.vertical, 8)
                        } action: { currentID = e.id }
                    }
                }
                .padding(12)
            }
        }
        .background(Theme.bg)
    }

    private func run() async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        busy = true
        error = nil
        currentID = nil
        let kinds: Set<String>?
        switch scope {
        case "Documents": kinds = ["document"]
        case "Meetings": kinds = ["meeting"]
        case "Notes": kinds = ["note"]
        case "Decisions": kinds = ["decision"]
        default: kinds = nil
        }
        do {
            let entry = try await AskService.ask(q, space: space, kinds: kinds, context: context)
            currentID = entry.id
            question = ""
        } catch {
            self.error = error.localizedDescription
        }
        busy = false
    }
}

struct AnswerCard: View {
    let entry: AskEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(entry.question).font(.sTitleL).foregroundStyle(Theme.ink)
            if entry.notFound {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "questionmark.circle").foregroundStyle(Theme.amber)
                    Text(entry.answer.isEmpty ? "Your sources don’t say." : entry.answer).font(.sBody).foregroundStyle(Theme.ink)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.amberSoft))
            } else {
                Text(entry.answer).font(.sBody).foregroundStyle(Theme.ink).lineSpacing(4).textSelection(.enabled)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
            }
            let cites = entry.citations
            if !cites.isEmpty {
                Text("Sources").font(.sCaptionStrong).foregroundStyle(Theme.muted)
                VStack(spacing: 12) {
                    ForEach(cites) { c in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(c.number)").font(.sCaptionStrong).foregroundStyle(Theme.bg)
                                .frame(width: 22, height: 22).background(Circle().fill(Theme.ink))
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Text(c.sourceTitle).font(.sBodySStrong).lineLimit(1)
                                    Text("· \(c.location)").font(.sCaption).foregroundStyle(Theme.muted)
                                    Spacer()
                                    Button("Open") { open(c) }.buttonStyle(.shadowGhostSmall)
                                }
                                if !c.quote.isEmpty {
                                    QuoteBlock(quote: c.quote, page: nil, verified: c.verified)
                                } else {
                                    Text("Cited without a quote — open the source to check.").font(.sCaption).foregroundStyle(Theme.amber)
                                }
                            }
                        }
                    }
                }
            }
            Text("Answered on this Mac from your own material · \(entry.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.sCaption).foregroundStyle(Theme.muted)
        }
    }

    private func open(_ c: AskCitation) {
        let nav = AppNav.shared
        switch c.sourceKind {
        case "document": nav.go(.library, search: c.sourceTitle)
        case "meeting": nav.go(.meetings, search: c.sourceTitle)
        case "note": nav.go(.notes, search: c.sourceTitle)
        case "decision": nav.go(.decisions, search: c.sourceTitle)
        default: break
        }
    }
}

// MARK: - Search first: instant matches while you type

/// Local keyword matches across meetings, decisions, commitments, notes and documents, shown as you type.
/// Nothing leaves the Mac and no model runs; press Return for a written answer with sources.
struct InstantSearch: View {
    var query: String
    var scope: String
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @Query(sort: \Decision.decidedAt, order: .reverse) private var decisions: [Decision]
    @Query(sort: \TaskItem.createdAt, order: .reverse) private var tasks: [TaskItem]
    @Query(sort: \Note.updatedAt, order: .reverse) private var notes: [Note]
    @Query(sort: \StoredDocument.importedAt, order: .reverse) private var documents: [StoredDocument]
    @State private var hits: [Hit] = []

    struct Hit: Identifiable {
        var id: String
        var kind: String
        var icon: String
        var title: String
        var snippet: String
        var date: Date
        var open: () -> Void
    }

    private static let stop: Set<String> = ["the", "a", "an", "and", "or", "of", "to", "in", "on", "for", "is", "are", "was", "were",
                                           "what", "did", "do", "does", "we", "i", "my", "our", "about", "with", "why", "how", "when",
                                           "who", "which", "that", "this", "it", "be", "last", "week"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !hits.isEmpty {
                HStack {
                    Text("Matches on this Mac").font(.sCaptionStrong).foregroundStyle(Theme.muted)
                    Spacer()
                    Text("Return for a written answer").font(.sCaption).foregroundStyle(Theme.muted)
                }
                VStack(spacing: 0) {
                    ForEach(hits) { h in
                        HoverRow(height: 56) {
                            HStack(spacing: 12) {
                                Image(systemName: h.icon).font(.system(size: 12)).foregroundStyle(Theme.gray)
                                    .frame(width: 28, height: 28).background(RoundedRectangle(cornerRadius: 8).fill(Theme.soft))
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 8) {
                                        Text(h.title).font(.sBodySStrong).foregroundStyle(Theme.ink).lineLimit(1)
                                        Text(h.kind).font(.sCaption).foregroundStyle(Theme.muted)
                                    }
                                    if !h.snippet.isEmpty {
                                        Text(h.snippet).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text(h.date.formatted(.relative(presentation: .named))).font(.sCaption).foregroundStyle(Theme.muted)
                            }
                        } action: { h.open() }
                    }
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
            }
        }
        .task(id: query + "|" + scope) {
            try? await Task.sleep(for: .milliseconds(180))
            if Task.isCancelled { return }
            hits = search()
        }
    }

    private func words() -> [String] {
        query.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !Self.stop.contains($0) }
    }

    private static func snippet(_ text: String, word: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        guard let r = flat.range(of: word, options: .caseInsensitive) else { return String(flat.prefix(110)) }
        let start = flat.index(r.lowerBound, offsetBy: -50, limitedBy: flat.startIndex) ?? flat.startIndex
        let end = flat.index(r.upperBound, offsetBy: 70, limitedBy: flat.endIndex) ?? flat.endIndex
        let lead = start == flat.startIndex ? "" : "…"
        let tail = end == flat.endIndex ? "" : "…"
        return lead + String(flat[start..<end]) + tail
    }

    private func search() -> [Hit] {
        let w = words()
        guard !w.isEmpty else { return [] }
        func matches(_ text: String) -> Bool { let t = text.lowercased(); return w.allSatisfy(t.contains) }
        let nav = AppNav.shared
        var out: [Hit] = []
        let all = scope == "Everything"
        if all || scope == "Meetings" {
            for m in meetings where !m.isBusy {
                let n = m.notes
                let text = [m.title, n?.summary ?? "", (n?.decisions ?? []).map(\.text).joined(separator: ". "),
                            (n?.actions ?? []).map(\.title).joined(separator: ". "), (n?.points ?? []).map(\.text).joined(separator: ". ")]
                    .joined(separator: " · ")
                if matches(text) {
                    let id = m.id
                    out.append(Hit(id: "m" + id.uuidString, kind: "Meeting", icon: "waveform", title: m.title.isEmpty ? "Meeting" : m.title,
                                   snippet: Self.snippet(n?.summary ?? text, word: w[0]), date: m.startedAt) { nav.openMeeting(id) })
                }
            }
        }
        if all || scope == "Decisions" {
            for d in decisions {
                let text = [d.title, d.context, d.outcome, d.rationale].joined(separator: " · ")
                if matches(text) {
                    let id = d.id
                    out.append(Hit(id: "d" + id.uuidString, kind: "Decision", icon: "signpost.right", title: d.displayTitle,
                                   snippet: Self.snippet(d.outcome.isEmpty ? text : d.outcome, word: w[0]), date: d.decidedAt) { nav.openDecision(id) })
                }
            }
        }
        if all {
            for t in tasks where matches(t.title + " " + t.details) {
                out.append(Hit(id: "t" + t.id.uuidString, kind: t.isDone ? "Commitment · done" : "Commitment", icon: "checkmark.circle",
                               title: t.title, snippet: t.details.isEmpty ? (t.sourceTitle.map { "From \($0)" } ?? "") : Self.snippet(t.details, word: w[0]),
                               date: t.createdAt) { nav.go(.tasks, search: t.title) })
            }
        }
        if all || scope == "Notes" {
            for n in notes where matches(n.title + " " + n.body) {
                out.append(Hit(id: "n" + n.id.uuidString, kind: "Note", icon: "note.text", title: n.displayTitle,
                               snippet: Self.snippet(n.body, word: w[0]), date: n.updatedAt) { nav.go(.notes, search: n.displayTitle) })
            }
        }
        if all || scope == "Documents" {
            for doc in documents {
                let inTitle = matches(doc.title)
                let page = inTitle ? nil : doc.pages.firstIndex(where: matches)
                guard inTitle || page != nil else { continue }
                let snip = page.map { Self.snippet(doc.pages[$0], word: w[0]) } ?? ""
                let label = page.map { "\(doc.unitName) \($0 + 1)" } ?? "Document"
                out.append(Hit(id: "f" + doc.id.uuidString, kind: label, icon: "doc.text", title: doc.title,
                               snippet: snip, date: doc.importedAt) { nav.go(.library, search: doc.title) })
            }
        }
        return Array(out.sorted { $0.date > $1.date }.prefix(8))
    }
}
