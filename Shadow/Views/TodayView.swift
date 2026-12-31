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

    private var today: Date { Calendar.current.startOfDay(for: .now) }

    private var todaysTasks: [TaskItem] {
        allTasks.filter { $0.spaceRaw == space.rawValue && $0.isPlanned(on: today) }
            .sorted { ($0.isDone ? 1 : 0, $0.priority.rank) < ($1.isDone ? 1 : 0, $1.priority.rank) }
    }

    private var suggestions: [TaskItem] {
        allTasks.filter { $0.spaceRaw == space.rawValue && !$0.isDone && !$0.isPlanned(on: today) }
            .sorted { $0.priority.rank < $1.priority.rank }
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
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: "\(greeting), Suriya",
                           subtitle: "\(Date.now.formatted(date: .complete, time: .omitted)) · \(space.title) space")

                if let error { ErrorBanner(message: error) { self.error = nil } }

                HStack(alignment: .top, spacing: 20) {
                    VStack(spacing: 20) {
                        planCard
                        todayList
                    }
                    .frame(maxWidth: .infinity)
                    VStack(spacing: 20) {
                        suggestionsCard
                        logCard
                    }
                    .frame(width: 340)
                }

                summaryCard
            }
            .padding(28)
        }
        .sheet(item: $weeklySheet) { item in
            TextResultSheet(title: "Weekly update draft", text: item.text)
        }
    }

    // MARK: Plan

    private var planCard: some View {
        Card("Plan your day", subtitle: "Type or paste your tasks, one per line. Bullets and numbers are fine.") {
            TextEditor(text: $planText)
                .font(.body)
                .frame(minHeight: 90)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(alignment: .topLeading) {
                    if planText.isEmpty {
                        Text("e.g.\nFinish Expenses empty states\nReview Pulse PRD v3\nDesign sync at 3pm")
                            .foregroundStyle(.tertiary).padding(14).allowsHitTesting(false)
                    }
                }
            HStack {
                Button {
                    addPlan()
                } label: {
                    Label("Add to today", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(Assistant.parsePlan(planText).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
                Text("⌘↩").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private func addPlan() {
        let titles = Assistant.parsePlan(planText)
        for title in titles {
            let task = TaskItem(title: title, space: space, origin: "plan")
            task.plannedFor = today
            context.insert(task)
        }
        Audit.log(context, kind: "plan", detail: "Planned \(titles.count) task(s) for today", space: space)
        planText = ""
    }

    // MARK: Today's list

    private var todayList: some View {
        let done = todaysTasks.filter(\.isDone).count
        return Card("Today’s tasks", subtitle: todaysTasks.isEmpty ? "Nothing planned yet." : "\(done) of \(todaysTasks.count) done") {
            if !todaysTasks.isEmpty {
                ProgressView(value: Double(done), total: Double(max(todaysTasks.count, 1)))
                    .tint(Theme.accent)
                ForEach(todaysTasks) { task in
                    TaskRow(task: task)
                    if task.id != todaysTasks.last?.id { Divider() }
                }
            }
        }
    }

    // MARK: Suggestions

    private var suggestionsCard: some View {
        Card("Open tasks you could add", subtitle: "From your documents and earlier plans") {
            if suggestions.isEmpty {
                Text("No open tasks waiting. Tasks you add from documents in the Library show up here.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(suggestions) { task in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title).font(.callout).lineLimit(2)
                            if let source = task.sourceTitle {
                                Text(source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addLog)
                Button("Log", action: addLog).disabled(logText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let lines = entry?.logLines, !lines.isEmpty {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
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
            HStack(spacing: 10) {
                Button {
                    Task { await writeSummary() }
                } label: {
                    if busySummary { ProgressView().controlSize(.small) } else { Label("Write today’s summary", systemImage: "sparkles") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busySummary || (todaysTasks.isEmpty && (entry?.logLines.isEmpty ?? true)))

                Button("Move unfinished to tomorrow") { carryOver() }
                    .disabled(todaysTasks.allSatisfy(\.isDone))

                Button {
                    Task { await writeWeekly() }
                } label: {
                    if busyWeekly { ProgressView().controlSize(.small) } else { Label("Weekly update draft", systemImage: "calendar.badge.clock") }
                }
                .disabled(busyWeekly)

                if let carriedMessage { Text(carriedMessage).font(.caption).foregroundStyle(.secondary) }
            }
            if let summary = entry?.summary, !summary.isEmpty {
                Text(summary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .textBackgroundColor)))
                HStack {
                    Button("Copy summary") { copyToClipboard(summary) }
                    if let at = entry?.summaryAt {
                        Text("Written \(at.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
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
    @Environment(\.dismiss) private var dismiss
    @State private var edited = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold))
            Text("Built only from your own items. Edit before sharing.").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $edited)
                .font(.body)
                .frame(minWidth: 560, minHeight: 320)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            HStack {
                Spacer()
                Button("Copy") { copyToClipboard(edited) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .onAppear { edited = text }
    }
}
