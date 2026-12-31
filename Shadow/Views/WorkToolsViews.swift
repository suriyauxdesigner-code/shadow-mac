import SwiftUI
import SwiftData

// MARK: - Feedback tracker

struct FeedbackTrackerView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \FeedbackEntry.createdAt, order: .reverse) private var all: [FeedbackEntry]
    @State private var screen = ""
    @State private var comment = ""
    @State private var fromWho = ""
    @State private var showAddressed = false

    private var items: [FeedbackEntry] {
        all.filter { $0.spaceRaw == space.rawValue && (showAddressed || !$0.isAddressed) }
    }

    private var grouped: [(String, [FeedbackEntry])] {
        let dict = Dictionary(grouping: items) { $0.screen.isEmpty ? "General" : $0.screen }
        return dict.keys.sorted().map { ($0, dict[$0] ?? []) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "Feedback tracker",
                           subtitle: "Stakeholder comments per screen, so you can show every point was handled.")
                Card("Add feedback") {
                    HStack {
                        TextField("Screen (e.g. Expenses · Empty state)", text: $screen).textFieldStyle(.roundedBorder)
                        TextField("From (e.g. PM)", text: $fromWho).textFieldStyle(.roundedBorder).frame(width: 180)
                    }
                    HStack {
                        TextField("What did they say?", text: $comment).textFieldStyle(.roundedBorder).onSubmit(add)
                        Button("Add", action: add).buttonStyle(.borderedProminent)
                            .disabled(comment.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                let total = all.filter { $0.spaceRaw == space.rawValue }
                let open = total.filter { !$0.isAddressed }.count
                HStack {
                    Text("\(open) open · \(total.count - open) addressed").foregroundStyle(.secondary)
                    Spacer()
                    Toggle("Show addressed", isOn: $showAddressed).toggleStyle(.switch)
                    Button("Copy status report") { copyToClipboard(report(total)) }
                }
                if grouped.isEmpty {
                    Text("No feedback yet.").foregroundStyle(.secondary)
                }
                ForEach(grouped.map(\.0), id: \.self) { screenName in
                    let entries = grouped.first { $0.0 == screenName }?.1 ?? []
                    Card(screenName) {
                        ForEach(entries) { entry in
                            FeedbackRow(entry: entry)
                            if entry.id != entries.last?.id { Divider() }
                        }
                    }
                }
            }
            .padding(28)
        }
    }

    private func add() {
        let text = comment.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        context.insert(FeedbackEntry(screen: screen.trimmingCharacters(in: .whitespaces), comment: text,
                                     fromWho: fromWho.trimmingCharacters(in: .whitespaces), space: space))
        Audit.log(context, kind: "feedback", detail: "Logged feedback on “\(screen.isEmpty ? "General" : screen)”", space: space)
        comment = ""
    }

    private func report(_ entries: [FeedbackEntry]) -> String {
        let dict = Dictionary(grouping: entries) { $0.screen.isEmpty ? "General" : $0.screen }
        var lines: [String] = ["Feedback status"]
        for key in dict.keys.sorted() {
            lines.append("\n\(key)")
            for e in dict[key] ?? [] {
                let mark = e.isAddressed ? "✅" : "⬜️"
                let who = e.fromWho.isEmpty ? "" : " (\(e.fromWho))"
                let resp = e.response.isEmpty ? "" : " → \(e.response)"
                lines.append("\(mark) \(e.comment)\(who)\(resp)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

struct FeedbackRow: View {
    @Bindable var entry: FeedbackEntry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                entry.isAddressed.toggle()
                entry.addressedAt = entry.isAddressed ? Date() : nil
            } label: {
                Image(systemName: entry.isAddressed ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(entry.isAddressed ? Theme.accent : Color.secondary)
                    .font(.title3)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.comment).strikethrough(entry.isAddressed)
                HStack(spacing: 6) {
                    if !entry.fromWho.isEmpty { Pill(text: entry.fromWho, color: .purple) }
                    Text(entry.createdAt.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                }
                TextField("How you handled it (optional)", text: $entry.response)
                    .textFieldStyle(.roundedBorder).font(.callout)
            }
        }
    }
}

// MARK: - Achievements

struct AchievementsView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \Achievement.date, order: .reverse) private var all: [Achievement]
    @State private var title = ""
    @State private var details = ""
    @State private var tag = "Win"
    private let tags = ["Win", "Launch", "Praise", "Learning", "Leadership"]

    private var items: [Achievement] { all.filter { $0.spaceRaw == space.rawValue } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "Achievements",
                           subtitle: "Collect wins, launches and praise as they happen. Ready for appraisals and your portfolio.")
                Card("Add an achievement") {
                    HStack {
                        TextField("What happened? (e.g. Shipped the new Expenses module)", text: $title).textFieldStyle(.roundedBorder)
                        Picker("Type", selection: $tag) { ForEach(tags, id: \.self) { Text($0).tag($0) } }.frame(width: 160)
                    }
                    TextField("Impact or details (optional)", text: $details, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...4)
                    HStack {
                        Button("Add", action: add).buttonStyle(.borderedProminent)
                            .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                        Spacer()
                        Button("Copy all for appraisal") { copyToClipboard(export()) }.disabled(items.isEmpty)
                    }
                }
                if items.isEmpty {
                    Text("Nothing yet. Even small wins count.").foregroundStyle(.secondary)
                }
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "trophy.fill").foregroundStyle(Theme.warning)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.body.weight(.medium))
                            if !item.details.isEmpty { Text(item.details).font(.callout).foregroundStyle(.secondary) }
                            HStack {
                                Pill(text: item.tag, color: Theme.accent)
                                Text(item.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button { context.delete(item) } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
                }
            }
            .padding(28)
        }
    }

    private func add() {
        context.insert(Achievement(title: title.trimmingCharacters(in: .whitespaces), details: details, tag: tag, space: space))
        title = ""
        details = ""
    }

    private func export() -> String {
        items.map { item in
            var line = "• \(item.date.formatted(date: .abbreviated, time: .omitted)) [\(item.tag)] \(item.title)"
            if !item.details.isEmpty { line += " — \(item.details)" }
            return line
        }
        .joined(separator: "\n")
    }
}

// MARK: - Writing tools (UX copy helper + recap)

struct WritingToolsView: View {
    let space: Space
    @AppStorage("copyRules") private var rules = """
    Sentence case for buttons and headings.
    Short and plain. No jargon.
    Speak to the user as "you".
    Buttons start with a verb.
    """
    @State private var input = ""
    @State private var goal = ""
    @State private var options: [String] = []
    @State private var busy = false
    @State private var error: String?

    @State private var recapInput = ""
    @State private var recapOutput = ""
    @State private var recapBusy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "Writing tools", subtitle: "Rewrite UI copy and turn notes into recap messages. All on your Mac.")
                if let error { ErrorBanner(message: error) { self.error = nil } }

                Card("UX copy helper", subtitle: "Paste UI text and get three rewrites that follow your rules") {
                    TextField("Text to rewrite (e.g. “Error occurred while processing your transaction”)", text: $input, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...5)
                    HStack {
                        TextField("Goal (optional): shorter, friendlier, more formal…", text: $goal).textFieldStyle(.roundedBorder)
                        Button {
                            Task { await rewrite() }
                        } label: {
                            if busy { ProgressView().controlSize(.small) } else { Label("Rewrite", systemImage: "sparkles") }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy || input.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    ForEach(options, id: \.self) { option in
                        HStack {
                            Text(option).textSelection(.enabled)
                            Spacer()
                            Button("Copy") { copyToClipboard(option) }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    }
                    DisclosureGroup("Your copywriting rules") {
                        TextEditor(text: $rules)
                            .frame(minHeight: 100)
                            .font(.callout)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    }
                }

                Card("Recap message", subtitle: "Paste rough meeting notes; get a short Slack recap with decisions and next steps") {
                    TextEditor(text: $recapInput)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    Button {
                        Task { await recap() }
                    } label: {
                        if recapBusy { ProgressView().controlSize(.small) } else { Label("Write recap", systemImage: "paperplane") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(recapBusy || recapInput.count < 20)
                    if !recapOutput.isEmpty {
                        Text(recapOutput).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                        Button("Copy recap") { copyToClipboard(recapOutput) }
                    }
                }
            }
            .padding(28)
        }
    }

    private func rewrite() async {
        busy = true
        error = nil
        do { options = try await Assistant.rewriteCopy(input, rules: rules, goal: goal) }
        catch { self.error = error.localizedDescription }
        busy = false
    }

    private func recap() async {
        recapBusy = true
        error = nil
        do { recapOutput = try await Assistant.recap(from: recapInput) }
        catch { self.error = error.localizedDescription }
        recapBusy = false
    }
}

// MARK: - Evidence log

struct EvidenceLogView: View {
    let space: Space
    @Query(sort: \AuditEvent.at, order: .reverse) private var all: [AuditEvent]
    @State private var search = ""

    private var events: [AuditEvent] {
        all.filter { $0.spaceRaw == space.rawValue && (search.isEmpty || $0.detail.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: "Evidence log",
                       subtitle: "A timestamped record of everything added, read, analysed, completed or checked in this space.")
            HStack {
                TextField("Search the log", text: $search).textFieldStyle(.roundedBorder).frame(width: 300)
                Spacer()
                Button("Copy log") {
                    copyToClipboard(events.map { "\($0.at.shortDayTime) · \($0.kind) · \($0.detail)" }.joined(separator: "\n"))
                }
            }
            if events.isEmpty {
                EmptyState(icon: "checkmark.shield", title: "Nothing logged yet", message: "Actions you take appear here automatically.")
            } else {
                Table(events) {
                    TableColumn("When") { Text($0.at.shortDayTime).font(.callout.monospacedDigit()) }.width(170)
                    TableColumn("Type") { Text($0.kind.capitalized).font(.callout) }.width(110)
                    TableColumn("Detail") { Text($0.detail).font(.callout).textSelection(.enabled) }
                }
            }
        }
        .padding(28)
    }
}
