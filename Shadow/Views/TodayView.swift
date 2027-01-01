import SwiftUI
import SwiftData

struct TodayView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \TaskItem.createdAt) private var allTasks: [TaskItem]
    @Query private var days: [DayEntry]

    @State private var planText = ""
    @State private var logText = ""
    @State private var busySummary = false
    @State private var busyWeekly = false
    @State private var weeklySheet: TextSheetItem?
    @State private var error: String?
    @State private var carriedMessage: String?
    @FocusState private var planFocused: Bool
    @Query private var docs: [StoredDocument]

    private var today: Date { Calendar.current.startOfDay(for: .now) }

    private var todaysTasks: [TaskItem] {
        allTasks.filter { $0.spaceRaw == space.rawValue && $0.isPlanned(on: today) }
            .sorted { ($0.isDone ? 1 : 0, $0.priority.rank) < ($1.isDone ? 1 : 0, $1.priority.rank) }
    }

    private var suggestions: [TaskItem] {
        allTasks.filter { $0.spaceRaw == space.rawValue && !$0.isDone && !$0.isPlanned(on: today) }
            .sorted { a, b in
                let ua = a.isOverdue || a.isDueToday, ub = b.isOverdue || b.isDueToday
                if ua != ub { return ua }
                return a.priority.rank < b.priority.rank
            }
            .prefix(8).map { $0 }
    }

    private var entry: DayEntry? {
        days.first { $0.spaceRaw == space.rawValue && Calendar.current.isDate($0.day, inSameDayAs: today) }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        default: return "Good evening"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 24) {
                    heroCard.frame(maxWidth: .infinity)
                    weekCard.frame(width: 400)
                }
                .fixedSize(horizontal: false, vertical: true)

                if let error { ErrorBanner(message: error) { self.error = nil } }

                SetupChecklist()
                HomeDecisions(space: space)

                HStack(alignment: .top, spacing: 24) {
                    VStack(spacing: 24) {
                        planCard
                        todayList
                    }
                    .frame(maxWidth: .infinity)
                    VStack(spacing: 24) {
                        suggestionsCard
                        logCard
                        TodayExtras(space: space)
                    }
                    .frame(width: 340)
                }

                summaryCard
            }
            .pageFrame(PageWidth.standard)
        }
        .navActions(.focusPlan, perform: { planFocused = true })
        .shadowSheet(item: $weeklySheet, width: 620) { item in
            TextResultSheet(title: "Weekly update draft", text: item.text)
        }
    }

    // MARK: Hero (Figma Home: date dot, two-line headline, stats, actions)

    private var openInSpace: Int { allTasks.filter { $0.spaceRaw == space.rawValue && !$0.isDone }.count }
    private var docsInSpace: Int { docs.filter { $0.spaceRaw == space.rawValue }.count }

    private var headline2: String {
        let open = todaysTasks.filter { !$0.isDone }.count
        if todaysTasks.isEmpty { return "Let’s plan your day." }
        if open == 0 { return "All done for today." }
        return open == 1 ? "1 task left today." : "\(open) tasks left today."
    }

    private func plural(_ n: Int, _ word: String) -> String { n == 1 ? "1 \(word)" : "\(n) \(word)s" }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(Theme.accent).frame(width: 7, height: 7)
                Text("\(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide))) · \(space.title) space")
                    .font(.sBodyS).foregroundStyle(Theme.ink)
            }
            .padding(.bottom, 16)
            Group {
                Text("\(greeting), Suriya.")
                Text(headline2)
            }
            .font(.custom("InstrumentSans-Medium", size: 40))
            .tightTracking(40, percent: -2.5)
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            Text("\(plural(openInSpace, "open task")) · \(plural(docsInSpace, "document")) in your library · \(plural(entry?.logLines.count ?? 0, "log note")) today")
                .font(.sBodyS).foregroundStyle(Theme.gray)
                .padding(.top, 16)
            HStack(spacing: 8) {
                Button { planFocused = true } label: { Label("Plan your day", systemImage: "plus") }
                    .buttonStyle(.shadowPrimary)
                Button { AppNav.shared.go(.library, action: docsInSpace == 0 ? .importDocument : nil) } label: { Label(docsInSpace > 0 ? "Library · \(docsInSpace)" : "Add documents", systemImage: "books.vertical") }
                    .buttonStyle(.shadowSecondary)
                Button { AppNav.shared.go(.notes, action: .newNote) } label: { Label("New note", systemImage: "square.and.pencil") }
                    .buttonStyle(.shadowSecondary)
                Button { AppNav.shared.showPalette = true } label: { Label("Search", systemImage: "magnifyingglass") }
                    .buttonStyle(.shadowGhost)
            }
            .padding(.top, 24)
        }
        .padding(32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    // Last 7 days of ticked tasks (Figma "Decision health" card style).
    private var weekCounts: [(String, Int)] {
        let cal = Calendar.current
        return (0..<7).reversed().map { back in
            let day = cal.date(byAdding: .day, value: -back, to: today) ?? today
            let n = allTasks.filter { $0.spaceRaw == space.rawValue && $0.isDone && cal.isDate($0.completedAt ?? .distantPast, inSameDayAs: day) }.count
            return (day.formatted(.dateTime.weekday(.abbreviated)), n)
        }
    }

    private var weekCard: some View {
        let counts = weekCounts
        let total = counts.reduce(0) { $0 + $1.1 }
        let maxValue = max(counts.map { $0.1 }.max() ?? 0, 1)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("This week").font(.sBodyS).foregroundStyle(Theme.gray)
                Spacer()
                Button("Updates") { AppNav.shared.go(.updates) }
                    .buttonStyle(.plain)
                    .font(.sBodySStrong)
                    .foregroundStyle(Theme.accentText)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(total)").font(.custom("InstrumentSans-Medium", size: 44)).tightTracking(44, percent: -3).foregroundStyle(Theme.ink)
                Text(total == 1 ? "task done in 7 days" : "tasks done in 7 days").font(.sBodyS).foregroundStyle(Theme.gray)
            }
            .padding(.top, 12)
            Spacer(minLength: 12)
            HStack(alignment: .bottom, spacing: 12) {
                ForEach(Array(counts.enumerated()), id: \.offset) { index, item in
                    VStack(spacing: 8) {
                        Text("\(item.1)").font(.sCaption).foregroundStyle(Theme.gray)
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(item.1 == 0 ? Theme.accent.opacity(0.25) : Theme.accent)
                            .frame(height: item.1 == 0 ? 3 : max(10, CGFloat(item.1) / CGFloat(maxValue) * 90))
                        Text(index == counts.count - 1 ? "Today" : item.0).font(.sCaption).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.accentSoft))
    }

    // MARK: Plan

    private var planCard: some View {
        Card("Plan your day", subtitle: "One task per line. Shortcuts work here too: !high *hard ~1h #tag +Project") {
            TextEditor(text: $planText)
                .focused($planFocused)
                .editorBox(minHeight: 96)
                .overlay(alignment: .topLeading) {
                    if planText.isEmpty {
                        Text("e.g.\nFinish Expenses empty states\nReview Pulse PRD v3\nDesign sync at 3pm")
                            .font(.sBody).foregroundStyle(Theme.muted).padding(.horizontal, 15).padding(.vertical, 10).allowsHitTesting(false)
                    }
                }
            HStack {
                Button {
                    addPlan()
                } label: {
                    Label("Add to today", systemImage: "plus")
                }
                .buttonStyle(.shadowPrimary)
                .disabled(Assistant.parsePlan(planText).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
                Text("⌘↩").font(.sCaption).foregroundStyle(Theme.muted)
            }
        }
    }

    private func addPlan() {
        let titles = Assistant.parsePlan(planText)
        for title in titles {
            if let task = TaskService.makeTask(from: title, space: space, origin: "plan", context: context) {
                task.plannedFor = today
            }
        }
        Audit.log(context, kind: "plan", detail: "Planned \(titles.count) task(s) for today", space: space)
        planText = ""
    }

    // MARK: Today's list

    private var todayList: some View {
        let done = todaysTasks.filter(\.isDone).count
        return Card("Today’s tasks", subtitle: todaysTasks.isEmpty ? "Nothing planned yet." : "\(done) of \(todaysTasks.count) done") {
            if !todaysTasks.isEmpty {
                ProgressBar(value: Double(done) / Double(max(todaysTasks.count, 1)))
                ForEach(todaysTasks) { task in
                    TaskRow(task: task)
                }
            }
        }
    }

    // MARK: Suggestions

    private var suggestionsCard: some View {
        Card("Open tasks you could add", subtitle: "From your documents and earlier plans") {
            if suggestions.isEmpty {
                Text("No open tasks waiting. Tasks you add from documents in the Library show up here.")
                    .font(.sBodyS).foregroundStyle(Theme.gray)
            } else {
                ForEach(suggestions) { task in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title).font(.sBodyS).lineLimit(2)
                            HStack(spacing: 8) {
                                PriorityBadge(priority: task.priority)
                                DueChip(task: task)
                                if let source = task.sourceTitle {
                                    Text(source).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1)
                                }
                            }
                        }
                        Spacer()
                        Button {
                            task.plannedFor = today
                        } label: {
                            Image(systemName: "plus.circle")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.accent)
                        .help("Add to today")
                    }
                }
            }
        }
    }

    // MARK: Log

    private var logCard: some View {
        Card("Work log", subtitle: "Quick notes about what you did. These go into your summary.") {
            HStack {
                TextField("e.g. Handed off filter states to dev", text: $logText)
                    .textFieldStyle(.shadow)
                    .onSubmit(addLog)
                Button("Log", action: addLog).disabled(logText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let lines = entry?.logLines, !lines.isEmpty {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.sBodyS).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func addLog() {
        let text = logText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let entry = self.entry ?? {
            let e = DayEntry(day: today, space: space)
            context.insert(e)
            return e
        }()
        entry.logLines.append("\(Date.now.formatted(date: .omitted, time: .shortened)) · \(text)")
        logText = ""
    }

    // MARK: Summary

    private var summaryCard: some View {
        Card("End of day", subtitle: "A summary built only from your ticked tasks, open tasks and log notes.") {
            HStack(spacing: 12) {
                Button {
                    Task { await writeSummary() }
                } label: {
                    if busySummary { ProgressView().controlSize(.small) } else { Label("Write today’s summary", systemImage: "sparkles") }
                }
                .buttonStyle(.shadowPrimary)
                .disabled(busySummary || (todaysTasks.isEmpty && (entry?.logLines.isEmpty ?? true)))

                Button("Move unfinished to tomorrow") { carryOver() }
                    .buttonStyle(.shadowSecondary)
                    .disabled(todaysTasks.allSatisfy(\.isDone))

                Button {
                    Task { await writeWeekly() }
                } label: {
                    if busyWeekly { ProgressView().controlSize(.small) } else { Label("Weekly update draft", systemImage: "calendar.badge.clock") }
                }
                .buttonStyle(.shadowSecondary)
                .disabled(busyWeekly)

                if let carriedMessage { Text(carriedMessage).font(.sCaption).foregroundStyle(Theme.gray) }
            }
            if let summary = entry?.summary, !summary.isEmpty {
                Text(summary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
                HStack {
                    Button("Copy summary") { copyToClipboard(summary) }
                    if let at = entry?.summaryAt {
                        Text("Written \(at.formatted(date: .omitted, time: .shortened))").font(.sCaption).foregroundStyle(Theme.gray)
                    }
                }
            }
        }
    }

    private func writeSummary() async {
        busySummary = true
        error = nil
        do {
            let done = todaysTasks.filter(\.isDone)
            let open = todaysTasks.filter { !$0.isDone }
            let text = try await Assistant.daySummary(done: done, open: open, log: entry?.logLines ?? [], space: space)
            let entry = self.entry ?? {
                let e = DayEntry(day: today, space: space)
                context.insert(e)
                return e
            }()
            entry.summary = text
            entry.summaryAt = Date()
            Audit.log(context, kind: "summary", detail: "Wrote end-of-day summary", space: space)
        } catch {
            self.error = error.localizedDescription
        }
        busySummary = false
    }

    private func carryOver() {
        guard let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today) else { return }
        let open = todaysTasks.filter { !$0.isDone }
        open.forEach { $0.plannedFor = tomorrow }
        carriedMessage = "Moved \(open.count) task(s) to tomorrow."
    }

    private func writeWeekly() async {
        busyWeekly = true
        error = nil
        let calendar = Calendar.current
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let done = allTasks.filter { $0.spaceRaw == space.rawValue && $0.isDone && ($0.completedAt ?? .distantPast) >= weekStart }
        var byDay: [(Date, [TaskItem])] = []
        for offset in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: weekStart) else { continue }
            byDay.append((day, done.filter { calendar.isDate($0.completedAt ?? .distantPast, inSameDayAs: day) }))
        }
        let open = allTasks.filter { $0.spaceRaw == space.rawValue && !$0.isDone }
        do {
            weeklySheet = TextSheetItem(text: try await Assistant.weeklyUpdate(byDay: byDay, open: open))
        } catch {
            self.error = error.localizedDescription
        }
        busyWeekly = false
    }
}

struct TextSheetItem: Identifiable {
    let id = UUID()
    let text: String
}

struct TextResultSheet: View {
    var title: String
    var text: String
    @Environment(\.closeModal) private var dismiss
    @State private var edited = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.sTitleL)
            Text("Built only from your own items. Edit before sharing.").font(.sCaption).foregroundStyle(Theme.gray)
            TextEditor(text: $edited)
                .editorBox(minHeight: 320)
            HStack {
                Spacer()
                Button("Copy") { copyToClipboard(edited) }.buttonStyle(.shadowSecondary)
                Button("Done") { dismiss() }.buttonStyle(.shadowPrimary).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .onAppear { edited = text }
    }
}
