import SwiftUI
import SwiftData

/// One task in a list. Click to open its details; the circle ticks it off.
struct TaskRow: View {
    @Bindable var task: TaskItem
    var showSource = true
    var selected = false
    /// When set, clicking opens details in the caller's side panel; otherwise a sheet opens.
    var onOpen: (() -> Void)? = nil

    @Environment(\.modelContext) private var context
    @State private var showDetail = false
    @State private var hovering = false

    private var today: Date { Calendar.current.startOfDay(for: .now) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            StatusToggle(task: task)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 6) {
                Text(task.title)
                    .font(.sBody)
                    .strikethrough(task.isDone, color: Theme.muted)
                    .foregroundStyle(task.isDone ? Theme.muted : Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                FlowLayout(spacing: 6) {
                    PriorityBadge(priority: task.priority)
                    if task.status == .doing || task.status == .blocked { StatusBadge(status: task.status) }
                    DueChip(task: task)
                    DifficultyMeter(difficulty: task.difficulty)
                    EstimateChip(minutes: task.estimateMinutes)
                    if !task.steps.isEmpty {
                        Chip(tint: Theme.gray, filled: false) {
                            Image(systemName: "checklist").font(.system(size: 9))
                            Text("\(task.doneSteps.count)/\(task.steps.count)")
                        }
                    }
                    ProjectChip(name: task.project)
                    ForEach(task.tags.prefix(3), id: \.self) { TagChip(tag: $0) }
                    if task.isPlanned(on: today), !task.isDone {
                        Chip(tint: Theme.accentText) {
                            Image(systemName: "sun.max").font(.system(size: 9))
                            Text("Today")
                        }
                    }
                    if showSource, task.origin == "document", let source = task.sourceTitle {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.text").font(.system(size: 9))
                            Text(source).lineLimit(1)
                        }
                        .font(.sMicro).foregroundStyle(Theme.muted)
                        VerifiedBadge(verified: task.verified)
                    }
                }
            }

            Spacer(minLength: 8)

            if hovering || selected {
                Button {
                    task.plannedFor = task.isPlanned(on: today) ? nil : today
                } label: {
                    Image(systemName: task.isPlanned(on: today) ? "sun.max.fill" : "sun.max")
                        .foregroundStyle(task.isPlanned(on: today) ? Theme.accentText : Theme.muted)
                }
                .buttonStyle(.plain)
                .help(task.isPlanned(on: today) ? "Remove from today" : "Add to today")
            }
            TaskMenu(task: task) {
                Image(systemName: "ellipsis").foregroundStyle(Theme.muted).frame(width: 22, height: 22)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Theme.soft2 : (hovering ? Theme.soft : .clear)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            if let onOpen { onOpen() } else { showDetail = true }
        }
        .shadowSheet(isPresented: $showDetail, width: 520) {
            TaskDetailView(task: task, onClose: { showDetail = false })
                .frame(height: 720)
        }
    }
}

/// Circle that ticks a task off; right-click for other statuses.
struct StatusToggle: View {
    @Bindable var task: TaskItem
    @Environment(\.modelContext) private var context

    var body: some View {
        Button {
            withAnimation(.snappy) { TaskService.toggleDone(task, context: context) }
        } label: {
            ZStack {
                Circle()
                    .stroke(task.isDone ? Theme.accent : statusColor(task.status).opacity(task.status == .todo ? 0.7 : 1), lineWidth: 1.6)
                    .background(Circle().fill(task.isDone ? Theme.accent : .clear))
                    .frame(width: 18, height: 18)
                if task.isDone {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                } else if task.status == .doing {
                    Circle().trim(from: 0, to: 0.5).fill(Theme.blue).frame(width: 10, height: 10).rotationEffect(.degrees(90))
                } else if task.status == .blocked {
                    Image(systemName: "minus").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.redText)
                }
            }
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(task.isDone ? "Mark as not done" : "Mark as done")
        .shadowContextMenu {
            ForEach(TaskStatus.allCases) { s in
                Button { TaskService.setStatus(task, s, context: context) } label: { Label(s.title, systemImage: s.icon) }
            }
        }
    }
}

/// The "…" menu shared by rows and board cards.
struct TaskMenu<LabelView: View>: View {
    @Bindable var task: TaskItem
    @ViewBuilder var label: LabelView
    @Environment(\.modelContext) private var context

    private var today: Date { Calendar.current.startOfDay(for: .now) }

    var body: some View {
        Menu {
            Menu("Status") {
                ForEach(TaskStatus.allCases) { s in
                    Button { TaskService.setStatus(task, s, context: context) } label: {
                        if task.status == s { Label(s.title, systemImage: "checkmark") } else { Text(s.title) }
                    }
                }
            }
            Menu("Priority") {
                ForEach(Priority.allCases) { p in
                    Button { task.priority = p } label: {
                        if task.priority == p { Label(p.title, systemImage: "checkmark") } else { Text(p.title) }
                    }
                }
            }
            Menu("Difficulty") {
                ForEach(Difficulty.allCases) { d in
                    Button { task.difficulty = d } label: {
                        if task.difficulty == d { Label(d.title, systemImage: "checkmark") } else { Text(d.title) }
                    }
                }
            }
            Menu("Due") {
                Button("Today") { setDue(0) }
                Button("Tomorrow") { setDue(1) }
                Button("In a week") { setDue(7) }
                if task.dueDate != nil { Button("Clear due date") { task.dueDate = nil; Reminders.cancel(task) } }
            }
            MenuDivider()
            if task.isPlanned(on: today) {
                Button("Remove from today") { task.plannedFor = nil }
            } else {
                Button("Add to today") { task.plannedFor = today }
            }
            Button("Move to tomorrow") { task.plannedFor = Calendar.current.date(byAdding: .day, value: 1, to: today) }
            Button("Duplicate") { TaskService.duplicate(task, context: context) }
            MenuDivider()
            Button("Delete", role: .destructive) { TaskService.delete(task, context: context) }
        } label: {
            label
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func setDue(_ days: Int) {
        task.dueDate = Calendar.current.date(byAdding: .day, value: days, to: today)
        task.dueHasTime = false
        Reminders.schedule(task)
    }
}
