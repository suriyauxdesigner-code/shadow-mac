import Foundation
import SwiftData
import UserNotifications

/// Task rules shared by every screen: status changes, repeats, reminders and quick-add shortcuts.
@MainActor
enum TaskService {

    // MARK: Status

    static func setStatus(_ task: TaskItem, _ status: TaskStatus, context: ModelContext) {
        let wasDone = task.isDone
        task.status = status
        if status == .done, !wasDone {
            if task.plannedFor == nil { task.plannedFor = Calendar.current.startOfDay(for: .now) }
            Reminders.cancel(task)
            spawnNextIfRecurring(task, context: context)
            Audit.log(context, kind: "task", detail: "Completed “\(task.title)”", space: task.space)
        } else if wasDone, status != .done {
            Reminders.schedule(task)
            Audit.log(context, kind: "task", detail: "Reopened “\(task.title)”", space: task.space)
        } else if status == .blocked {
            Audit.log(context, kind: "task", detail: "Marked “\(task.title)” as blocked", space: task.space)
        }
    }

    static func toggleDone(_ task: TaskItem, context: ModelContext) {
        setStatus(task, task.isDone ? .todo : .done, context: context)
    }

    static func delete(_ task: TaskItem, context: ModelContext) {
        Reminders.cancel(task)
        Audit.log(context, kind: "task", detail: "Deleted task “\(task.title)”", space: task.space)
        context.delete(task)
    }

    @discardableResult
    static func duplicate(_ task: TaskItem, context: ModelContext) -> TaskItem {
        let copy = TaskItem(title: task.title, space: task.space, origin: task.origin, priority: task.priority)
        copy.details = task.details
        copy.difficulty = task.difficulty
        copy.estimateMinutes = task.estimateMinutes
        copy.dueDate = task.dueDate
        copy.dueHasTime = task.dueHasTime
        copy.remind = task.remind
        copy.project = task.project
        copy.tags = task.tags
        copy.recurrence = task.recurrence
        copy.steps = task.steps
        copy.sourceTitle = task.sourceTitle
        copy.sourceQuote = task.sourceQuote
        copy.sourcePage = task.sourcePage
        copy.sourceUnit = task.sourceUnit
        copy.sourceDocumentID = task.sourceDocumentID
        copy.verified = task.verified
        context.insert(copy)
        Reminders.schedule(copy)
        return copy
    }

    // MARK: Repeats

    static func spawnNextIfRecurring(_ task: TaskItem, context: ModelContext) {
        guard task.recurrence != .none else { return }
        let base = task.dueDate ?? Date()
        guard let next = nextDate(after: base, rule: task.recurrence) else { return }
        let copy = duplicate(task, context: context)
        copy.dueDate = next
        copy.doneSteps = []
        copy.plannedFor = nil
        Reminders.schedule(copy)
    }

    nonisolated static func nextDate(after date: Date, rule: Recurrence) -> Date? {
        let cal = Calendar.current
        switch rule {
        case .none: return nil
        case .daily: return cal.date(byAdding: .day, value: 1, to: date)
        case .weekly: return cal.date(byAdding: .weekOfYear, value: 1, to: date)
        case .monthly: return cal.date(byAdding: .month, value: 1, to: date)
        case .weekdays:
            var next = cal.date(byAdding: .day, value: 1, to: date) ?? date
            while cal.isDateInWeekend(next) { next = cal.date(byAdding: .day, value: 1, to: next) ?? next }
            return next
        }
    }

    // MARK: Quick add ("Design review !high *hard ~2h #ux +Lune SDK ^tomorrow")

    struct Parsed {
        var title: String
        var priority: Priority?
        var difficulty: Difficulty?
        var estimate: Int?
        var tags: [String] = []
        var project: String?
        var due: Date?
    }

    static let quickAddHint = "Shortcuts: !urgent !high !low · *easy *hard · ~30m ~2h · #tag · +Project · ^today ^tomorrow ^fri"

    nonisolated static func parse(_ text: String) -> Parsed {
        var words: [String] = []
        var result = Parsed(title: "")
        var projectWords: [String] = []
        var inProject = false
        for raw in text.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            let lower = raw.lowercased()
            if lower.hasPrefix("+"), raw.count > 1 {
                inProject = true
                projectWords = [String(raw.dropFirst())]
                continue
            }
            if inProject, !raw.hasPrefix("!"), !raw.hasPrefix("*"), !raw.hasPrefix("~"), !raw.hasPrefix("#"), !raw.hasPrefix("^"),
               let first = raw.first, first.isUppercase {
                projectWords.append(raw)
                continue
            }
            inProject = false
            switch true {
            case lower == "!urgent" || lower == "!!!": result.priority = .urgent
            case lower == "!high" || lower == "!!": result.priority = .high
            case lower == "!medium" || lower == "!med": result.priority = .medium
            case lower == "!low": result.priority = .low
            case lower == "*easy": result.difficulty = .easy
            case lower == "*medium": result.difficulty = .medium
            case lower == "*hard": result.difficulty = .hard
            case lower.hasPrefix("~") && estimateMinutes(String(lower.dropFirst())) != nil:
                result.estimate = estimateMinutes(String(lower.dropFirst()))
            case lower.hasPrefix("#") && raw.count > 1:
                result.tags.append(String(raw.dropFirst()))
            case lower.hasPrefix("^") && dueDate(String(lower.dropFirst())) != nil:
                result.due = dueDate(String(lower.dropFirst()))
            default:
                words.append(raw)
            }
        }
        if !projectWords.isEmpty { result.project = projectWords.joined(separator: " ") }
        result.title = words.joined(separator: " ")
        if result.title.isEmpty { result.title = text.trimmingCharacters(in: .whitespaces) }
        return result
    }

    static func makeTask(from text: String, space: Space, origin: String, context: ModelContext,
                         defaults: (Priority, Difficulty)? = nil) -> TaskItem? {
        let parsed = parse(text)
        guard !parsed.title.isEmpty else { return nil }
        let task = TaskItem(title: parsed.title, space: space, origin: origin, priority: parsed.priority ?? defaults?.0 ?? .medium)
        task.difficulty = parsed.difficulty ?? defaults?.1 ?? .medium
        if let e = parsed.estimate { task.estimateMinutes = e }
        task.tags = parsed.tags
        if let p = parsed.project { task.project = p }
        if let d = parsed.due { task.dueDate = d }
        context.insert(task)
        Reminders.schedule(task)
        return task
    }

    nonisolated static func estimateMinutes(_ s: String) -> Int? {
        let digits = s.prefix { $0.isNumber || $0 == "." }
        guard let value = Double(digits), value > 0 else { return nil }
        let unit = s.dropFirst(digits.count)
        switch unit {
        case "m", "min", "mins": return Int(value)
        case "h", "hr", "hrs", "": return Int(value * 60)
        case "d", "day", "days": return Int(value * 8 * 60)
        default: return nil
        }
    }

    nonisolated static func dueDate(_ s: String) -> Date? {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        switch s {
        case "today", "tod": return today
        case "tomorrow", "tom", "tmr": return cal.date(byAdding: .day, value: 1, to: today)
        case "nextweek": return cal.date(byAdding: .day, value: 7, to: today)
        default: break
        }
        let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        if let index = days.firstIndex(where: { s.hasPrefix($0) }) {
            let weekday = index + 1
            var comps = DateComponents()
            comps.weekday = weekday
            return cal.nextDate(after: today, matching: comps, matchingPolicy: .nextTime)
        }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)
    }

    nonisolated static func formatEstimate(_ minutes: Int) -> String {
        guard minutes > 0 else { return "" }
        if minutes >= 8 * 60, minutes % (8 * 60) == 0 { return "\(minutes / (8 * 60))d" }
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    static let estimateOptions = [0, 15, 30, 45, 60, 90, 120, 180, 240, 480, 960]
}

// MARK: - Reminders (Mac notifications)

@MainActor
enum Reminders {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func schedule(_ task: TaskItem) {
        let center = UNUserNotificationCenter.current()
        let id = task.id.uuidString
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard task.remind, !task.isDone, let due = task.dueDate else { return }
        let cal = Calendar.current
        var fire = due
        if !task.dueHasTime {
            fire = cal.date(bySettingHour: 9, minute: 0, second: 0, of: due) ?? due
        }
        guard fire > Date() else { return }
        requestPermission()
        let content = UNMutableNotificationContent()
        content.title = task.dueHasTime ? "Due now: \(task.title)" : "Due today: \(task.title)"
        var bits: [String] = [task.priority.title + " priority"]
        if !task.project.isEmpty { bits.append(task.project) }
        if task.estimateMinutes > 0 { bits.append("about " + TaskService.formatEstimate(task.estimateMinutes)) }
        content.body = bits.joined(separator: " · ")
        content.sound = .default
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let request = UNNotificationRequest(identifier: id, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
        center.add(request)
    }

    static func cancel(_ task: TaskItem) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [task.id.uuidString])
    }
}

/// Shows reminders even while Shadow is the front app.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
