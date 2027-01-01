import SwiftUI
import SwiftData
import AppKit
import UniformTypeIdentifiers

// MARK: - Feedback tracker

struct FeedbackTrackerView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \FeedbackEntry.createdAt, order: .reverse) private var all: [FeedbackEntry]
    @Query private var tasks: [TaskItem]

    enum Filter: String, CaseIterable, Identifiable {
        case active = "Active", open = "Open", progress = "In progress", resolved = "Resolved", all = "All"
        var id: String { rawValue }
    }
    enum Grouping: String, CaseIterable, Identifiable {
        case screen = "Screen", person = "Person", status = "Status"
        var id: String { rawValue }
    }

    @State private var screen = ""
    @State private var comment = ""
    @State private var fromWho = ""
    @State private var newPriority: Priority = .medium
    @State private var filter: Filter = .active
    @AppStorage("feedbackGrouping") private var groupingRaw = Grouping.screen.rawValue
    @State private var search = ""
    @State private var copied = false

    private var grouping: Grouping { Grouping(rawValue: groupingRaw) ?? .screen }
    private var spaceItems: [FeedbackEntry] { all.filter { $0.spaceRaw == space.rawValue } }
    private var screens: [String] { Array(Set(spaceItems.map(\.screen).filter { !$0.isEmpty })).sorted() }
    private var people: [String] { Array(Set(spaceItems.map(\.fromWho).filter { !$0.isEmpty })).sorted() }

    private var items: [FeedbackEntry] {
        spaceItems.filter { e in
            switch filter {
            case .active: if e.status == .resolved || e.status == .wontfix { return false }
            case .open: if e.status != .open { return false }
            case .progress: if e.status != .progress { return false }
            case .resolved: if e.status != .resolved && e.status != .wontfix { return false }
            case .all: break
            }
            if !search.isEmpty {
                return [e.comment, e.screen, e.fromWho, e.response].joined(separator: " ").localizedCaseInsensitiveContains(search)
            }
            return true
        }
        .sorted { a, b in
            if a.priority.rank != b.priority.rank { return a.priority.rank < b.priority.rank }
            return a.createdAt > b.createdAt
        }
    }

    struct FeedbackGroup: Identifiable { let name: String; let entries: [FeedbackEntry]; var id: String { name } }

    private var groups: [FeedbackGroup] {
        let key: (FeedbackEntry) -> String = { e in
            switch grouping {
            case .screen: return e.screen.isEmpty ? "General" : e.screen
            case .person: return e.fromWho.isEmpty ? "Unknown" : e.fromWho
            case .status: return e.status.title
            }
        }
        let dict = Dictionary(grouping: items, by: key)
        return dict.keys.sorted().map { FeedbackGroup(name: $0, entries: dict[$0] ?? []) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(title: "Feedback tracker",
                           subtitle: "Every stakeholder comment, per screen, with how you handled it.")
                stats
                addCard
                HStack(spacing: 8) {
                    PillTabs(options: Filter.allCases, selection: $filter, title: { $0.rawValue })
                    Spacer()
                    Menu {
                        ForEach(Grouping.allCases) { g in Button("Group by \(g.rawValue.lowercased())") { groupingRaw = g.rawValue } }
                    } label: {
                        Label("By \(grouping.rawValue.lowercased())", systemImage: "square.stack.3d.up").font(.sBodyS).foregroundStyle(Theme.gray)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    searchField($search, "Search feedback")
                    Button(copied ? "Copied" : "Copy status report") {
                        copyToClipboard(report(spaceItems))
                        copied = true
                    }
                }
                if groups.isEmpty {
                    EmptyState(icon: "bubble.left.and.text.bubble.right", title: filter == .active ? "Nothing open" : "No feedback here",
                               message: "Log comments from reviews and Slack so nothing gets lost.")
                        .frame(height: 220)
                }
                ForEach(groups) { group in
                    Card(group.name, subtitle: "\(group.entries.count) item\(group.entries.count == 1 ? "" : "s")") {
                        VStack(spacing: 0) {
                            ForEach(group.entries) { entry in
                                FeedbackRow(entry: entry, onMakeTask: { makeTask(from: entry) },
                                            hasTask: entry.linkedTaskID != nil && tasks.contains { $0.id == entry.linkedTaskID },
                                            onDelete: { context.delete(entry) })
                                if entry.id != group.entries.last?.id { Hairline().padding(.vertical, 12) }
                            }
                        }
                    }
                }
            }
            .padding(32)
        }
    }

    private var stats: some View {
        let total = spaceItems.count
        let open = spaceItems.filter { $0.status == .open }.count
        let progress = spaceItems.filter { $0.status == .progress }.count
        let resolved = spaceItems.filter { $0.status == .resolved || $0.status == .wontfix }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                StatTile(value: "\(open)", label: "Open", tint: open > 0 ? Theme.orange : Theme.ink, icon: "circle")
                StatTile(value: "\(progress)", label: "In progress", tint: Theme.blue, icon: "circle.lefthalf.filled")
                StatTile(value: "\(resolved)", label: "Resolved", tint: Theme.accentText, icon: "checkmark.circle")
                StatTile(value: total == 0 ? "–" : "\(Int(Double(resolved) / Double(total) * 100))%", label: "Handled", icon: "chart.bar")
            }
            if total > 0 { ProgressBar(value: Double(resolved) / Double(total)) }
        }
    }

    private var addCard: some View {
        Card("Log feedback") {
            HStack(spacing: 8) {
                SuggestField(placeholder: "Screen (e.g. Expenses · Empty state)", text: $screen, suggestions: screens)
                SuggestField(placeholder: "From (e.g. PM)", text: $fromWho, suggestions: people).frame(width: 200)
                Menu {
                    ForEach(Priority.allCases) { p in Button(p.title) { newPriority = p } }
                } label: { PriorityBadge(priority: newPriority) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            HStack(spacing: 8) {
                TextField("What did they say?", text: $comment, axis: .vertical)
                    .textFieldStyle(.shadow).lineLimit(1...4).onSubmit(add)
                Button("Add", action: add).buttonStyle(.shadowPrimary)
                    .disabled(comment.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func add() {
        let text = comment.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let entry = FeedbackEntry(screen: screen.trimmingCharacters(in: .whitespaces), comment: text,
                                  fromWho: fromWho.trimmingCharacters(in: .whitespaces), space: space)
        entry.priority = newPriority
        context.insert(entry)
        Audit.log(context, kind: "feedback", detail: "Logged feedback on “\(screen.isEmpty ? "General" : screen)”", space: space)
        comment = ""
    }

    private func makeTask(from entry: FeedbackEntry) {
        let task = TaskItem(title: entry.comment, space: space, origin: "feedback", priority: entry.priority)
        task.project = entry.screen
        task.details = entry.fromWho.isEmpty ? "Feedback" : "Feedback from \(entry.fromWho)"
        task.tags = ["feedback"]
        context.insert(task)
        entry.linkedTaskID = task.id
        if entry.status == .open { entry.status = .progress }
        Audit.log(context, kind: "task", detail: "Made a task from feedback “\(entry.comment)”", space: space)
    }

    private func report(_ entries: [FeedbackEntry]) -> String {
        let dict = Dictionary(grouping: entries) { $0.screen.isEmpty ? "General" : $0.screen }
        var lines: [String] = ["Feedback status · \(Date.now.formatted(date: .abbreviated, time: .omitted))"]
        for key in dict.keys.sorted() {
            lines.append("\n\(key)")
            for e in dict[key] ?? [] {
                let mark: String
                switch e.status {
                case .resolved: mark = "✅"
                case .wontfix: mark = "➖"
                case .progress: mark = "🔄"
                case .open: mark = "⬜️"
                }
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
    var onMakeTask: () -> Void
    var hasTask: Bool
    var onDelete: () -> Void

    private var statusBinding: Binding<FeedbackStatus> {
        Binding(get: { entry.status }, set: { entry.status = $0 })
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button {
                entry.status = (entry.status == .resolved) ? .open : .resolved
            } label: {
                Image(systemName: entry.status == .resolved ? "checkmark.circle.fill" : (entry.status == .wontfix ? "minus.circle" : (entry.status == .progress ? "circle.lefthalf.filled" : "circle")))
                    .font(.system(size: 17))
                    .foregroundStyle(feedbackColor(entry.status))
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.comment)
                    .font(.sBody)
                    .foregroundStyle(entry.status == .resolved || entry.status == .wontfix ? Theme.muted : Theme.ink)
                    .strikethrough(entry.status == .resolved, color: Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    PriorityBadge(priority: entry.priority)
                    Chip(tint: feedbackColor(entry.status)) { Text(entry.status.title) }
                    if !entry.fromWho.isEmpty {
                        Chip(tint: Theme.purple) {
                            Image(systemName: "person").font(.system(size: 8))
                            Text(entry.fromWho)
                        }
                    }
                    Text(entry.createdAt.formatted(date: .abbreviated, time: .omitted)).font(.sCaption).foregroundStyle(Theme.muted)
                    if let at = entry.addressedAt {
                        Text("· handled \(at.formatted(date: .abbreviated, time: .omitted))").font(.sCaption).foregroundStyle(Theme.muted)
                    }
                    if hasTask {
                        Chip(tint: Theme.blue) {
                            Image(systemName: "checklist").font(.system(size: 8))
                            Text("Task")
                        }
                    }
                }
                TextField("How you handled it (shows in the status report)", text: $entry.response, axis: .vertical)
                    .textFieldStyle(.shadow).font(.sBodyS).lineLimit(1...3)
            }
            Menu {
                Menu("Status") {
                    ForEach(FeedbackStatus.allCases) { s in Button(s.title) { entry.status = s } }
                }
                Menu("Priority") {
                    ForEach(Priority.allCases) { p in Button(p.title) { entry.priority = p } }
                }
                if !hasTask { Button("Make a task", action: onMakeTask) }
                Button("Copy") { copyToClipboard(entry.comment) }
                MenuDivider()
                Button("Delete", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(Theme.muted).frame(width: 24, height: 24)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
    }
}

func feedbackColor(_ s: FeedbackStatus) -> Color {
    switch s {
    case .open: return Theme.orange
    case .progress: return Theme.blue
    case .resolved: return Theme.accent
    case .wontfix: return Theme.muted
    }
}

/// Text field with a dropdown of earlier values.
struct SuggestField: View {
    var placeholder: String
    @Binding var text: String
    var suggestions: [String]

    var body: some View {
        HStack(spacing: 4) {
            TextField(placeholder, text: $text).textFieldStyle(.shadow)
            if !suggestions.isEmpty {
                Menu {
                    ForEach(suggestions, id: \.self) { s in Button(s) { text = s } }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.gray)
                        .frame(width: 24, height: 34)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
        }
    }
}

/// Search box. Pass `width: nil` to fill the available width.
func searchField(_ text: Binding<String>, _ placeholder: String, width: CGFloat? = 200) -> some View {
    HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.muted)
        TextField(placeholder, text: text).textFieldStyle(.plain).font(.sBodyS)
    }
    .padding(.horizontal, 12)
    .frame(width: width, height: 30)
    .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
}

// MARK: - Achievements

struct AchievementsView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \Achievement.date, order: .reverse) private var all: [Achievement]
    @Query(sort: \TaskItem.completedAt, order: .reverse) private var tasks: [TaskItem]
    @State private var title = ""
    @State private var details = ""
    @State private var metric = ""
    @State private var tag = "Win"
    @State private var date = Date()
    @State private var tagFilter: String?
    @State private var period = "all"
    @State private var copied = false
    private let tags = ["Win", "Launch", "Praise", "Learning", "Leadership", "Impact"]

    private var spaceItems: [Achievement] { all.filter { $0.spaceRaw == space.rawValue } }

    private var items: [Achievement] {
        let cal = Calendar.current
        let start: Date? = {
            switch period {
            case "month": return cal.date(byAdding: .month, value: -1, to: .now)
            case "quarter": return cal.date(byAdding: .month, value: -3, to: .now)
            case "year": return cal.date(byAdding: .year, value: -1, to: .now)
            default: return nil
            }
        }()
        return spaceItems.filter { a in
            if let tagFilter, a.tag != tagFilter { return false }
            if let start, a.date < start { return false }
            return true
        }
    }

    struct MonthGroup: Identifiable { let month: String; let items: [Achievement]; var id: String { month } }

    private var byMonth: [MonthGroup] {
        let f = DateFormatter()
        f.dateFormat = "MMMM yyyy"
        var order: [String] = []
        var dict: [String: [Achievement]] = [:]
        for a in items {
            let key = f.string(from: a.date)
            if dict[key] == nil { order.append(key) }
            dict[key, default: []].append(a)
        }
        return order.map { MonthGroup(month: $0, items: dict[$0] ?? []) }
    }

    /// Big finished tasks from the last 30 days that aren't logged yet.
    private var suggestions: [TaskItem] {
        let since = Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .now
        let logged = Set(spaceItems.map { $0.title.lowercased() })
        return tasks.filter { t in
            t.spaceRaw == space.rawValue && t.isDone && (t.completedAt ?? .distantPast) >= since
                && (t.difficulty == .hard || t.priority.rank <= 1 || t.estimateMinutes >= 240)
                && !logged.contains(t.title.lowercased())
        }
        .prefix(5).map { $0 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(title: "Achievements",
                           subtitle: "Wins, launches and praise as they happen. Ready for appraisals and your portfolio.")
                HStack(spacing: 12) {
                    StatTile(value: "\(spaceItems.count)", label: "All time", icon: "trophy")
                    StatTile(value: "\(spaceItems.filter { Calendar.current.isDate($0.date, equalTo: .now, toGranularity: .month) }.count)", label: "This month", tint: Theme.accentText, icon: "calendar")
                    StatTile(value: "\(spaceItems.filter { $0.tag == "Launch" }.count)", label: "Launches", tint: Theme.blue, icon: "paperplane")
                    StatTile(value: "\(spaceItems.filter { $0.tag == "Praise" }.count)", label: "Praise", tint: Theme.orange, icon: "hands.clap")
                }
                addCard
                if !suggestions.isEmpty { suggestionCard }
                HStack(spacing: 8) {
                    PillTabs(options: ["all", "month", "quarter", "year"], selection: $period, title: { p in
                        switch p { case "month": return "Last month"; case "quarter": return "3 months"; case "year": return "Year"; default: return "All" }
                    })
                    Spacer()
                    FilterMenu(title: "Type", icon: "tag", options: tags, selection: $tagFilter, label: { $0 })
                    Button(copied ? "Copied" : "Copy for appraisal") { copyToClipboard(export()); copied = true }
                        .disabled(items.isEmpty)
                }
                if items.isEmpty {
                    EmptyState(icon: "trophy", title: "Nothing here yet", message: "Even small wins count. Log them while you remember the details.")
                        .frame(height: 200)
                }
                ForEach(byMonth) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.month).font(.sBodySStrong).foregroundStyle(Theme.gray).padding(.leading, 4)
                        VStack(spacing: 8) {
                            ForEach(group.items) { item in
                                AchievementCard(item: item, onDelete: { context.delete(item) })
                            }
                        }
                    }
                }
            }
            .pageFrame(PageWidth.reading)
        }
    }

    private var addCard: some View {
        Card("Log an achievement") {
            HStack(spacing: 8) {
                TextField("What happened? (e.g. Shipped the new Expenses module)", text: $title).textFieldStyle(.shadow)
                DatePicker("", selection: $date, displayedComponents: .date).frame(width: 150)
            }
            HStack(spacing: 8) {
                TextField("Impact or numbers (e.g. –30% support tickets)", text: $metric).textFieldStyle(.shadow)
                ChoicePills(options: tags, selection: $tag, title: { $0 }, tint: { _ in Theme.accentText })
            }
            TextField("Story or details (optional)", text: $details, axis: .vertical)
                .textFieldStyle(.shadow).lineLimit(1...4)
            HStack {
                Button("Add", action: add).buttonStyle(.shadowPrimary)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var suggestionCard: some View {
        Card("From your finished work", subtitle: "Bigger tasks you completed in the last 30 days") {
            VStack(spacing: 8) {
                ForEach(suggestions) { task in
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title).font(.sBodyS).foregroundStyle(Theme.ink)
                            HStack(spacing: 8) {
                                PriorityBadge(priority: task.priority)
                                DifficultyMeter(difficulty: task.difficulty)
                                if let done = task.completedAt {
                                    Text(done.formatted(date: .abbreviated, time: .omitted)).font(.sCaption).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                        Spacer()
                        Button("Log it") {
                            let a = Achievement(title: task.title, details: task.details, tag: "Win", space: space)
                            a.date = task.completedAt ?? .now
                            a.project = task.project
                            context.insert(a)
                        }
                        .buttonStyle(.shadowSecondarySmall)
                    }
                }
            }
        }
    }

    private func add() {
        let a = Achievement(title: title.trimmingCharacters(in: .whitespaces), details: details, tag: tag, space: space)
        a.metric = metric
        a.date = date
        context.insert(a)
        Audit.log(context, kind: "achievement", detail: "Logged achievement “\(a.title)”", space: space)
        title = ""; details = ""; metric = ""; date = Date()
    }

    private func export() -> String {
        items.map { item in
            var line = "• \(item.date.formatted(date: .abbreviated, time: .omitted)) [\(item.tag)] \(item.title)"
            if !item.metric.isEmpty { line += " (\(item.metric))" }
            if !item.details.isEmpty { line += " — \(item.details)" }
            return line
        }
        .joined(separator: "\n")
    }
}

struct AchievementCard: View {
    @Bindable var item: Achievement
    var onDelete: () -> Void
    @State private var editing = false

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(Theme.orange)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.amberSoft))
            VStack(alignment: .leading, spacing: 8) {
                if editing {
                    TextField("Title", text: $item.title).textFieldStyle(.shadow)
                    TextField("Impact", text: $item.metric).textFieldStyle(.shadow)
                    TextField("Details", text: $item.details, axis: .vertical).textFieldStyle(.shadow).lineLimit(1...4)
                    DatePicker("Date", selection: $item.date, displayedComponents: .date).font(.sBodyS)
                } else {
                    Text(item.title).font(.sBodyStrong).foregroundStyle(Theme.ink)
                    if !item.metric.isEmpty {
                        Text(item.metric).font(.sBodySStrong).foregroundStyle(Theme.accentText)
                    }
                    if !item.details.isEmpty { Text(item.details).font(.sBodyS).foregroundStyle(Theme.gray) }
                }
                HStack(spacing: 8) {
                    Chip(tint: Theme.accentText) { Text(item.tag) }
                    ProjectChip(name: item.project)
                    Text(item.date.formatted(date: .abbreviated, time: .omitted)).font(.sCaption).foregroundStyle(Theme.muted)
                }
            }
            Spacer()
            Button(editing ? "Done" : "Edit") { editing.toggle() }.buttonStyle(.shadowGhostSmall)
            Menu {
                Button("Copy") { copyToClipboard("\(item.title)\(item.metric.isEmpty ? "" : " (\(item.metric))")") }
                MenuDivider()
                Button("Delete", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(Theme.muted).frame(width: 24, height: 24)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    private var icon: String {
        switch item.tag {
        case "Launch": return "paperplane.fill"
        case "Praise": return "hands.clap.fill"
        case "Learning": return "book.fill"
        case "Leadership": return "person.3.fill"
        case "Impact": return "chart.line.uptrend.xyaxis"
        default: return "trophy.fill"
        }
    }
}

// MARK: - Writing tools

struct WritingToolsView: View {
    let space: Space
    @AppStorage("copyRules") private var rules = """
    Sentence case for buttons and headings.
    Short and plain. No jargon.
    Speak to the user as "you".
    Buttons start with a verb.
    """
    enum Tool: String, CaseIterable, Identifiable {
        case editor = "Grammar & tone", copy = "UX copy", recap = "Recap message", update = "Status update"
        var id: String { rawValue }
    }
    @State private var tool: Tool = .editor

    // UX copy
    @State private var input = ""
    @State private var element = "Button"
    @State private var tone = "Clear"
    @State private var maxChars = 0
    @State private var showRules = false
    @State private var options: [String] = []
    @State private var history: [(input: String, output: String)] = []
    @State private var busy = false
    @State private var error: String?
    private let elements = ["Button", "Heading", "Error", "Empty state", "Toast", "Tooltip", "Onboarding", "Notification"]
    private let tones = ["Clear", "Friendly", "Formal", "Shorter", "Playful"]

    // Recap
    @State private var recapInput = ""
    @State private var recapOutput = ""
    @State private var recapBusy = false

    // Status update
    @Query(sort: \TaskItem.completedAt, order: .reverse) private var tasks: [TaskItem]
    @State private var updateOutput = ""
    @State private var updateBusy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(title: "Writing tools", subtitle: "Grammar, tone, UI copy, recaps and status updates. Everything runs on your Mac.")
                PillTabs(options: Tool.allCases, selection: $tool, title: { $0.rawValue })
                if let error { ErrorBanner(message: error) { self.error = nil } }
                switch tool {
                case .editor: TextEditorTool()
                case .copy: copyTool
                case .recap: recapTool
                case .update: updateTool
                }
            }
            .padding(32)
        }
    }

    // MARK: UX copy

    private var copyTool: some View {
        VStack(alignment: .leading, spacing: 16) {
            Card("UX copy helper", subtitle: "Three rewrites that follow your rules") {
                FieldRow(label: "Element", icon: "square.on.square") {
                    ChoicePills(options: elements, selection: $element, title: { $0 }, tint: { _ in Theme.blue })
                }
                FieldRow(label: "Tone", icon: "waveform") {
                    ChoicePills(options: tones, selection: $tone, title: { $0 }, tint: { _ in Theme.accentText })
                }
                FieldRow(label: "Max length", icon: "textformat.size") {
                    Dropdown(selection: $maxChars, options: [0, 20, 40, 80, 140], width: 170, compact: true,
                             title: { $0 == 0 ? "Any length" : "\($0) characters" })
                }
                TextField("Text to rewrite (e.g. “Error occurred while processing your transaction”)", text: $input, axis: .vertical)
                    .textFieldStyle(.shadow).lineLimit(2...6)
                HStack {
                    Text("\(input.count) characters").font(.sCaption).foregroundStyle(Theme.muted)
                    Spacer()
                    Button {
                        Task { await rewrite() }
                    } label: {
                        if busy { ProgressView().controlSize(.small) } else { Label("Rewrite", systemImage: "sparkles") }
                    }
                    .buttonStyle(.shadowPrimary)
                    .disabled(busy || input.trimmingCharacters(in: .whitespaces).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
                ForEach(options, id: \.self) { option in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(option).font(.sBody).textSelection(.enabled)
                            HStack(spacing: 8) {
                                Text("\(option.count) characters").font(.sCaption)
                                    .foregroundStyle(maxChars > 0 && option.count > maxChars ? Theme.redText : Theme.muted)
                                if maxChars > 0 && option.count > maxChars { Text("· too long").font(.sCaption).foregroundStyle(Theme.redText) }
                            }
                        }
                        Spacer()
                        Button("Copy") { copyToClipboard(option) }.buttonStyle(.shadowSecondarySmall)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: showRules ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
                        Text("Your copywriting rules").font(.sBodySStrong).foregroundStyle(Theme.ink)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.snappy(duration: 0.2)) { showRules.toggle() } }
                    if showRules {
                        TextEditor(text: $rules).editorBox(minHeight: 110)
                    }
                }
            }
            if !history.isEmpty {
                Card("Recent rewrites", subtitle: "This session only") {
                    ForEach(Array(history.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.input).font(.sCaption).foregroundStyle(Theme.muted).strikethrough()
                            HStack {
                                Text(item.output).font(.sBodyS).foregroundStyle(Theme.ink)
                                Spacer()
                                Button("Copy") { copyToClipboard(item.output) }.buttonStyle(.shadowGhostSmall)
                            }
                        }
                        Hairline()
                    }
                }
            }
        }
    }

    private func rewrite() async {
        busy = true
        error = nil
        var goal = "This is a \(element.lowercased()). Tone: \(tone.lowercased())."
        if maxChars > 0 { goal += " Each option must be at most \(maxChars) characters." }
        do {
            options = try await Assistant.rewriteCopy(input, rules: rules, goal: goal)
            if let first = options.first { history.insert((input: input, output: first), at: 0) }
            if history.count > 10 { history.removeLast() }
        } catch { self.error = error.localizedDescription }
        busy = false
    }

    // MARK: Recap

    private var recapTool: some View {
        Card("Recap message", subtitle: "Paste rough meeting notes; get a short Slack recap with decisions and next steps") {
            TextEditor(text: $recapInput).editorBox(minHeight: 160)
            HStack {
                Text("\(recapInput.split { $0.isWhitespace }.count) words").font(.sCaption).foregroundStyle(Theme.muted)
                Spacer()
                Button {
                    Task { await recap() }
                } label: {
                    if recapBusy { ProgressView().controlSize(.small) } else { Label("Write recap", systemImage: "paperplane") }
                }
                .buttonStyle(.shadowPrimary)
                .disabled(recapBusy || recapInput.count < 20)
            }
            if !recapOutput.isEmpty {
                Text(recapOutput).font(.sBody).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
                Button("Copy recap") { copyToClipboard(recapOutput) }
            }
        }
    }

    private func recap() async {
        recapBusy = true
        error = nil
        do { recapOutput = try await Assistant.recap(from: recapInput) }
        catch { self.error = error.localizedDescription }
        recapBusy = false
    }

    // MARK: Status update

    private var updateTool: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let weekStart = cal.date(byAdding: .day, value: -6, to: today) ?? today
        let done = tasks.filter { $0.spaceRaw == space.rawValue && $0.isDone && ($0.completedAt ?? .distantPast) >= weekStart }
        let open = tasks.filter { $0.spaceRaw == space.rawValue && !$0.isDone }
        return Card("Weekly status update", subtitle: "Built only from tasks you ticked in the last 7 days and what’s still open") {
            HStack(spacing: 12) {
                StatTile(value: "\(done.count)", label: "Done in 7 days", tint: Theme.accentText, icon: "checkmark.circle")
                StatTile(value: "\(open.filter { $0.status == .doing }.count)", label: "In progress", tint: Theme.blue, icon: "circle.lefthalf.filled")
                StatTile(value: "\(open.filter { $0.status == .blocked }.count)", label: "Blocked", tint: Theme.redText, icon: "exclamationmark.octagon")
            }
            Button {
                Task { await writeUpdate(done: done, open: open, weekStart: weekStart) }
            } label: {
                if updateBusy { ProgressView().controlSize(.small) } else { Label("Write update", systemImage: "sparkles") }
            }
            .buttonStyle(.shadowPrimary)
            .disabled(updateBusy || done.isEmpty)
            if done.isEmpty { Text("Tick off some tasks first. The update only uses what you actually did.").font(.sCaption).foregroundStyle(Theme.muted) }
            if !updateOutput.isEmpty {
                Text(updateOutput).font(.sBody).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
                Button("Copy update") { copyToClipboard(updateOutput) }
            }
        }
    }

    private func writeUpdate(done: [TaskItem], open: [TaskItem], weekStart: Date) async {
        updateBusy = true
        error = nil
        let cal = Calendar.current
        var byDay: [(Date, [TaskItem])] = []
        for offset in 0..<7 {
            guard let day = cal.date(byAdding: .day, value: offset, to: weekStart) else { continue }
            byDay.append((day, done.filter { cal.isDate($0.completedAt ?? .distantPast, inSameDayAs: day) }))
        }
        do { updateOutput = try await Assistant.weeklyUpdate(byDay: byDay, open: open) }
        catch { self.error = error.localizedDescription }
        updateBusy = false
    }
}

// MARK: - Evidence log

struct EvidenceLogView: View {
    let space: Space
    @Query(sort: \AuditEvent.at, order: .reverse) private var all: [AuditEvent]
    @State private var search = ""
    @State private var kindFilter: String?
    @State private var range = "all"
    @State private var message: String?

    private var spaceEvents: [AuditEvent] { all.filter { $0.spaceRaw == space.rawValue } }
    private var kinds: [String] { Array(Set(spaceEvents.map(\.kind))).sorted() }

    private var events: [AuditEvent] {
        let cal = Calendar.current
        let start: Date? = {
            switch range {
            case "today": return cal.startOfDay(for: .now)
            case "week": return cal.date(byAdding: .day, value: -7, to: .now)
            case "month": return cal.date(byAdding: .month, value: -1, to: .now)
            default: return nil
            }
        }()
        return spaceEvents.filter { e in
            if let kindFilter, e.kind != kindFilter { return false }
            if let start, e.at < start { return false }
            if !search.isEmpty, !e.detail.localizedCaseInsensitiveContains(search) { return false }
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Evidence log",
                       subtitle: "A timestamped record of everything added, read, analysed, completed or checked in this space.")
            HStack(spacing: 12) {
                StatTile(value: "\(spaceEvents.count)", label: "Events", icon: "list.bullet.rectangle")
                StatTile(value: "\(spaceEvents.filter { Calendar.current.isDateInToday($0.at) }.count)", label: "Today", tint: Theme.accentText, icon: "sun.max")
                StatTile(value: "\(spaceEvents.filter { $0.kind == "import" || $0.kind == "document" }.count)", label: "Documents", tint: Theme.blue, icon: "doc.text")
                StatTile(value: "\(spaceEvents.filter { $0.kind == "integrity" }.count)", label: "Integrity checks", tint: Theme.purple, icon: "checkmark.shield")
            }
            HStack(spacing: 8) {
                PillTabs(options: ["all", "today", "week", "month"], selection: $range, title: { r in
                    switch r { case "today": return "Today"; case "week": return "7 days"; case "month": return "30 days"; default: return "All" }
                })
                Spacer()
                FilterMenu(title: "Type", icon: "line.3.horizontal.decrease", options: kinds, selection: $kindFilter, label: { $0.capitalized })
                searchField($search, "Search the log")
                Menu {
                    Button("Copy as text") {
                        copyToClipboard(events.map { "\($0.at.shortDayTime) · \($0.kind) · \($0.detail)" }.joined(separator: "\n"))
                        message = "Copied \(events.count) events"
                    }
                    Button("Export CSV…") { exportCSV() }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up").font(.sBodyS)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            if let message { Text(message).font(.sCaption).foregroundStyle(Theme.accentText) }
            if events.isEmpty {
                EmptyState(icon: "checkmark.shield", title: "Nothing logged here", message: "Actions you take appear here automatically.")
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(events) { e in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: icon(e.kind))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.gray)
                                    .frame(width: 28, height: 28)
                                    .background(Circle().fill(Theme.soft))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(e.detail).font(.sBodyS).foregroundStyle(Theme.ink).textSelection(.enabled)
                                    Text("\(e.kind.capitalized) · \(e.at.shortDayTime)").font(.sCaption).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .padding(.horizontal, 16)
                            Hairline()
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
        .padding(32)
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "task": return "checklist"
        case "import", "document": return "doc.badge.plus"
        case "analysis", "analyze": return "sparkles"
        case "integrity": return "checkmark.shield"
        case "summary": return "text.alignleft"
        case "feedback": return "bubble.left"
        case "note": return "note.text"
        case "achievement": return "trophy"
        case "plan": return "sun.max"
        default: return "circle"
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Shadow evidence log \(Date.now.formatted(.iso8601.year().month().day())).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        func esc(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let rows = ["when,type,detail"] + events.map { "\(esc($0.at.ISO8601Format())),\(esc($0.kind)),\(esc($0.detail))" }
        do {
            try rows.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            message = "Saved \(events.count) events to \(url.lastPathComponent)"
        } catch {
            message = "Couldn’t save: \(error.localizedDescription)"
        }
    }
}
