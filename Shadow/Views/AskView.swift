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
                VStack(alignment: .leading, spacing: 20) {
                    PageHeader(title: "Ask", subtitle: "Questions answered only from your \(space.title) documents, meetings, notes and decisions — with sources you can check.")
                    askBox
                    if busy {
                        HStack(spacing: 10) {
                            Spinner(size: 14)
                            Text(indexer.phase == .ready || indexer.phase == .idle ? "Reading your sources…" : indexer.statusText)
                                .font(.sBodyS).foregroundStyle(Theme.gray)
                        }
                    }
                    if let error { ErrorBanner(message: error) { self.error = nil } }
                    if let entry = current ?? (busy ? nil : entries.first) {
                        AnswerCard(entry: entry)
                    } else if !busy {
                        suggestions
                    }
                }
                .padding(32)
                .frame(maxWidth: 860, alignment: .leading)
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
                Image(systemName: "sparkle.magnifyingglass").font(.system(size: 16)).foregroundStyle(Theme.accentText).padding(.top, 3)
                TextField("Ask anything about your work…", text: $question, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.sTitleM)
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit { Task { await run() } }
                Button { Task { await run() } } label: { Label("Ask", systemImage: "arrow.up") }
                    .buttonStyle(.shadowPrimarySmall)
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || busy)
            }
            HStack(spacing: 10) {
                PillTabs(options: scopes, selection: $scope, title: { $0 })
                Spacer()
                indexStatus
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    @ViewBuilder private var indexStatus: some View {
        switch indexer.phase {
        case .preparing(let f):
            Text("Search model \(Int(f * 100))%").font(.sCaption).foregroundStyle(Theme.muted)
        case .indexing(let d, let t):
            HStack(spacing: 6) { Spinner(size: 10); Text("Indexing \(d)/\(t)").font(.sCaption).foregroundStyle(Theme.muted) }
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
        VStack(alignment: .leading, spacing: 10) {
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
                .background(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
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
                            VStack(alignment: .leading, spacing: 3) {
                                Text(e.question).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(2)
                                Text(e.createdAt.formatted(.relative(presentation: .named))).font(.sCaption).foregroundStyle(Theme.muted)
                            }
                            .padding(.vertical, 6)
                        } action: { currentID = e.id }
                    }
                }
                .padding(10)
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
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "questionmark.circle").foregroundStyle(Theme.amber)
                    Text(entry.answer.isEmpty ? "Your sources don’t say." : entry.answer).font(.sBody).foregroundStyle(Theme.ink)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.amberSoft))
            } else {
                Text(entry.answer).font(.sBody).foregroundStyle(Theme.ink).lineSpacing(4).textSelection(.enabled)
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
            }
            let cites = entry.citations
            if !cites.isEmpty {
                Text("Sources").font(.sCaptionStrong).foregroundStyle(Theme.muted)
                VStack(spacing: 10) {
                    ForEach(cites) { c in
                        HStack(alignment: .top, spacing: 12) {
                            Text("\(c.number)").font(.sCaptionStrong).foregroundStyle(Theme.bg)
                                .frame(width: 22, height: 22).background(Circle().fill(Theme.ink))
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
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
