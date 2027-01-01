import Foundation
import EventKit
import AppKit

/// Optional, read-only link to the Mac's Calendar app. Off by default. Shadow only reads event titles
/// and times so recordings get the right name and Today can show what's next. Nothing is written
/// to the calendar and no account is connected: it uses whatever calendars the Mac already shows.
@MainActor
@Observable
final class CalendarLink {
    static let shared = CalendarLink()

    struct Event: Identifiable, Equatable {
        var id: String
        var title: String
        var start: Date
        var end: Date
        var hasCall: Bool
        var people: Int
    }

    private let store = EKEventStore()
    private(set) var status: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    @ObservationIgnored private var cached: [Event] = []
    @ObservationIgnored private var cachedAt: Date = .distantPast
    @ObservationIgnored private var observer: NSObjectProtocol?

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "calendarEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "calendarEnabled") }
    }

    var hasAccess: Bool { status == .fullAccess }
    var isOn: Bool { Self.enabled && hasAccess }

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cachedAt = .distantPast }
        }
    }

    /// Asks macOS for calendar access. Returns true when Shadow can read events.
    @discardableResult
    func requestAccess() async -> Bool {
        let granted = (try? await store.requestFullAccessToEvents()) ?? false
        status = EKEventStore.authorizationStatus(for: .event)
        cachedAt = .distantPast
        return granted
    }

    func refreshStatus() { status = EKEventStore.authorizationStatus(for: .event) }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Timed events from an hour ago to the end of tomorrow. Cached for a minute.
    func events() -> [Event] {
        guard isOn else { return [] }
        if Date().timeIntervalSince(cachedAt) < 60 { return cached }
        let cal = Calendar.current
        let from = Date().addingTimeInterval(-3600)
        let to = cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: .now)) ?? Date().addingTimeInterval(86400)
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        let list = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled }
            .map { e in
                let text = [e.location ?? "", e.notes ?? "", e.url?.absoluteString ?? ""].joined(separator: " ").lowercased()
                let call = ["zoom.us", "meet.google", "teams.microsoft", "teams.live", "webex", "slack.com/huddle", "whereby", "around.co"]
                    .contains { text.contains($0) }
                return Event(id: e.eventIdentifier ?? UUID().uuidString,
                             title: (e.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                             start: e.startDate, end: e.endDate, hasCall: call, people: e.attendees?.count ?? 0)
            }
            .filter { !$0.title.isEmpty }
            .sorted { $0.start < $1.start }
        cached = list
        cachedAt = Date()
        return list
    }

    /// The event happening now (or starting in the next 10 minutes). Prefers ones with a call link.
    func current(at now: Date = .now) -> Event? {
        let live = events().filter { $0.start.addingTimeInterval(-600) <= now && $0.end > now }
        return live.first(where: \.hasCall) ?? live.first
    }

    /// The next event that hasn't started yet, today or tomorrow.
    func next(after now: Date = .now) -> Event? {
        events().first { $0.start > now }
    }
}

// MARK: - What's next: Calendar first, then what Shadow learned from recordings

struct UpcomingMeeting {
    var title: String
    var date: Date
    var last: Meeting?
    var fromCalendar: Bool

    var whenText: String {
        if fromCalendar {
            let cal = Calendar.current
            let time = date.formatted(date: .omitted, time: .shortened)
            if cal.isDateInToday(date) { return "Today \(time) · from your calendar" }
            if cal.isDateInTomorrow(date) { return "Tomorrow \(time) · from your calendar" }
            return "\(date.formatted(.dateTime.weekday(.wide))) \(time) · from your calendar"
        }
        return "Usually \(date.formatted(.dateTime.weekday(.wide).hour().minute())) · learned from your recordings"
    }

    var shortWhen: String {
        fromCalendar ? date.formatted(date: .omitted, time: .shortened)
                     : "usually \(date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
    }
}

enum NextMeeting {
    /// The most recent recording of a meeting with the same name.
    static func lastTime(of title: String, in meetings: [Meeting], before: Date = .now) -> Meeting? {
        let key = MeetingPatterns.key(title)
        guard !key.isEmpty else { return nil }
        return meetings.filter { MeetingPatterns.key($0.title) == key && $0.startedAt < before && $0.status != "recording" }
            .max { $0.startedAt < $1.startedAt }
    }

    @MainActor
    static func find(_ meetings: [Meeting], now: Date = .now) -> UpcomingMeeting? {
        if let e = CalendarLink.shared.next(after: now) {
            return UpcomingMeeting(title: e.title, date: e.start, last: lastTime(of: e.title, in: meetings), fromCalendar: true)
        }
        if let l = MeetingPatterns.likelyNext(meetings, now: now) {
            return UpcomingMeeting(title: l.title, date: l.date, last: l.last, fromCalendar: false)
        }
        return nil
    }
}

// MARK: - Follow-up message after a meeting

enum MeetingFollowUp {
    enum Style { case slack, email }

    static func text(_ m: Meeting, style: Style) -> String {
        guard let n = m.notes else { return "" }
        let title = m.title.isEmpty ? "our meeting" : m.title
        var out: [String] = []
        switch style {
        case .slack: out.append("*Recap: \(title)* (\(m.startedAt.formatted(.dateTime.day().month(.abbreviated))))")
        case .email: out.append("Hi all,\n\nThanks for the time today. A quick recap of \(title):")
        }
        if !n.summary.isEmpty { out.append(n.summary) }
        let bullet = style == .slack ? "•" : "-"
        if !n.decisions.isEmpty {
            out.append((style == .slack ? "*Decided*" : "Decided") + "\n" + n.decisions.map { "\(bullet) \($0.text)" }.joined(separator: "\n"))
        }
        if !n.actions.isEmpty {
            let lines = n.actions.map { a -> String in
                var s = "\(bullet) \(a.title)"
                if let o = a.owner, !o.isEmpty { s += " (\(o))" }
                if let d = a.due, !d.isEmpty { s += " by \(d)" }
                return s
            }
            out.append((style == .slack ? "*Next steps*" : "Next steps") + "\n" + lines.joined(separator: "\n"))
        }
        if !n.questions.isEmpty {
            out.append((style == .slack ? "*Still open*" : "Still open") + "\n" + n.questions.map { "\(bullet) \($0.text)" }.joined(separator: "\n"))
        }
        if style == .email { out.append("Let me know if I missed anything.\n\nThanks") }
        return out.joined(separator: "\n\n")
    }
}
