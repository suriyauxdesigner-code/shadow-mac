import SwiftUI
import SwiftData

enum SidebarItem: String, Hashable, CaseIterable {
    case today, tasks, library, notes, feedback, wins, tools, evidence
    case meetings, decisions, ask, planner, dictation

    var title: String {
        switch self {
        case .today: return "Today"
        case .tasks: return "Tasks"
        case .library: return "Library"
        case .notes: return "Notes"
        case .feedback: return "Feedback tracker"
        case .wins: return "Achievements"
        case .tools: return "Writing tools"
        case .evidence: return "Evidence log"
        case .meetings: return "Meetings"
        case .decisions: return "Decisions"
        case .ask: return "Ask"
        case .planner: return "Planner"
        case .dictation: return "Dictation"
        }
    }

    var icon: String {
        switch self {
        case .today: return "sun.max"
        case .tasks: return "checklist"
        case .library: return "books.vertical"
        case .notes: return "note.text"
        case .feedback: return "bubble.left.and.text.bubble.right"
        case .wins: return "trophy"
        case .tools: return "wand.and.stars"
        case .evidence: return "checkmark.shield"
        case .meetings: return "waveform"
        case .decisions: return "signpost.right.and.left"
        case .ask: return "sparkle.magnifyingglass"
        case .planner: return "calendar"
        case .dictation: return "mic"
        }
    }

    /// Which build phase brings this section.
    var comingIn: String? {
        switch self {
        case .meetings: return "Phase 2"
        case .decisions, .ask: return "Phase 3"
        case .dictation: return "Phase 4"
        case .planner: return "Phase 5"
        default: return nil
        }
    }
}

struct RootView: View {
    @AppStorage("currentSpace") private var spaceRaw = Space.work.rawValue
    @State private var selection: SidebarItem? = .today

    private var space: Space { Space(rawValue: spaceRaw) ?? .work }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Your day") {
                    row(.today); row(.tasks)
                }
                Section("Knowledge") {
                    row(.library); row(.notes)
                }
                Section("Work tools") {
                    row(.feedback); row(.wins); row(.tools)
                }
                Section("Proof") {
                    row(.evidence)
                }
                Section("Coming next") {
                    ForEach([SidebarItem.meetings, .decisions, .ask, .dictation, .planner], id: \.self) { item in
                        HStack {
                            Label(item.title, systemImage: item.icon)
                            Spacer()
                            Text(item.comingIn ?? "").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(.secondary)
                        .tag(item)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
            .safeAreaInset(edge: .top) {
                Picker("Space", selection: $spaceRaw) {
                    ForEach(Space.allCases) { s in
                        Text(s.title).tag(s.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        } detail: {
            detail
                .id(spaceRaw) // reload views when switching space
        }
    }

    private func row(_ item: SidebarItem) -> some View {
        Label(item.title, systemImage: item.icon).tag(item)
    }

    @ViewBuilder
    private var detail: some View {
        switch selection ?? .today {
        case .today: TodayView(space: space)
        case .tasks: TasksView(space: space)
        case .library: LibraryView(space: space)
        case .notes: NotesView(space: space)
        case .feedback: FeedbackTrackerView(space: space)
        case .wins: AchievementsView(space: space)
        case .tools: WritingToolsView(space: space)
        case .evidence: EvidenceLogView(space: space)
        case let item: ComingSoonView(item: item)
        }
    }
}

struct ComingSoonView: View {
    var item: SidebarItem

    var body: some View {
        EmptyState(icon: item.icon,
                   title: "\(item.title) arrives in \(item.comingIn ?? "a later phase")",
                   message: "This section is planned and will appear here once that phase is built.")
    }
}
