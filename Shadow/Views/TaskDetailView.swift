import SwiftUI
import SwiftData

/// Full editor for one task: status, priority, difficulty, estimate, due date, reminder,
/// repeat, project, tags, subtasks, notes and the source quote.
struct TaskDetailView: View {
    @Bindable var task: TaskItem
    var onClose: (() -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Query private var allTasks: [TaskItem]
    @State private var newSubtask = ""
    @State private var newTag = ""
    @State private var planning = false
    @State private var error: String?

    private var today: Date { Calendar.current.startOfDay(for: .now) }

    private var knownProjects: [String] {
        Array(Set(allTasks.filter { $0.spaceRaw == task.spaceRaw }.map(\.project).filter { !$0.isEmpty })).sorted()
    }

    private var knownTags: [String] {
        Array(Set(allTasks.filter { $0.spaceRaw == task.spaceRaw }.flatMap(\.tags))).filter { !task.tags.contains($0) }.sorted()
    }

    private var statusBinding: Binding<TaskStatus> {
        Binding(get: { task.status }, set: { TaskService.setStatus(task, $0, context: context) })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    TextField("Task title", text: $task.title, axis: .vertical)
                        .font(.sTitleL)
                        .textFieldStyle(.plain)
                        .lineLimit(1...4)

                    VStack(alignment: .leading, spacing: 14) {
                        FieldRow(label: "Status", icon: "circle.dashed") {
                            ChoicePills(options: TaskStatus.allCases, selection: statusBinding, title: \.title, tint: statusColor)
                        }
                        FieldRow(label: "Priority", icon: "flag") {
                            ChoicePills(options: Priority.allCases, selection: $task.priority, title: \.title, tint: priorityColor)
                        }
                        FieldRow(label: "Difficulty", icon: "dial.medium") {
                            ChoicePills(options: Difficulty.allCases, selection: $task.difficulty, title: \.title, tint: difficultyColor)
                        }
                        FieldRow(label: "Estimate", icon: "clock") {
                            Menu {
                                ForEach(TaskService.estimateOptions, id: \.self) { m in
                                    Button(m == 0 ? "No estimate" : TaskService.formatEstimate(m)) { task.estimateMinutes = m }
                                }
                            } label: {
                                fieldButtonLabel(task.estimateMinutes == 0 ? "Add estimate" : TaskService.formatEstimate(task.estimateMinutes))
                            }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        }
                        dueRow
                        FieldRow(label: "Repeat", icon: "repeat") {
                            Menu {
                                ForEach(Recurrence.allCases) { r in
                                    Button(r.title) {
                                        task.recurrence = r
                                        if r != .none, task.dueDate == nil { task.dueDate = today }
                                    }
                                }
                            } label: {
                                fieldButtonLabel(task.recurrence.title)
                            }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        }
                        FieldRow(label: "Project", icon: "folder") {
                            HStack(spacing: 6) {
                                TextField("No project", text: $task.project)
                                    .textFieldStyle(.shadow)
                                    .frame(maxWidth: 200)
                                if !knownProjects.isEmpty {
                                    Menu {
                                        ForEach(knownProjects, id: \.self) { p in Button(p) { task.project = p } }
                                    } label: {
                                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Theme.gray).frame(width: 26, height: 30)
                                    }
                                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                                }
                            }
                        }
                        FieldRow(label: "Tags", icon: "number") {
                            VStack(alignment: .leading, spacing: 8) {
                                if !task.tags.isEmpty {
                                    FlowLayout(spacing: 6) {
                                        ForEach(task.tags, id: \.self) { tag in
                                            TagChip(tag: tag) { task.tags.removeAll { $0 == tag } }
                                        }
                                    }
                                }
                                HStack(spacing: 6) {
                                    TextField("Add tag", text: $newTag)
                                        .textFieldStyle(.shadow)
                                        .frame(maxWidth: 160)
                                        .onSubmit(addTag)
                                    if !knownTags.isEmpty {
                                        Menu {
                                            ForEach(knownTags, id: \.self) { t in Button("#\(t)") { task.tags.append(t) } }
                                        } label: {
                                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(Theme.gray).frame(width: 26, height: 30)
                                        }
                                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                                    }
                                }
                            }
                        }
                        FieldRow(label: "Plan", icon: "sun.max") {
                            Toggle("On today’s plan", isOn: Binding(
                                get: { task.isPlanned(on: today) },
                                set: { task.plannedFor = $0 ? today : nil }))
                                .toggleStyle(.switch).controlSize(.small).font(.sBodyS)
                        }
                    }

                    subtasks

                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(text: "Notes")
                        TextEditor(text: $task.details)
                            .editorBox(minHeight: 90)
                    }

                    if let quote = task.sourceQuote {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(text: "From \(task.sourceTitle ?? "document")")
                            QuoteBlock(quote: quote, page: task.sourcePage, unit: task.sourceUnit ?? "Page", verified: task.verified)
                        }
                    }

                    if let error { ErrorBanner(message: error) { self.error = nil } }

                    footer
                }
                .padding(22)
            }
        }
        .background(Theme.card)
        .onChange(of: task.dueDate) { Reminders.schedule(task) }
        .onChange(of: task.dueHasTime) { Reminders.schedule(task) }
        .onChange(of: task.remind) { Reminders.schedule(task) }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            StatusToggle(task: task)
            Text(task.isDone ? "Completed" : task.status.title)
                .font(.sBodySStrong)
                .foregroundStyle(statusColor(task.status))
            if task.isOverdue { Chip(tint: Theme.redText) { Text("Overdue") } }
            Spacer()
            TaskMenu(task: task) {
                Image(systemName: "ellipsis").foregroundStyle(Theme.gray).frame(width: 30, height: 30)
            }
            if let onClose {
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.gray)
                    .frame(width: 30, height: 30)
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    // MARK: Due date

    private var dueRow: some View {
        FieldRow(label: "Due", icon: "calendar") {
            VStack(alignment: .leading, spacing: 8) {
                if let due = task.dueDate {
                    HStack(spacing: 8) {
                        DatePicker("", selection: Binding(get: { due }, set: { task.dueDate = $0 }),
                                   displayedComponents: task.dueHasTime ? [.date, .hourAndMinute] : [.date])
                            .labelsHidden()
                            .datePickerStyle(.field)
                        Button { task.dueDate = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Clear due date")
                    }
                    HStack(spacing: 14) {
                        Toggle("Set a time", isOn: $task.dueHasTime).toggleStyle(.checkbox).font(.sBodyS)
                        Toggle("Remind me", isOn: $task.remind).toggleStyle(.checkbox).font(.sBodyS)
                    }
                    Text(task.remind ? (task.dueHasTime ? "You’ll get a Mac notification at the due time." : "You’ll get a Mac notification at 9:00 that day.") : "No reminder.")
                        .font(.sCaption).foregroundStyle(Theme.muted)
                } else {
                    HStack(spacing: 6) {
                        quickDue("Today", 0)
                        quickDue("Tomorrow", 1)
                        quickDue("Next week", 7)
                        quickDue("Pick…", 0)
                    }
                }
            }
        }
    }

    private func quickDue(_ title: String, _ days: Int) -> some View {
        Button(title) {
            task.dueDate = Calendar.current.date(byAdding: .day, value: days, to: today)
            task.dueHasTime = false
        }
        .buttonStyle(.shadowSecondarySmall)
    }

    // MARK: Subtasks

    private var subtasks: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: task.steps.isEmpty ? "Subtasks" : "Subtasks · \(task.doneSteps.count)/\(task.steps.count)")
                Spacer()
                Button {
                    Task { await breakDown() }
                } label: {
                    if planning { ProgressView().controlSize(.small) } else { Label("Break down with AI", systemImage: "sparkles") }
                }
                .buttonStyle(.shadowGhostSmall)
                .disabled(planning)
            }
            if !task.steps.isEmpty {
                ProgressBar(value: task.subtaskProgress)
            }
            ForEach(Array(task.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .top, spacing: 10) {
                    Button { toggleStep(index) } label: {
                        Image(systemName: task.doneSteps.contains(index) ? "checkmark.square.fill" : "square")
                            .foregroundStyle(task.doneSteps.contains(index) ? Theme.accent : Theme.muted)
                    }
                    .buttonStyle(.plain)
                    Text(step)
                        .font(.sBodyS)
                        .strikethrough(task.doneSteps.contains(index), color: Theme.muted)
                        .foregroundStyle(task.doneSteps.contains(index) ? Theme.muted : Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { removeStep(index) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted)
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11)).foregroundStyle(Theme.muted)
                TextField("Add a subtask and press Return", text: $newSubtask)
                    .textFieldStyle(.plain)
                    .font(.sBodyS)
                    .onSubmit(addStep)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.soft))
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Created \(task.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(originLabel)")
            if let started = task.startedAt { Text("Started \(started.formatted(date: .abbreviated, time: .shortened))") }
            if let done = task.completedAt { Text("Completed \(done.formatted(date: .abbreviated, time: .shortened))") }
        }
        .font(.sCaption)
        .foregroundStyle(Theme.muted)
    }

    private var originLabel: String {
        switch task.origin {
        case "document": return "from a document"
        case "plan": return "from your day plan"
        case "quick": return "quick capture"
        case "feedback": return "from feedback"
        case "note": return "from a note"
        default: return "added by you"
        }
    }

    private func fieldButtonLabel(_ text: String) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.sBodyS).foregroundStyle(Theme.ink)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.soft))
    }

    // MARK: Actions

    private func addTag() {
        let t = newTag.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard !t.isEmpty, !task.tags.contains(t) else { newTag = ""; return }
        task.tags.append(t)
        newTag = ""
    }

    private func addStep() {
        let s = newSubtask.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return }
        task.steps.append(s)
        newSubtask = ""
    }

    private func toggleStep(_ index: Int) {
        if let pos = task.doneSteps.firstIndex(of: index) { task.doneSteps.remove(at: pos) } else { task.doneSteps.append(index) }
        if !task.isDone, task.status == .todo, !task.doneSteps.isEmpty { TaskService.setStatus(task, .doing, context: context) }
    }

    private func removeStep(_ index: Int) {
        guard task.steps.indices.contains(index) else { return }
        task.steps.remove(at: index)
        task.doneSteps = task.doneSteps.compactMap { $0 == index ? nil : ($0 > index ? $0 - 1 : $0) }
    }

    private func breakDown() async {
        planning = true
        error = nil
        do {
            let steps = try await Assistant.planSteps(for: task)
            task.steps.append(contentsOf: steps.filter { !task.steps.contains($0) })
        } catch {
            self.error = error.localizedDescription
        }
        planning = false
    }
}
