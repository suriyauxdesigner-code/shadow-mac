import SwiftUI
import SwiftData

struct TasksView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \TaskItem.createdAt, order: .reverse) private var allTasks: [TaskItem]

    enum Filter: String, CaseIterable, Identifiable {
        case open = "Open", today = "Today", upcoming = "Upcoming", overdue = "Overdue", done = "Done", all = "All"
        var id: String { rawValue }
    }

    enum SortMode: String, CaseIterable, Identifiable {
        case smart = "Smart", priority = "Priority", due = "Due date", difficulty = "Difficulty", newest = "Newest"
        var id: String { rawValue }
    }

    /// v2: Commitments are a list only (the board is gone).
    private let layout = "list"
    @AppStorage("tasksSort") private var sortRaw = SortMode.smart.rawValue
    @State private var filter: Filter = .open
    @State private var search = ""
    @State private var priorityFilter: Priority?
    @State private var difficultyFilter: Difficulty?
    @State private var projectFilter: String?
    @State private var tagFilter: String?
    @State private var selectedID: UUID?
    @State private var showDone = false

    // Quick add
    @State private var quick = ""
    @State private var newPriority: Priority = .medium
    @State private var newDifficulty: Difficulty = .medium
    @State private var newDue: Date?
    @FocusState private var quickFocused: Bool

    private var today: Date { Calendar.current.startOfDay(for: .now) }
    private var sortMode: SortMode { SortMode(rawValue: sortRaw) ?? .smart }
    private var spaceTasks: [TaskItem] { allTasks.filter { $0.spaceRaw == space.rawValue } }

    private var projects: [String] { Array(Set(spaceTasks.map(\.project).filter { !$0.isEmpty })).sorted() }
    private var tags: [String] { Array(Set(spaceTasks.flatMap(\.tags))).sorted() }

    private var filtered: [TaskItem] {
        spaceTasks.filter { task in
            if layout == "list" {
                switch filter {
                case .open: if task.isDone { return false }
                case .today: if !(task.isPlanned(on: today) || task.isDueToday) { return false }
                case .upcoming: if task.isDone || task.dueDate == nil || task.isOverdue || task.isDueToday { return false }
                case .overdue: if !task.isOverdue { return false }
                case .done: if !task.isDone { return false }
                case .all: break
                }
            }
            if let priorityFilter, task.priority != priorityFilter { return false }
            if let difficultyFilter, task.difficulty != difficultyFilter { return false }
            if let projectFilter, task.project != projectFilter { return false }
            if let tagFilter, !task.tags.contains(tagFilter) { return false }
            if !search.isEmpty {
                let hay = [task.title, task.details, task.project, task.sourceTitle ?? "", task.tags.joined(separator: " ")].joined(separator: " ")
                if !hay.localizedCaseInsensitiveContains(search) { return false }
            }
            return true
        }
        .sorted(by: sortFn)
    }

    private func sortFn(_ a: TaskItem, _ b: TaskItem) -> Bool {
        if a.isDone != b.isDone { return !a.isDone }
        switch sortMode {
        case .priority:
            if a.priority.rank != b.priority.rank { return a.priority.rank < b.priority.rank }
        case .due:
            let da = a.dueDate ?? .distantFuture, db = b.dueDate ?? .distantFuture
            if da != db { return da < db }
        case .difficulty:
            if a.difficulty.level != b.difficulty.level { return a.difficulty.level > b.difficulty.level }
        case .newest:
            return a.createdAt > b.createdAt
        case .smart:
            if a.isOverdue != b.isOverdue { return a.isOverdue }
            if a.status == .doing, b.status != .doing { return true }
            if b.status == .doing, a.status != .doing { return false }
            if a.priority.rank != b.priority.rank { return a.priority.rank < b.priority.rank }
            let da = a.dueDate ?? .distantFuture, db = b.dueDate ?? .distantFuture
            if da != db { return da < db }
        }
        return a.createdAt > b.createdAt
    }

    private var selected: TaskItem? {
        guard let selectedID else { return nil }
        return allTasks.first { $0.id == selectedID }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                header
                quickAdd
                toolbar
                if layout == "board" { board } else { list }
            }
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .frame(maxWidth: PageWidth.standard + 64, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if let selected {
                Rectangle().fill(Theme.line).frame(width: 1)
                TaskDetailView(task: selected, onClose: { selectedID = nil })
                    .id(selected.id)
                    .frame(width: 420)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.snappy(duration: 0.2), value: selectedID)
        .navActions(seed: { search = $0; filter = .all })
    }

    // MARK: Header with stats

    private var header: some View {
        let open = spaceTasks.filter { !$0.isDone }
        let dueToday = open.filter { $0.isDueToday || $0.isPlanned(on: today) }.count
        let overdue = open.filter(\.isOverdue).count
        let doing = open.filter { $0.status == .doing }.count
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: today) ?? today
        let doneWeek = spaceTasks.filter { $0.isDone && ($0.completedAt ?? .distantPast) >= weekAgo }.count
        let planned = open.filter { $0.isPlanned(on: today) }.reduce(0) { $0 + $1.estimateMinutes }
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                PageHeader(title: "Commitments", subtitle: "What you promised, from meetings and your own notes. Copy any of them into Jira or Slack.")
                if planned > 0 {
                    Chip(tint: Theme.accentText) {
                        Image(systemName: "clock").font(.system(size: 9))
                        Text("\(TaskService.formatEstimate(planned)) planned today")
                    }
                    .fixedSize()
                }
            }
            HStack(spacing: 12) {
                StatTile(value: "\(open.count)", label: "Open", icon: "circle")
                StatTile(value: "\(dueToday)", label: "Today", tint: Theme.accentText, icon: "sun.max")
                StatTile(value: "\(overdue)", label: "Overdue", tint: overdue > 0 ? Theme.redText : Theme.ink, icon: "exclamationmark.circle")
                StatTile(value: "\(doing)", label: "In progress", tint: Theme.blue, icon: "circle.lefthalf.filled")
                StatTile(value: "\(doneWeek)", label: "Done this week", tint: Theme.accentText, icon: "checkmark.circle")
            }
        }
    }

    // MARK: Quick add

    private var quickAdd: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "plus.circle.fill").foregroundStyle(Theme.accent).font(.system(size: 16))
                TextField("Add a task… e.g. “Review Pulse PRD !high *hard ~2h #review ^tomorrow”", text: $quick)
                    .textFieldStyle(.plain)
                    .font(.sBody)
                    .focused($quickFocused)
                    .onSubmit(add)
                Menu {
                    ForEach(Priority.allCases) { p in Button(p.title) { newPriority = p } }
                } label: { PriorityBadge(priority: newPriority) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Menu {
                    ForEach(Difficulty.allCases) { d in Button(d.title) { newDifficulty = d } }
                } label: { DifficultyMeter(difficulty: newDifficulty) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Menu {
                    Button("No due date") { newDue = nil }
                    Button("Today") { newDue = today }
                    Button("Tomorrow") { newDue = Calendar.current.date(byAdding: .day, value: 1, to: today) }
                    Button("Next week") { newDue = Calendar.current.date(byAdding: .day, value: 7, to: today) }
                } label: {
                    Chip(tint: newDue == nil ? Theme.gray : Theme.accentText, filled: newDue != nil) {
                        Image(systemName: "calendar").font(.system(size: 9))
                        Text(newDue.map { $0.formatted(.dateTime.day().month(.abbreviated)) } ?? "Due")
                    }
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Button("Add", action: add)
                    .buttonStyle(.shadowPrimarySmall)
                    .disabled(quick.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(quickFocused ? Theme.line2 : Theme.line, lineWidth: 1))
            Text(TaskService.quickAddHint).font(.sCaption).foregroundStyle(Theme.muted).padding(.leading, 4)
        }
    }

    private func add() {
        guard let task = TaskService.makeTask(from: quick, space: space, origin: "manual", context: context,
                                              defaults: (newPriority, newDifficulty)) else { return }
        if task.dueDate == nil, let newDue { task.dueDate = newDue; Reminders.schedule(task) }
        if filter == .today { task.plannedFor = today }
        Audit.log(context, kind: "task", detail: "Added task “\(task.title)”", space: space)
        quick = ""
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            if layout == "list" {
                PillTabs(options: Filter.allCases, selection: $filter, title: { $0.rawValue }, count: { f in
                    switch f {
                    case .overdue: let n = spaceTasks.filter(\.isOverdue).count; return n > 0 ? n : nil
                    default: return nil
                    }
                })
            } else {
                Text("Drag cards between columns to change status").font(.sBodyS).foregroundStyle(Theme.gray)
            }
            Spacer(minLength: 8)
            FilterMenu(title: "Priority", icon: "flag", options: Priority.allCases, selection: $priorityFilter, label: { $0.title })
            FilterMenu(title: "Difficulty", icon: "dial.medium", options: Difficulty.allCases, selection: $difficultyFilter, label: { $0.title })
            if !projects.isEmpty {
                FilterMenu(title: "Project", icon: "folder", options: projects, selection: $projectFilter, label: { $0 })
            }
            if !tags.isEmpty {
                FilterMenu(title: "Tag", icon: "number", options: tags, selection: $tagFilter, label: { "#\($0)" })
            }
            Menu {
                ForEach(SortMode.allCases) { m in
                    Button { sortRaw = m.rawValue } label: {
                        if m == sortMode { Label(m.rawValue, systemImage: "checkmark") } else { Text(m.rawValue) }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 12)).foregroundStyle(Theme.gray)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Sort: \(sortMode.rawValue)")
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.muted)
                TextField("Search", text: $search).textFieldStyle(.plain).font(.sBodyS)
            }
            .padding(.horizontal, 12)
            .frame(width: 180, height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
        }
    }


    // MARK: List (grouped)

    struct TaskGroup: Identifiable {
        let title: String
        let tint: Color
        let items: [TaskItem]
        var id: String { title }
    }

    private var sections: [TaskGroup] {
        let items = filtered
        if filter == .done { return [TaskGroup(title: "Done", tint: Theme.accentText, items: items)] }
        let open = items.filter { !$0.isDone }
        let done = items.filter(\.isDone)
        var out: [TaskGroup] = []
        let overdue = open.filter(\.isOverdue)
        let todayItems = open.filter { !$0.isOverdue && ($0.isDueToday || $0.isPlanned(on: today)) }
        let upcoming = open.filter { !$0.isOverdue && !$0.isDueToday && !$0.isPlanned(on: today) && $0.dueDate != nil }
        let someday = open.filter { !$0.isOverdue && !$0.isDueToday && !$0.isPlanned(on: today) && $0.dueDate == nil }
        if !overdue.isEmpty { out.append(TaskGroup(title: "Overdue", tint: Theme.redText, items: overdue)) }
        if !todayItems.isEmpty { out.append(TaskGroup(title: "Today", tint: Theme.accentText, items: todayItems)) }
        let weekEnd = Calendar.current.date(byAdding: .day, value: 7, to: today) ?? today
        let thisWeek = upcoming.filter { ($0.dueDate ?? .distantFuture) < weekEnd }
        let later = upcoming.filter { ($0.dueDate ?? .distantFuture) >= weekEnd }
        if !thisWeek.isEmpty { out.append(TaskGroup(title: "This week", tint: Theme.blue, items: thisWeek)) }
        if !later.isEmpty { out.append(TaskGroup(title: "Later", tint: Theme.gray, items: later)) }
        if !someday.isEmpty { out.append(TaskGroup(title: "No due date", tint: Theme.gray, items: someday)) }
        if !done.isEmpty { out.append(TaskGroup(title: "Done", tint: Theme.accentText, items: done)) }
        return out
    }

    @ViewBuilder
    private var list: some View {
        let groups = sections
        if groups.isEmpty {
            EmptyState(icon: "checklist", title: emptyTitle,
                       message: "Add one above, or keep the promises Shadow hears in your meetings (they show on Today).")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(groups) { group in
                        let title = group.title
                        let tint = group.tint
                        let items = group.items
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Circle().fill(tint).frame(width: 7, height: 7)
                                Text(title).font(.sBodySStrong).foregroundStyle(Theme.ink)
                                Text("\(items.count)").font(.sCaption).foregroundStyle(Theme.muted)
                                if title == "Done" && filter != .done {
                                    Spacer()
                                    Button(showDone ? "Hide" : "Show") { showDone.toggle() }
                                        .buttonStyle(.shadowGhostSmall)
                                }
                            }
                            .padding(.leading, 4)
                            if title != "Done" || showDone || filter == .done {
                                VStack(spacing: 0) {
                                    ForEach(items) { task in
                                        CommitmentRow(task: task)
                                            .padding(.horizontal, 16)
                                            .background(task.id == selectedID ? Theme.soft : .clear)
                                            .onTapGesture { selectedID = task.id }
                                    }
                                }
                                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                    }
                }
                .padding(.bottom, 32)
            }
        }
    }

    private var emptyTitle: String {
        switch filter {
        case .today: return "Nothing for today"
        case .overdue: return "Nothing overdue"
        case .upcoming: return "No upcoming due dates"
        case .done: return "Nothing finished yet"
        default: return "No tasks here"
        }
    }

    // MARK: Board

    private var board: some View {
        let items = filtered
        return HStack(alignment: .top, spacing: 16) {
            ForEach(TaskStatus.allCases) { status in
                let column = items.filter { $0.status == status }
                BoardColumn(status: status, tasks: column, selectedID: selectedID,
                            onOpen: { selectedID = $0 },
                            onDrop: { id in
                                guard let task = allTasks.first(where: { $0.id.uuidString == id }) else { return }
                                withAnimation(.snappy) { TaskService.setStatus(task, status, context: context) }
                            })
            }
        }
        .padding(.bottom, 20)
    }
}

// MARK: - Board column and card

struct BoardColumn: View {
    let status: TaskStatus
    let tasks: [TaskItem]
    let selectedID: UUID?
    var onOpen: (UUID) -> Void
    var onDrop: (String) -> Void
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: status.icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(statusColor(status))
                Text(status.title).font(.sBodySStrong).foregroundStyle(Theme.ink)
                Text("\(tasks.count)").font(.sCaption).foregroundStyle(Theme.muted)
                Spacer()
                let est = tasks.reduce(0) { $0 + $1.estimateMinutes }
                if est > 0 { Text(TaskService.formatEstimate(est)).font(.sCaption).foregroundStyle(Theme.muted) }
            }
            .padding(.horizontal, 4)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(tasks) { task in
                        BoardCard(task: task, selected: task.id == selectedID)
                            .onTapGesture { onOpen(task.id) }
                            .draggable(task.id.uuidString)
                    }
                    if tasks.isEmpty {
                        Text(status == .done ? "Drop finished tasks here" : "Drop tasks here")
                            .font(.sCaption).foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity, minHeight: 70)
                            .background(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(targeted ? Theme.soft2 : Theme.soft))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(targeted ? statusColor(status).opacity(0.5) : .clear, lineWidth: 1.5))
        .dropDestination(for: String.self) { items, _ in
            items.forEach(onDrop)
            return !items.isEmpty
        } isTargeted: { targeted = $0 }
    }
}

struct BoardCard: View {
    @Bindable var task: TaskItem
    var selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                PriorityBadge(priority: task.priority)
                Spacer()
                TaskMenu(task: task) {
                    Image(systemName: "ellipsis").foregroundStyle(Theme.muted).frame(width: 20, height: 18)
                }
            }
            Text(task.title)
                .font(.sBodyStrong)
                .foregroundStyle(task.isDone ? Theme.muted : Theme.ink)
                .strikethrough(task.isDone, color: Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if !task.steps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressBar(value: task.subtaskProgress)
                    Text("\(task.doneSteps.count) of \(task.steps.count) subtasks").font(.sMicro).foregroundStyle(Theme.muted)
                }
            }
            FlowLayout(spacing: 8) {
                DueChip(task: task)
                DifficultyMeter(difficulty: task.difficulty, showLabel: false)
                EstimateChip(minutes: task.estimateMinutes)
                ProjectChip(name: task.project)
                ForEach(task.tags.prefix(2), id: \.self) { TagChip(tag: $0) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? Theme.line2 : Theme.line, lineWidth: selected ? 1.5 : 1))
        .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
        .contentShape(Rectangle())
    }
}
