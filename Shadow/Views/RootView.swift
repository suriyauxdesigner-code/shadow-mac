import SwiftUI
import SwiftData
import AppKit

enum SidebarItem: String, Hashable, CaseIterable {
    case today, inbox, tasks, planner, meetings, library, notes
    case decisions, ask
    case feedback, wins, tools, dictation, screenshots, evidence
    case settings

    var title: String {
        switch self {
        case .today: return "Home"
        case .inbox: return "Inbox"
        case .tasks: return "Tasks"
        case .planner: return "Planner"
        case .meetings: return "Meetings"
        case .library: return "Library"
        case .notes: return "Notes"
        case .decisions: return "Decisions"
        case .ask: return "Ask"
        case .feedback: return "Feedback tracker"
        case .wins: return "Achievements"
        case .tools: return "Writing tools"
        case .dictation: return "Dictation"
        case .screenshots: return "Screenshot inbox"
        case .evidence: return "Evidence log"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .today: return "house"
        case .inbox: return "tray"
        case .tasks: return "checklist"
        case .planner: return "calendar"
        case .meetings: return "waveform"
        case .library: return "books.vertical"
        case .notes: return "note.text"
        case .decisions: return "signpost.right.and.left"
        case .ask: return "sparkle.magnifyingglass"
        case .feedback: return "bubble.left.and.text.bubble.right"
        case .wins: return "trophy"
        case .tools: return "wand.and.stars"
        case .dictation: return "mic"
        case .screenshots: return "camera.viewfinder"
        case .evidence: return "checkmark.shield"
        case .settings: return "gearshape"
        }
    }

    static let main: [SidebarItem] = [.today, .inbox, .decisions, .meetings, .library, .ask]
    static let work: [SidebarItem] = [.tasks, .planner, .notes]
    static let toolItems: [SidebarItem] = [.tools, .dictation, .screenshots, .feedback, .wins, .evidence]
}

enum PendingAction: Equatable {
    case newNote, importDocument, focusPlan, newDecision
}

/// App-wide navigation state (sidebar selection, ⌘K palette, "New" menu actions).
@MainActor
@Observable
final class AppNav {
    static let shared = AppNav()
    var selection: SidebarItem = .today
    var pending: PendingAction?
    /// Text to drop into the next screen's search box (from ⌘K or a project in the sidebar).
    var searchSeed: String?
    var showPalette = false
    var openDecisionID: UUID?
    var focusMeetingID: UUID?
    var focusMeetingTime: Double?

    func go(_ item: SidebarItem, search: String? = nil, action: PendingAction? = nil) {
        searchSeed = search
        selection = item
        pending = action
    }

    func takeSeed() -> String? {
        defer { searchSeed = nil }
        return searchSeed
    }
}

var appVersion: String {
    let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    return "v\(v)"
}

struct RootView: View {
    @AppStorage("currentSpace") private var spaceRaw = Space.work.rawValue
    @State private var nav = AppNav.shared

    private var space: Space { Space(rawValue: spaceRaw) ?? .work }

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(space: space, spaceRaw: $spaceRaw)
                .frame(width: 248)
            Rectangle().fill(Theme.line).frame(width: 1)
            VStack(spacing: 0) {
                TopBar(title: nav.selection.title)
                detail
                    .id("\(spaceRaw)-\(nav.selection.rawValue)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.canvas)
        }
        .background(Theme.bg)
        .ignoresSafeArea(.container, edges: .top)
        .buttonStyle(.shadowSecondarySmall)
        .shadowSheet(isPresented: $nav.showPalette, width: 620) {
            CommandPalette(space: space)
        }
        .overlayHost()
    }

    @ViewBuilder
    private var detail: some View {
        switch nav.selection {
        case .today: TodayView(space: space)
        case .inbox: InboxView(space: space)
        case .tasks: TasksView(space: space)
        case .library: LibraryView(space: space)
        case .notes: NotesView(space: space)
        case .feedback: FeedbackTrackerView(space: space)
        case .wins: AchievementsView(space: space)
        case .tools: WritingToolsView(space: space)
        case .evidence: EvidenceLogView(space: space)
        case .planner: PlannerView(space: space)
        case .meetings: MeetingsView(space: space)
        case .decisions: DecisionsView(space: space)
        case .ask: AskView(space: space)
        case .dictation: DictationView()
        case .screenshots: ScreenshotInboxView(space: space)
        case .settings: SettingsView()
        }
    }
}

// MARK: - Sidebar (Figma "Sidebar")

struct SidebarView: View {
    let space: Space
    @Binding var spaceRaw: String
    @State private var nav = AppNav.shared
    @State private var runtime = AIRuntime.shared
    @State private var updater = Updater.shared

    @Query private var tasks: [TaskItem]
    @Query private var docs: [StoredDocument]
    @Query private var notes: [Note]
    @Query private var feedback: [FeedbackEntry]
    @Query private var meetings: [Meeting]
    @Query private var shots: [ScreenshotItem]
    @Query private var decisions: [Decision]
    @State private var recorder = MeetingRecorder.shared
    @AppStorage("toolsCollapsed") private var toolsCollapsed = false

    private var openTasks: Int { tasks.filter { $0.spaceRaw == space.rawValue && !$0.isDone }.count }
    private var docCount: Int { docs.filter { $0.spaceRaw == space.rawValue }.count }
    private var noteCount: Int { notes.filter { $0.spaceRaw == space.rawValue }.count }
    private var openFeedback: Int { feedback.filter { $0.spaceRaw == space.rawValue && !$0.isAddressed }.count }
    private var processingMeetings: Int { meetings.filter { $0.spaceRaw == space.rawValue && ($0.status == "transcribing" || $0.status == "writing") }.count }
    private var inboxUnread: Int {
        let read = Inbox.read
        return Inbox.items(decisions, space: space).filter { !read.contains($0.id) }.count
    }
    private var decisionCount: Int { decisions.filter { $0.spaceRaw == space.rawValue }.count }
    private var inboxShots: Int { shots.filter { $0.spaceRaw == space.rawValue && $0.status == "inbox" }.count }

    private var projectCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for d in docs where d.spaceRaw == space.rawValue {
            let p = d.project.trimmingCharacters(in: .whitespaces)
            if !p.isEmpty { counts[p, default: 0] += 1 }
        }
        return counts
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("shadow.")
                        .font(.sBrand)
                        .tightTracking(22, percent: -3)
                        .foregroundStyle(Theme.ink)
                        .padding(.leading, 10)
                        .padding(.top, 44)
                        .padding(.bottom, 16)

                    workspaceCard
                        .padding(.bottom, 18)

                    if recorder.isRecording {
                        Button { nav.go(.meetings) } label: {
                            HStack(spacing: 10) {
                                Circle().fill(Theme.red).frame(width: 8, height: 8)
                                TimelineView(.periodic(from: .now, by: 1)) { _ in
                                    Text("Recording · \(formatClock(Date().timeIntervalSince(recorder.startedAt ?? Date())))")
                                        .font(.sBodySStrong).monospacedDigit().foregroundStyle(Theme.redText)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 12).frame(height: 38)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.redSoft))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 10)
                    }

                    VStack(spacing: 2) {
                        navRow(.today)
                        navRow(.inbox, count: inboxUnread, alert: inboxUnread > 0)
                        navRow(.decisions, count: decisionCount)
                        navRow(.meetings, count: processingMeetings, alert: false)
                        navRow(.library, count: docCount)
                        navRow(.ask)
                    }

                    sectionTitle("Work")
                    VStack(spacing: 2) {
                        navRow(.tasks, count: openTasks)
                        navRow(.planner)
                        navRow(.notes, count: noteCount)
                    }

                    Button { withAnimation(.easeOut(duration: 0.15)) { toolsCollapsed.toggle() } } label: {
                        HStack(spacing: 6) {
                            Text("Tools").font(.sCaption).foregroundStyle(Theme.muted)
                            Image(systemName: toolsCollapsed ? "chevron.right" : "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.muted)
                            Spacer()
                        }
                        .padding(.leading, 12).padding(.top, 22).padding(.bottom, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if !toolsCollapsed {
                        VStack(spacing: 2) {
                            navRow(.tools)
                            navRow(.dictation)
                            navRow(.screenshots, count: inboxShots, alert: inboxShots > 0)
                            navRow(.feedback, count: openFeedback, alert: openFeedback > 0)
                            navRow(.wins)
                            navRow(.evidence)
                        }
                    }
                    VStack(spacing: 2) { navRow(.settings) }.padding(.top, 10)

                    let counts = projectCounts
                    let names = counts.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                    if !names.isEmpty {
                        sectionTitle("Projects")
                        VStack(spacing: 2) {
                            ForEach(names, id: \.self) { name in
                                let count = counts[name] ?? 0
                                Button {
                                    nav.go(.library, search: name)
                                } label: {
                                    HStack(spacing: 12) {
                                        RoundedRectangle(cornerRadius: 3).fill(projectColor(name)).frame(width: 9, height: 9)
                                            .frame(width: 18)
                                        Text(name).font(.sBody).foregroundStyle(Theme.gray).lineLimit(1)
                                        Spacer()
                                        Text("\(count)").font(.sCaption).foregroundStyle(Theme.muted)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 34)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                }
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
            }

            VStack(spacing: 10) {
                switch updater.phase {
                case .available(let version, _):
                    Button {
                        Task { await updater.installUpdate() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Update to v\(version)").font(.sBodySStrong).foregroundStyle(Theme.ink)
                                Text("Installs and reopens Shadow").font(.sCaption).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.accentSoft))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                case .downloading(let f):
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Downloading update · \(Int(f * 100))%").font(.sCaption).foregroundStyle(Theme.gray)
                        ProgressBar(value: f)
                    }
                case .installing:
                    Text("Installing update…").font(.sCaption).foregroundStyle(Theme.gray)
                default:
                    EmptyView()
                }
                aiStatus
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
        .background(Theme.bg)
    }

    // Workspace switcher (Figma "Workspace" card) — Work / Personal / Study.
    private var workspaceCard: some View {
        Menu {
            ForEach(Space.allCases) { s in
                Button {
                    spaceRaw = s.rawValue
                } label: {
                    if s == space { Label(s.title, systemImage: "checkmark") } else { Text(s.title) }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Text(String(space.title.prefix(1)))
                    .font(.sBodySStrong)
                    .foregroundStyle(Theme.bg)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.ink))
                VStack(alignment: .leading, spacing: 1) {
                    Text(space.title).font(.sBodySStrong).foregroundStyle(Theme.ink)
                    Text(spaceSubtitle).font(.sCaption).foregroundStyle(Theme.muted)
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.soft))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    private var spaceSubtitle: String {
        switch space {
        case .work: return "Work space"
        case .personal: return "Personal space"
        case .study: return "Study space"
        }
    }

    private func navRow(_ item: SidebarItem, count: Int? = nil, alert: Bool = false) -> some View {
        Button { nav.go(item) } label: {
            rowLabel(icon: item.icon, title: item.title, selected: nav.selection == item, count: count, alert: alert)
        }
        .buttonStyle(.plain)
    }

    private func rowLabel(icon: String, title: String, selected: Bool, count: Int? = nil, alert: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 18)
            Text(title).font(selected ? .sBodyStrong : .sBody)
            Spacer()
            if let count, count > 0 { CountBadge(value: count, alert: alert) }
        }
        .foregroundStyle(selected ? Theme.ink : Theme.gray)
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Theme.soft2 : .clear))
        .contentShape(Rectangle())
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.sCaption)
            .foregroundStyle(Theme.muted)
            .padding(.leading, 12)
            .padding(.top, 22)
            .padding(.bottom, 6)
    }

    private var aiStatus: some View {
        HStack(spacing: 8) {
            Circle().fill(aiColor).frame(width: 7, height: 7)
            Text(aiText).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1)
            Spacer()
            Text(appVersion).font(.sMicro).foregroundStyle(Theme.muted)
        }
        .help("Shadow’s AI runs on this Mac. Nothing you add is sent online.")
    }

    private var aiColor: Color {
        switch runtime.phase {
        case .ready: return Theme.accent
        case .failed: return Theme.red
        default: return Theme.orange
        }
    }

    private var aiText: String {
        switch runtime.phase {
        case .ready: return "Local AI ready · \(AISettings.displayName(AISettings.model))"
        case .failed: return "AI setup paused"
        case .downloadingModel(let f, _): return "Downloading AI · \(Int(f * 100))%"
        case .downloadingRuntime(let f): return "Installing AI · \(Int(f * 100))%"
        default: return "Starting local AI…"
        }
    }
}

// MARK: - Top bar (Figma "Top bar": title · search ⌘K · bell · New)

struct TopBar: View {
    var title: String
    @State private var nav = AppNav.shared
    @State private var showActivity = false

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.sBodySStrong).foregroundStyle(Theme.ink)
            Spacer()
            Button { nav.showPalette = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    Text("Search, jump or ask…").font(.sBodyS).foregroundStyle(Theme.muted)
                    Spacer()
                    Kbd(text: "⌘K")
                }
                .padding(.horizontal, 12)
                .frame(width: 340, height: 38)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            AppearanceButton()

            Button { showActivity.toggle() } label: {
                Image(systemName: "bell")
            }
            .buttonStyle(IconButtonStyle())
            .shadowPopover(isPresented: $showActivity, width: 360) {
                ActivityPopover()
            }

            Menu {
                Button { nav.go(.today, action: .focusPlan) } label: { Label("New task for today", systemImage: "checklist") }
                Button { nav.go(.library, action: .importDocument) } label: { Label("Add documents…", systemImage: "doc.badge.plus") }
                Button { nav.go(.notes, action: .newNote) } label: { Label("New note", systemImage: "square.and.pencil") }
                Button { nav.go(.decisions, action: .newDecision) } label: { Label("New decision", systemImage: "signpost.right") }
                MenuDivider()
                Button {
                    nav.go(.meetings)
                    Task { await MeetingRecorder.shared.start() }
                } label: { Label("Record a meeting", systemImage: "record.circle") }
                Button { FloatingPanels.shared.toggleQuickCapture() } label: { Label("Quick capture", systemImage: "bolt") }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                    Text("New").font(.sBodyStrong)
                }
                .foregroundStyle(Theme.bg)
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.ink))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.leading, 28)
        .padding(.trailing, 24)
        .frame(height: 64)
        .background(Theme.canvas)
    }
}

struct ActivityPopover: View {
    @Query(sort: \AuditEvent.at, order: .reverse) private var events: [AuditEvent]
    @State private var runtime = AIRuntime.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Activity").font(.sTitleM).foregroundStyle(Theme.ink)
            AISetupStatusRow()
            Rectangle().fill(Theme.line).frame(height: 1)
            if events.isEmpty {
                Text("Nothing yet. Imports, summaries and changes show up here.")
                    .font(.sBodyS).foregroundStyle(Theme.gray)
            } else {
                ForEach(events.prefix(8)) { e in
                    HStack(alignment: .top, spacing: 8) {
                        Circle().fill(Theme.line2).frame(width: 6, height: 6).padding(.top, 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.detail).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(2)
                            Text(e.at.formatted(date: .abbreviated, time: .shortened)).font(.sCaption).foregroundStyle(Theme.muted)
                        }
                    }
                }
                Button("Open evidence log") { AppNav.shared.go(.evidence) }
                    .buttonStyle(.shadowGhostSmall)
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

// MARK: - ⌘K palette (Figma "Ask / ⌘K")

struct CommandPalette: View {
    let space: Space
    @Environment(\.closeModal) private var dismiss
    @State private var query = ""
    @FocusState private var focused: Bool

    @Query private var tasks: [TaskItem]
    @Query private var docs: [StoredDocument]
    @Query private var notes: [Note]

    private struct Hit {
        let icon: String
        let title: String
        let subtitle: String
        let action: () -> Void
    }

    private var hits: [Hit] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [Hit] = []
        let nav = AppNav.shared
        for item in SidebarItem.allCases where q.isEmpty || item.title.localizedCaseInsensitiveContains(q) {
            out.append(Hit(icon: item.icon, title: item.title, subtitle: "Go to", action: { nav.go(item) }))
        }
        if q.isEmpty {
            out.append(Hit(icon: "plus", title: "New note", subtitle: "Create", action: { nav.go(.notes, action: .newNote) }))
            out.append(Hit(icon: "doc.badge.plus", title: "Add documents", subtitle: "Create", action: { nav.go(.library, action: .importDocument) }))
            return out
        }
        for t in tasks where t.spaceRaw == space.rawValue && t.title.localizedCaseInsensitiveContains(q) {
            out.append(Hit(icon: t.isDone ? "checkmark.circle" : "circle", title: t.title, subtitle: "Task", action: { nav.go(.tasks, search: t.title) }))
        }
        for d in docs where d.spaceRaw == space.rawValue && (d.title.localizedCaseInsensitiveContains(q) || d.project.localizedCaseInsensitiveContains(q)) {
            out.append(Hit(icon: "doc.text", title: d.title, subtitle: d.project.isEmpty ? "Document" : "Document · \(d.project)", action: { nav.go(.library, search: d.title) }))
        }
        for n in notes where n.spaceRaw == space.rawValue && (n.title.localizedCaseInsensitiveContains(q) || n.body.localizedCaseInsensitiveContains(q)) {
            out.append(Hit(icon: "note.text", title: n.displayTitle, subtitle: "Note", action: { nav.go(.notes, search: q) }))
        }
        out.insert(Hit(icon: "sparkle.magnifyingglass", title: "Ask: “\(q)”", subtitle: "Answer from your sources", action: { nav.go(.ask, search: q) }), at: 0)
        out.append(Hit(icon: "doc.text.magnifyingglass", title: "Search documents for “\(q)”", subtitle: "Full text", action: { nav.go(.library, search: q) }))
        return Array(out.prefix(14))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Search, jump or ask…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.sTitleM)
                    .focused($focused)
                    .onSubmit { run(hits.first) }
                Kbd(text: "esc")
            }
            .padding(.horizontal, 18)
            .frame(height: 56)
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                VStack(spacing: 2) {
                    let list = hits
                    ForEach(Array(list.enumerated()), id: \.offset) { index, hit in
                        Button { run(hit) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: hit.icon).font(.system(size: 13)).foregroundStyle(Theme.gray).frame(width: 18)
                                Text(hit.title).font(.sBody).foregroundStyle(Theme.ink).lineLimit(1)
                                Spacer()
                                Text(hit.subtitle).font(.sCaption).foregroundStyle(Theme.muted)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(RoundedRectangle(cornerRadius: 10).fill(index == 0 ? Theme.soft : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
            .frame(height: 360)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Text("↩ open · type a question to Ask your documents").font(.sCaption).foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding(.horizontal, 18)
            .frame(height: 36)
        }
        .frame(width: 620)
        .background(Theme.card)
        .onAppear { focused = true }
        .onExitCommand { dismiss() }
    }

    private func run(_ hit: Hit?) {
        guard let hit else { return }
        dismiss()
        hit.action()
    }
}

// MARK: - Hooks for "New" menu, ⌘K and sidebar projects

struct NavActions: ViewModifier {
    var action: PendingAction?
    var perform: () -> Void
    var seed: ((String) -> Void)?
    @State private var nav = AppNav.shared

    func body(content: Content) -> some View {
        content
            .onAppear(perform: handle)
            .onChange(of: nav.pending) { handle() }
            .onChange(of: nav.searchSeed) { handle() }
    }

    private func handle() {
        if let seed, let text = nav.searchSeed {
            nav.searchSeed = nil
            seed(text)
        }
        if let action, nav.pending == action {
            nav.pending = nil
            DispatchQueue.main.async { perform() }
        }
    }
}

extension View {
    func navActions(_ action: PendingAction? = nil, perform: @escaping () -> Void = {}, seed: ((String) -> Void)? = nil) -> some View {
        modifier(NavActions(action: action, perform: perform, seed: seed))
    }
}


/// Light / dark button in the top bar. "System" (follow macOS) lives in Settings → General.
enum AppAppearance {
    static var mode: String { UserDefaults.standard.string(forKey: "appearance") ?? "system" }

    @MainActor
    static func apply(_ mode: String? = nil) {
        switch mode ?? Self.mode {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: NSApp.appearance = nil
        }
    }

    @MainActor
    static var isDark: Bool {
        (NSApp.appearance ?? NSApp.effectiveAppearance).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

struct AppearanceButton: View {
    @AppStorage("appearance") private var mode = "system"
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {
            let next = scheme == .dark ? "light" : "dark"
            withAnimation(.easeInOut(duration: 0.2)) { mode = next }
            AppAppearance.apply(next)
        } label: {
            Image(systemName: scheme == .dark ? "sun.max" : "moon")
        }
        .buttonStyle(IconButtonStyle())
        .help(scheme == .dark ? "Switch to light mode" : "Switch to dark mode")
    }
}
