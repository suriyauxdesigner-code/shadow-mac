import SwiftUI
import SwiftData
import AppKit

/// Quick capture from the menu bar: add a task or note without opening the main window.
struct MenuBarView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.openWindow) private var openWindow
    @AppStorage("currentSpace") private var spaceRaw = Space.work.rawValue
    @Query(sort: \TaskItem.createdAt) private var allTasks: [TaskItem]

    enum Kind: String, CaseIterable, Identifiable { case task = "Task", note = "Note", log = "Log"; var id: String { rawValue } }

    @State private var kind: Kind = .task
    @State private var text = ""
    @State private var confirmation: String?
    @FocusState private var focused: Bool

    private var space: Space { Space(rawValue: spaceRaw) ?? .work }
    private var today: Date { Calendar.current.startOfDay(for: .now) }
    private var todays: [TaskItem] {
        allTasks.filter { $0.spaceRaw == spaceRaw && $0.isPlanned(on: today) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Shadow").font(.headline)
                Spacer()
                Picker("", selection: $spaceRaw) {
                    ForEach(Space.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .labelsHidden()
                .fixedSize()
            }

            Picker("", selection: $kind) {
                ForEach(Kind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)

            HStack {
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let confirmation { Text(confirmation).font(.caption).foregroundStyle(.secondary) }
            }

            Divider()

            let done = todays.filter(\.isDone).count
            Text("Today: \(done) of \(todays.count) done").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(todays.filter { !$0.isDone }.prefix(5)) { task in
                Button {
                    task.isDone = true
                    task.completedAt = Date()
                    Audit.log(context, kind: "task", detail: "Completed “\(task.title)”", space: task.space)
                } label: {
                    HStack(alignment: .top) {
                        Image(systemName: "circle").foregroundStyle(.secondary)
                        Text(task.title).lineLimit(2).multilineTextAlignment(.leading)
                    }
                }
                .buttonStyle(.plain)
            }

            Divider()

            HStack {
                Button("Open Shadow") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320)
        .onAppear { focused = true }
    }

    private var placeholder: String {
        switch kind {
        case .task: return "Add a task for today…"
        case .note: return "Jot a quick note…"
        case .log: return "Log what you just did…"
        }
    }

    private func save() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        switch kind {
        case .task:
            let task = TaskItem(title: value, space: space, origin: "quick")
            task.plannedFor = today
            context.insert(task)
            confirmation = "Task added to today"
        case .note:
            context.insert(Note(body: value, space: space))
            confirmation = "Note saved"
        case .log:
            let days = (try? context.fetch(FetchDescriptor<DayEntry>())) ?? []
            let entry = days.first { $0.spaceRaw == space.rawValue && Calendar.current.isDate($0.day, inSameDayAs: today) } ?? {
                let e = DayEntry(day: today, space: space)
                context.insert(e)
                return e
            }()
            entry.logLines.append("\(Date.now.formatted(date: .omitted, time: .shortened)) · \(value)")
            confirmation = "Logged"
        }
        try? context.save()
        text = ""
    }
}
