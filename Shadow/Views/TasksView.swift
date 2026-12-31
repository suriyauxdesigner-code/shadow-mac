import SwiftUI
import SwiftData

struct TasksView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \TaskItem.createdAt, order: .reverse) private var allTasks: [TaskItem]

    enum Filter: String, CaseIterable, Identifiable {
        case open = "Open", today = "Today", done = "Done", all = "All"
        var id: String { rawValue }
    }

    @State private var filter: Filter = .open
    @State private var search = ""
    @State private var newTitle = ""
    @State private var newPriority: Priority = .medium

    private var today: Date { Calendar.current.startOfDay(for: .now) }

    private var tasks: [TaskItem] {
        allTasks.filter { task in
            guard task.spaceRaw == space.rawValue else { return false }
            switch filter {
            case .open: if task.isDone { return false }
            case .today: if !task.isPlanned(on: today) { return false }
            case .done: if !task.isDone { return false }
            case .all: break
            }
            if search.isEmpty { return true }
            return task.title.localizedCaseInsensitiveContains(search)
                || task.details.localizedCaseInsensitiveContains(search)
                || (task.sourceTitle ?? "").localizedCaseInsensitiveContains(search)
        }
        .sorted { a, b in
            if a.isDone != b.isDone { return !a.isDone }
            if a.priority.rank != b.priority.rank { return a.priority.rank < b.priority.rank }
            return a.createdAt > b.createdAt
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "Tasks", subtitle: "Everything you need to do in your \(space.title) space")

            HStack {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 320)
                Spacer()
                TextField("Search tasks", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
            }

            HStack {
                TextField("Add a task and press Return", text: $newTitle)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Picker("Priority", selection: $newPriority) {
                    ForEach(Priority.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 150)
                Button("Add", action: add).disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if tasks.isEmpty {
                EmptyState(icon: "checklist", title: "No tasks here",
                           message: "Add a task above, plan your day on Today, or add tasks from a document in the Library.")
            } else {
                List {
                    ForEach(tasks) { task in
                        TaskRow(task: task)
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(28)
    }

    private func add() {
        let title = newTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        let task = TaskItem(title: title, space: space, origin: "manual", priority: newPriority)
        if filter == .today { task.plannedFor = today }
        context.insert(task)
        Audit.log(context, kind: "task", detail: "Added task “\(title)”", space: space)
        newTitle = ""
    }
}
