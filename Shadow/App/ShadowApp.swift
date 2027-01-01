import SwiftUI
import SwiftData
import UserNotifications

@main
struct ShadowApp: App {
    @State private var lock = AppLock()

    init() {
        FontLoader.registerBundledFonts()
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
    }

    var body: some Scene {
        WindowGroup("Shadow", id: "main") {
            LockGate(lock: lock) {
                RootView()
                    .overlay(alignment: .bottomTrailing) { AISetupCard() }
                    .task { await Startup.run() }
            }
            .frame(minWidth: 1180, minHeight: 720)
            .font(.sBody)
            .foregroundStyle(Theme.ink)
            .tint(Theme.accent)
        }
        .modelContainer(Persistence.container)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { AppNav.shared.go(.settings) }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .newItem) {
                Button("Search, jump or ask…") { AppNav.shared.showPalette = true }
                    .keyboardShortcut("k", modifiers: .command)
                Button("New note") { AppNav.shared.go(.notes, action: .newNote) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New decision") { AppNav.shared.go(.decisions, action: .newDecision) }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Add documents…") { AppNav.shared.go(.library, action: .importDocument) }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Record a meeting") {
                    AppNav.shared.go(.meetings)
                    Task { await MeetingRecorder.shared.start() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            CommandMenu("Go") {
                ForEach(Array(SidebarItem.allCases.enumerated()), id: \.element) { index, item in
                    if index < 9 {
                        Button(item.title) { AppNav.shared.go(item) }
                            .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    } else {
                        Button(item.title) { AppNav.shared.go(item) }
                    }
                }
            }
        }

        MenuBarExtra {
            MenuBarView()
                .modelContainer(Persistence.container)
                .font(.sBody)
                .tint(Theme.accent)
                .overlayHost()
        } label: {
            MenuBarLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

/// Starts the background helpers once: local AI, speech model, call detection, shortcuts, watchers, index.
@MainActor
enum Startup {
    private static var done = false

    /// Decisions made before v1.1 get DEC-numbers in date order.
    @MainActor
    static func numberDecisions(_ context: ModelContext) {
        let all = ((try? context.fetch(FetchDescriptor<Decision>())) ?? []).sorted { $0.decidedAt < $1.decidedAt }
        var next = max(100, all.map(\.number).max() ?? 100) + 1
        var changed = false
        for d in all where d.number == 0 {
            d.number = next; next += 1; changed = true
        }
        if changed { try? context.save() }
    }

    /// New installs start with the smaller, faster model (3.3 GB). Existing setups keep theirs.
    @MainActor
    private static func chooseStarterModel(_ context: ModelContext) {
        let d = UserDefaults.standard
        guard d.string(forKey: "ollamaModel") == nil, !FileStore.isDemo, !Welcome.done else { return }
        let meetings = (try? context.fetchCount(FetchDescriptor<Meeting>())) ?? 0
        let tasks = (try? context.fetchCount(FetchDescriptor<TaskItem>())) ?? 0
        guard meetings + tasks == 0, Commitments.myName.isEmpty else { return }
        d.set("qwen3.5:4b", forKey: "ollamaModel")
    }

    static func run() async {
        guard !done else { return }
        done = true
        AppAppearance.apply()
        // First launch of a GitHub build: sign it with this Mac's key and reopen, before asking for any permission.
        if await LocalSigner.prepareAtLaunch() { return }
        let container = Persistence.container
        MeetingRecorder.shared.startMonitoring(container: container)
        DictationController.shared.container = container
        DictationController.shared.registerShortcuts()
        WritingAssistant.shared.start()
        await numberDecisions(container.mainContext)
        await chooseStarterModel(container.mainContext)
        await DemoSeeder.shared.seedIfNeeded()
        await V2Migration.runIfNeeded(container.mainContext)
        await MenuBarStatus.shared.start()
        await FollowThrough.shared.start()
        await Retention.run(container.mainContext)
        // v2: the Figma helper and Screenshot inbox pages are gone, so their watchers no longer run.
        Updater.shared.checkInBackground()
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await AIRuntime.shared.ensureReady()
        // Speech model and search index prepare quietly in the background.
        Task { await SpeechEngine.shared.prepare() }
        Task {
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            await Indexer.shared.refresh(context: container.mainContext)
        }
    }
}

/// Shared database. Lives in ~/Library/Application Support/Shadow/
enum Persistence {
    static let container: ModelContainer = {
        let schema = Schema([
            Note.self,
            StoredDocument.self,
            TaskItem.self,
            DayEntry.self,
            AuditEvent.self,
            Achievement.self,
            FeedbackEntry.self,
            Meeting.self,
            Decision.self,
            IndexChunk.self,
            AskEntry.self,
            DictationEntry.self,
            VocabWord.self,
            PlanBlock.self,
            WorkSession.self,
            ScreenshotItem.self,
            DesignCheck.self,
        ])
        let url = FileStore.dataRoot.appendingPathComponent("Shadow.store")
        let config = ModelConfiguration("Shadow", schema: schema, url: url)
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Shadow could not open its database: \(error)")
        }
    }()
}
