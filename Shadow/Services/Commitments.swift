import Foundation
import SwiftData
import AppKit

/// Commitments: promises you made, mostly pulled from meetings. Company tools stay the source of
/// truth, so everything here can be copied out (Jira, Slack, email).
enum Commitments {
    // MARK: Who said it

    /// Your name as people say it in meetings (Settings → General). Used to spot your promises.
    static var myName: String { UserDefaults.standard.string(forKey: "myName") ?? "" }

    /// True when a meeting action looks like something *you* promised.
    static func isMine(_ action: MeetingAction) -> Bool {
        let owner = (action.owner ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let mine = ["", "me", "you", "i", "myself"].contains(owner)
            || (!myName.isEmpty && owner.contains(myName.lowercased()))
        if mine { return true }
        let quote = (action.quote ?? "").lowercased()
        return quote.hasPrefix("i'll ") || quote.hasPrefix("i will ") || quote.hasPrefix("i’ll ") || quote.contains(" i'll ")
    }

    // MARK: To confirm

    struct Pending: Identifiable {
        var action: MeetingAction
        var meeting: Meeting
        var id: UUID { action.id }
    }

    private static let dismissedKey = "dismissedActions"
    static var dismissed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue.suffix(2000)), forKey: dismissedKey) }
    }

    /// Your promises from the last two weeks of meetings that aren't commitments yet.
    static func pending(_ meetings: [Meeting]) -> [Pending] {
        let since = Date().addingTimeInterval(-14 * 86400)
        let skip = dismissed
        var out: [Pending] = []
        for m in meetings where m.startedAt > since {
            for a in m.notes?.actions ?? [] where a.taskID == nil && !skip.contains(a.id.uuidString) && isMine(a) {
                out.append(Pending(action: a, meeting: m))
            }
        }
        return out.sorted { $0.meeting.startedAt > $1.meeting.startedAt }
    }

    /// Turns a meeting promise into a commitment with a real due date where one was said.
    @MainActor
    @discardableResult
    static func confirm(_ p: Pending, context: ModelContext) -> TaskItem {
        let task = MeetingProcessor.addAction(p.action, from: p.meeting, context: context)
        task.dueDate = parseDue(p.action.due, from: p.meeting.startedAt)
        if var notes = p.meeting.notes, let i = notes.actions.firstIndex(where: { $0.id == p.action.id }) {
            notes.actions[i].taskID = task.id
            p.meeting.notes = notes
        }
        try? context.save()
        return task
    }

    static func dismiss(_ p: Pending) { dismissed.insert(p.action.id.uuidString) }

    /// "Friday", "tomorrow", "by Jan 5", "end of week" → a date.
    static func parseDue(_ text: String?, from base: Date) -> Date? {
        guard let raw = text?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let t = raw.lowercased()
        let cal = Calendar.current
        let day = cal.startOfDay(for: base)
        if t.contains("today") || t.contains("eod") { return day }
        if t.contains("tomorrow") { return cal.date(byAdding: .day, value: 1, to: day) }
        if t.contains("end of week") || t.contains("eow") || t.contains("this week") {
            return cal.nextDate(after: day, matching: DateComponents(weekday: 6), matchingPolicy: .nextTime)
        }
        if t.contains("next week") { return cal.date(byAdding: .day, value: 7, to: day) }
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        for (i, w) in weekdays.enumerated() where t.contains(w) || t.contains(String(w.prefix(3)) + " ") || t == String(w.prefix(3)) {
            return cal.nextDate(after: day, matching: DateComponents(weekday: i + 1), matchingPolicy: .nextTime)
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
           let match = detector.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)), let date = match.date {
            return cal.startOfDay(for: date)
        }
        return nil
    }

    // MARK: Copy out

    static func jiraText(_ t: TaskItem) -> String {
        var lines = ["*\(t.title)*"]
        if let q = t.sourceQuote, !q.isEmpty { lines.append("{quote}\(q){quote}") }
        var meta: [String] = []
        if let s = t.sourceTitle, !s.isEmpty { meta.append("From: \(s)") }
        if let d = t.dueDate { meta.append("Due: \(d.formatted(date: .abbreviated, time: .omitted))") }
        if !t.project.isEmpty { meta.append("Project: \(t.project)") }
        if !meta.isEmpty { lines.append(meta.joined(separator: " · ")) }
        if !t.details.isEmpty { lines.append(t.details) }
        return lines.joined(separator: "\n")
    }

    static func slackText(_ t: TaskItem) -> String {
        var s = "• \(t.title)"
        if let d = t.dueDate { s += " (by \(d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))))" }
        if let src = t.sourceTitle, !src.isEmpty { s += " — from \(src)" }
        return s
    }

    static func emailText(_ t: TaskItem) -> String {
        var s = "Hi,\n\nFollowing up on \(t.sourceTitle.map { "“\($0)”" } ?? "our conversation"): \(t.title)"
        if let d = t.dueDate { s += ", by \(d.formatted(date: .complete, time: .omitted))" }
        return s + ".\n\nThanks"
    }

    // MARK: Due

    static func isDueSoon(_ t: TaskItem) -> Bool {
        guard !t.isDone, let due = t.dueDate else { return false }
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now)) ?? .now
        return due < end
    }

    static func isOverdue(_ t: TaskItem) -> Bool {
        guard !t.isDone, let due = t.dueDate else { return false }
        return due < Calendar.current.startOfDay(for: .now)
    }

    static func snooze(_ t: TaskItem, days: Int) {
        let base = max(Calendar.current.startOfDay(for: .now), t.dueDate ?? .now)
        t.dueDate = Calendar.current.date(byAdding: .day, value: days, to: base)
    }
}

// MARK: - Likely next meeting (learned from past recordings; optional Calendar later)

struct LikelyMeeting {
    var title: String
    var date: Date
    var last: Meeting
}

enum MeetingPatterns {
    static func key(_ title: String) -> String {
        title.lowercased()
            .replacingOccurrences(of: "\\d+", with: "", options: .regularExpression)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Meetings that happened at least twice with the same title, projected to their next usual slot.
    static func likelyNext(_ meetings: [Meeting], now: Date = .now) -> LikelyMeeting? {
        let cal = Calendar.current
        let groups = Dictionary(grouping: meetings.filter { !$0.title.isEmpty && $0.startedAt < now }) { key($0.title) }
        var best: LikelyMeeting?
        for (_, list) in groups where list.count >= 2 {
            let sorted = list.sorted { $0.startedAt > $1.startedAt }
            let slots = Dictionary(grouping: sorted) { m -> String in
                let c = cal.dateComponents([.weekday, .hour], from: m.startedAt)
                return "\(c.weekday ?? 0)-\(c.hour ?? 0)"
            }
            guard let (slot, hits) = slots.max(by: { $0.value.count < $1.value.count }), hits.count >= 2 || list.count >= 3 else { continue }
            let parts = slot.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2, let minute = cal.dateComponents([.minute], from: hits[0].startedAt).minute else { continue }
            var comps = DateComponents(); comps.weekday = parts[0]; comps.hour = parts[1]; comps.minute = minute
            let from = now.addingTimeInterval(-30 * 60)
            guard let next = cal.nextDate(after: from, matching: comps, matchingPolicy: .nextTime) else { continue }
            // Only propose meetings that still happen (seen in the last 5 weeks).
            guard sorted[0].startedAt > now.addingTimeInterval(-35 * 86400) else { continue }
            if best == nil || next < best!.date {
                best = LikelyMeeting(title: sorted[0].title, date: next, last: sorted[0])
            }
        }
        return best
    }
}

// MARK: - Follow-through nudge

/// Once a day at the end of the working day: "You promised 2 things today, 1 is due tomorrow."
@MainActor
final class FollowThrough {
    static let shared = FollowThrough()
    private var timer: Timer?

    static var enabled: Bool { UserDefaults.standard.object(forKey: "nudgeEnabled") as? Bool ?? true }
    /// Hour of the day (24h) for the nudge.
    static var hour: Int { UserDefaults.standard.object(forKey: "nudgeHour") as? Int ?? 17 }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { FollowThrough.shared.check() }
        }
        check()
    }

    func check() {
        guard Self.enabled else { return }
        let cal = Calendar.current
        let now = Date()
        guard cal.component(.hour, from: now) >= Self.hour, !cal.isDateInWeekend(now) else { return }
        let today = now.formatted(.iso8601.year().month().day())
        guard UserDefaults.standard.string(forKey: "nudgeLastDay") != today else { return }
        let tasks = (try? Persistence.container.mainContext.fetch(FetchDescriptor<TaskItem>())) ?? []
        let madeToday = tasks.filter { cal.isDateInToday($0.createdAt) && !$0.isDone }.count
        let tomorrow = tasks.filter { !$0.isDone && ($0.dueDate.map { cal.isDateInTomorrow($0) } ?? false) }.count
        let overdue = tasks.filter(Commitments.isOverdue).count
        UserDefaults.standard.set(today, forKey: "nudgeLastDay")
        guard madeToday + tomorrow + overdue > 0 else { return }
        var parts: [String] = []
        if madeToday > 0 { parts.append("You promised \(madeToday) thing\(madeToday == 1 ? "" : "s") today") }
        if tomorrow > 0 { parts.append("\(tomorrow) \(tomorrow == 1 ? "is" : "are") due tomorrow") }
        if overdue > 0 { parts.append("\(overdue) overdue") }
        Notifier.post(title: "Before you log off", body: parts.joined(separator: ", ") + ".")
    }
}
