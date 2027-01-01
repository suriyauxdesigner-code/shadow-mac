import Foundation
import SwiftData

/// One-time move to the v2 structure. Nothing is deleted.
/// - Spaces go: Personal and Study items move into Work (commitments get a "Personal" / "Study" tag).
/// - Open Feedback tracker items become commitments.
enum V2Migration {
    /// Per store: the demo store and your own store each migrate once.
    private static var key: String { UserDefaults.standard.bool(forKey: "demoMode") ? "v2MigrationDone-demo" : "v2MigrationDone" }

    @MainActor
    static func runIfNeeded(_ context: ModelContext) {
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let work = Space.work.rawValue
        var moved = 0

        func move<T: PersistentModel>(_ type: T.Type, _ get: (T) -> String, _ set: (T) -> Void) {
            for item in (try? context.fetch(FetchDescriptor<T>())) ?? [] where get(item) != work {
                set(item); moved += 1
            }
        }

        for t in (try? context.fetch(FetchDescriptor<TaskItem>())) ?? [] where t.spaceRaw != work {
            let label = t.spaceRaw == Space.personal.rawValue ? "Personal" : "Study"
            if !t.tags.contains(label) { t.tags.append(label) }
            t.spaceRaw = work
            moved += 1
        }
        move(Note.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(StoredDocument.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(DayEntry.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(AuditEvent.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(Achievement.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(Meeting.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(Decision.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(IndexChunk.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(AskEntry.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(PlanBlock.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(WorkSession.self, { $0.spaceRaw }, { $0.spaceRaw = work })
        move(ScreenshotItem.self, { $0.spaceRaw }, { $0.spaceRaw = work })

        // Feedback tracker → commitments (the page is gone).
        var converted = 0
        for f in (try? context.fetch(FetchDescriptor<FeedbackEntry>())) ?? [] {
            f.spaceRaw = work
            guard !f.isAddressed else { continue }
            let title = f.screen.isEmpty ? f.comment : "\(f.screen): \(f.comment)"
            let task = TaskItem(title: String(title.prefix(200)), space: .work, origin: "feedback")
            if !f.fromWho.isEmpty { task.details = "Feedback from \(f.fromWho)" }
            if !task.tags.contains("Feedback") { task.tags.append("Feedback") }
            context.insert(task)
            f.isAddressed = true
            converted += 1
        }

        try? context.save()
        UserDefaults.standard.set(work, forKey: "currentSpace")
        UserDefaults.standard.set(true, forKey: key)
        if moved > 0 || converted > 0 {
            Audit.log(context, kind: "migration",
                      detail: "Moved to Shadow v2: \(moved) item(s) from Personal/Study into Work, \(converted) feedback item(s) now commitments",
                      space: .work)
        }
    }
}
