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
                    .task {
                        Updater.shared.checkInBackground()
                        await AIRuntime.shared.ensureReady()
                    }
            }
            .frame(minWidth: 1120, minHeight: 700)
            .font(.sBody)
            .foregroundStyle(Theme.ink)
            .tint(Theme.accent)
        }
        .modelContainer(Persistence.container)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Search, jump or ask…") { AppNav.shared.showPalette = true }
                    .keyboardShortcut("k", modifiers: .command)
                Button("New note") { AppNav.shared.go(.notes, action: .newNote) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Add documents…") { AppNav.shared.go(.library, action: .importDocument) }
                    .keyboardShortcut("o", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarView()
                .modelContainer(Persistence.container)
                .font(.sBody)
                .tint(Theme.accent)
        } label: {
            Image(systemName: "circle.hexagongrid.fill")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .modelContainer(Persistence.container)
                .tint(Theme.accent)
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
        ])
        let url = FileStore.appSupport.appendingPathComponent("Shadow.store")
        let config = ModelConfiguration("Shadow", schema: schema, url: url)
        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Shadow could not open its database: \(error)")
        }
    }()
}
