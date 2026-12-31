import SwiftUI
import SwiftData

struct TaskRow: View {
    @Bindable var task: TaskItem
    var showSource = true
    @Environment(\.modelContext) private var context
    @State private var expanded = false
    @State private var planning = false
    @State private var error: String?

    private var today: Date { Calendar.current.startOfDay(for: .now) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button(action: toggleDone) {
                    Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(task.isDone ? Theme.accent : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(task.isDone ? "Mark as not done" : "Mark as done")

                VStack(alignment: .leading, spacing: 4) {
                    Text(task.title)
                        .strikethrough(task.isDone)
                        .foregroundStyle(task.isDone ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Pill(text: task.priority.title, color: priorityColor(task.priority))
                        if let due = task.due { Pill(text: "Due: \(due)", color: .blue) }
                        if task.isPlanned(on: today) { Pill(text: "Today", color: Theme.accent) }
                        if showSource, let source = task.sourceTitle {
                            Label(sourceLabel(source), systemImage: "doc.text")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if task.origin == "document" { VerifiedBadge(verified: task.verified) }
                        }
                        if !task.steps.isEmpty {
                            Text("\(task.doneSteps.count)/\(task.steps.count) steps").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 8)
                Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Menu {
                    Picker("Priority", selection: Binding(get: { task.priority }, set: { task.priority = $0 })) {
                        ForEach(Priority.allCases) { Text($0.title).tag($0) }
                    }
                    if task.isPlanned(on: today) {
                        Button("Remove from today") { task.plannedFor = nil }
                    } else {
                        Button("Add to today") { task.plannedFor = today }
                    }
                    Button("Move to tomorrow") {
                        task.plannedFor = Calendar.current.date(byAdding: .day, value: 1, to: today)
                    }
                    Button("Plan steps with AI") { Task { await planSteps() } }
                    Divider()
                    Button("Delete", role: .destructive) {
                        Audit.log(context, kind: "task", detail: "Deleted task “\(task.title)”", space: task.space)
                        context.delete(task)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Details", text: $task.details, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...6)
                    if let quote = task.sourceQuote {
                        QuoteBlock(quote: quote, page: task.sourcePage, unit: task.sourceUnit ?? "Page", verified: task.verified)
                    }
                    if !task.steps.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Steps (AI suggestions)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(Array(task.steps.enumerated()), id: \.offset) { index, step in
                                Button {
                                    if let pos = task.doneSteps.firstIndex(of: index) {
                                        task.doneSteps.remove(at: pos)
                                    } else {
                                        task.doneSteps.append(index)
                                    }
                                } label: {
                                    HStack(alignment: .top) {
                                        Image(systemName: task.doneSteps.contains(index) ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(task.doneSteps.contains(index) ? Theme.accent : Color.secondary)
                                        Text(step).strikethrough(task.doneSteps.contains(index))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    HStack {
                        Button {
                            Task { await planSteps() }
                        } label: {
                            if planning { ProgressView().controlSize(.small) } else {
                                Label(task.steps.isEmpty ? "Plan steps with AI" : "Re-plan steps", systemImage: "sparkles")
                            }
                        }
                        .disabled(planning)
                        if let error { Text(error).font(.caption).foregroundStyle(Theme.danger).lineLimit(2) }
                    }
                }
                .padding(.leading, 32)
            }
        }
        .padding(.vertical, 6)
    }

    private func sourceLabel(_ source: String) -> String {
        guard let page = task.sourcePage else { return source }
        let unit = task.sourceUnit ?? "Page"
        return "\(source) · \(unit) \(page)"
    }

    private func toggleDone() {
        task.isDone.toggle()
        task.completedAt = task.isDone ? Date() : nil
        if task.isDone, task.plannedFor == nil { task.plannedFor = today }
        Audit.log(context, kind: "task",
                  detail: task.isDone ? "Completed “\(task.title)”" : "Reopened “\(task.title)”",
                  space: task.space)
    }

    private func planSteps() async {
        planning = true
        error = nil
        do {
            task.steps = try await Assistant.planSteps(for: task)
            task.doneSteps = []
            expanded = true
        } catch {
            self.error = error.localizedDescription
        }
        planning = false
    }
}
