import Foundation
import SwiftData

// MARK: - Spaces

enum Space: String, CaseIterable, Identifiable, Codable {
    case work, personal, study

    var id: String { rawValue }

    var title: String {
        switch self {
        case .work: return "Work"
        case .personal: return "Personal"
        case .study: return "Study"
        }
    }

    var icon: String {
        switch self {
        case .work: return "briefcase"
        case .personal: return "person"
        case .study: return "graduationcap"
        }
    }
}

enum Priority: String, CaseIterable, Identifiable, Codable {
    case urgent, high, medium, low
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var rank: Int {
        switch self {
        case .urgent: return 0
        case .high: return 1
        case .medium: return 2
        case .low: return 3
        }
    }
    var icon: String {
        switch self {
        case .urgent: return "exclamationmark.2"
        case .high: return "arrow.up"
        case .medium: return "equal"
        case .low: return "arrow.down"
        }
    }
}

enum TaskStatus: String, CaseIterable, Identifiable, Codable {
    case todo, doing, blocked, done
    var id: String { rawValue }
    var title: String {
        switch self {
        case .todo: return "To do"
        case .doing: return "In progress"
        case .blocked: return "Blocked"
        case .done: return "Done"
        }
    }
    var icon: String {
        switch self {
        case .todo: return "circle"
        case .doing: return "circle.lefthalf.filled"
        case .blocked: return "exclamationmark.octagon"
        case .done: return "checkmark.circle.fill"
        }
    }
}

enum Difficulty: String, CaseIterable, Identifiable, Codable {
    case easy, medium, hard
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var level: Int {
        switch self {
        case .easy: return 1
        case .medium: return 2
        case .hard: return 3
        }
    }
}

enum Recurrence: String, CaseIterable, Identifiable, Codable {
    case none, daily, weekdays, weekly, monthly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "Doesn’t repeat"
        case .daily: return "Every day"
        case .weekdays: return "Every weekday"
        case .weekly: return "Every week"
        case .monthly: return "Every month"
        }
    }
}

enum FeedbackStatus: String, CaseIterable, Identifiable, Codable {
    case open, progress, resolved, wontfix
    var id: String { rawValue }
    var title: String {
        switch self {
        case .open: return "Open"
        case .progress: return "In progress"
        case .resolved: return "Resolved"
        case .wontfix: return "Won’t fix"
        }
    }
}

// MARK: - Notes

@Model
final class Note {
    var id: UUID = UUID()
    var title: String = ""
    var body: String = ""
    var spaceRaw: String = Space.work.rawValue
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var pinned: Bool = false
    var project: String = ""

    init(title: String = "", body: String = "", space: Space) {
        self.title = title
        self.body = body
        self.spaceRaw = space.rawValue
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }
    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let firstLine = body.split(separator: "\n").first.map(String.init) ?? ""
        return firstLine.isEmpty ? "Untitled note" : String(firstLine.prefix(60))
    }
}

// MARK: - Documents

@Model
final class StoredDocument {
    var id: UUID = UUID()
    var title: String = ""
    var originalFileName: String = ""
    var storedFileName: String = ""
    var fileExtension: String = ""
    var sha256: String = ""
    var sizeBytes: Int64 = 0
    var importedAt: Date = Date()
    var spaceRaw: String = Space.work.rawValue
    var project: String = ""
    /// "Page" for PDFs, "Part" for Word/text files, "Image" for screenshots.
    var unitName: String = "Page"
    var pages: [String] = []
    var ocrUsed: Bool = false
    /// new, extracting, extracted, analyzing, analyzed, failed
    var status: String = "new"
    var statusDetail: String = ""
    var analysisData: Data? = nil
    var analyzedAt: Date? = nil
    var analysisModel: String = ""

    init(title: String, originalFileName: String, storedFileName: String, fileExtension: String,
         sha256: String, sizeBytes: Int64, space: Space) {
        self.title = title
        self.originalFileName = originalFileName
        self.storedFileName = storedFileName
        self.fileExtension = fileExtension
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.spaceRaw = space.rawValue
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }
    var fullText: String { pages.joined(separator: "\n\n") }
    var fileURL: URL { FileStore.url(for: storedFileName) }

    var analysis: DocumentAnalysis? {
        get {
            guard let analysisData else { return nil }
            return try? JSONDecoder().decode(DocumentAnalysis.self, from: analysisData)
        }
        set {
            analysisData = try? JSONEncoder().encode(newValue)
        }
    }

    var isBusy: Bool { status == "extracting" || status == "analyzing" }
}

// MARK: - Tasks

@Model
final class TaskItem {
    var id: UUID = UUID()
    var title: String = ""
    var details: String = ""
    var isDone: Bool = false
    var priorityRaw: String = Priority.medium.rawValue
    var due: String? = nil
    var plannedFor: Date? = nil
    var createdAt: Date = Date()
    var completedAt: Date? = nil
    var spaceRaw: String = Space.work.rawValue
    /// manual, plan, document, quick
    var origin: String = "manual"
    var sourceDocumentID: UUID? = nil
    var sourceTitle: String? = nil
    var sourceQuote: String? = nil
    var sourcePage: Int? = nil
    var sourceUnit: String? = nil
    var verified: Bool = false
    var steps: [String] = []
    var doneSteps: [Int] = []
    // Added in v0.8 (defaults keep older data working)
    var statusRaw: String = "todo"
    var difficultyRaw: String = "medium"
    var estimateMinutes: Int = 0
    var dueDate: Date? = nil
    var dueHasTime: Bool = false
    var remind: Bool = true
    var project: String = ""
    var tags: [String] = []
    var recurrenceRaw: String = "none"
    var startedAt: Date? = nil

    init(title: String, space: Space, origin: String = "manual", priority: Priority = .medium) {
        self.title = title
        self.spaceRaw = space.rawValue
        self.origin = origin
        self.priorityRaw = priority.rawValue
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }
    var priority: Priority {
        get { Priority(rawValue: priorityRaw) ?? .medium }
        set { priorityRaw = newValue.rawValue }
    }

    func isPlanned(on day: Date) -> Bool {
        guard let plannedFor else { return false }
        return Calendar.current.isDate(plannedFor, inSameDayAs: day)
    }

    /// Status kept in step with isDone so older screens keep working.
    var status: TaskStatus {
        get {
            if isDone { return .done }
            let s = TaskStatus(rawValue: statusRaw) ?? .todo
            return s == .done ? .todo : s
        }
        set {
            statusRaw = newValue.rawValue
            let done = newValue == .done
            if done != isDone {
                isDone = done
                completedAt = done ? Date() : nil
            }
            if newValue == .doing, startedAt == nil { startedAt = Date() }
        }
    }

    var difficulty: Difficulty {
        get { Difficulty(rawValue: difficultyRaw) ?? .medium }
        set { difficultyRaw = newValue.rawValue }
    }

    var recurrence: Recurrence {
        get { Recurrence(rawValue: recurrenceRaw) ?? .none }
        set { recurrenceRaw = newValue.rawValue }
    }

    var isOverdue: Bool {
        guard !isDone, let dueDate else { return false }
        if dueHasTime { return dueDate < Date() }
        return Calendar.current.startOfDay(for: dueDate) < Calendar.current.startOfDay(for: Date())
    }

    var isDueToday: Bool {
        guard let dueDate else { return false }
        return Calendar.current.isDateInToday(dueDate)
    }

    var subtaskProgress: Double {
        steps.isEmpty ? 0 : Double(doneSteps.count) / Double(steps.count)
    }
}

// MARK: - Day entries (plan, log, summary)

@Model
final class DayEntry {
    var id: UUID = UUID()
    var day: Date = Calendar.current.startOfDay(for: Date())
    var spaceRaw: String = Space.work.rawValue
    var logLines: [String] = []
    var summary: String = ""
    var summaryAt: Date? = nil

    init(day: Date, space: Space) {
        self.day = Calendar.current.startOfDay(for: day)
        self.spaceRaw = space.rawValue
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }
}

// MARK: - Evidence log

@Model
final class AuditEvent {
    var id: UUID = UUID()
    var at: Date = Date()
    var kind: String = ""
    var detail: String = ""
    var spaceRaw: String = Space.work.rawValue

    init(kind: String, detail: String, space: Space) {
        self.kind = kind
        self.detail = detail
        self.spaceRaw = space.rawValue
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }
}

// MARK: - Achievements (for appraisals and portfolio)

@Model
final class Achievement {
    var id: UUID = UUID()
    var title: String = ""
    var details: String = ""
    var date: Date = Date()
    var tag: String = "Win"
    var spaceRaw: String = Space.work.rawValue
    var metric: String = ""
    var project: String = ""

    init(title: String, details: String = "", tag: String = "Win", space: Space) {
        self.title = title
        self.details = details
        self.tag = tag
        self.spaceRaw = space.rawValue
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }
}

// MARK: - Stakeholder feedback tracker

@Model
final class FeedbackEntry {
    var id: UUID = UUID()
    var screen: String = ""
    var comment: String = ""
    var fromWho: String = ""
    var createdAt: Date = Date()
    var isAddressed: Bool = false
    var addressedAt: Date? = nil
    var response: String = ""
    var spaceRaw: String = Space.work.rawValue
    var statusRaw: String = "open"
    var priorityRaw: String = "medium"
    var linkedTaskID: UUID? = nil

    init(screen: String, comment: String, fromWho: String, space: Space) {
        self.screen = screen
        self.comment = comment
        self.fromWho = fromWho
        self.spaceRaw = space.rawValue
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }

    var status: FeedbackStatus {
        get {
            let s = FeedbackStatus(rawValue: statusRaw) ?? .open
            if isAddressed && (s == .open || s == .progress) { return .resolved }
            if !isAddressed && (s == .resolved || s == .wontfix) { return .open }
            return s
        }
        set {
            statusRaw = newValue.rawValue
            let addressed = newValue == .resolved || newValue == .wontfix
            if addressed != isAddressed {
                isAddressed = addressed
                addressedAt = addressed ? Date() : nil
            }
        }
    }

    var priority: Priority {
        get { Priority(rawValue: priorityRaw) ?? .medium }
        set { priorityRaw = newValue.rawValue }
    }
}

// MARK: - AI analysis results (stored as JSON on the document)

struct GroundedPoint: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    var quote: String?
    var page: Int?
    var verified: Bool
}

struct ExtractedTask: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var details: String
    var owner: String?
    var due: String?
    var quote: String?
    var page: Int?
    var verified: Bool
}

struct FeedbackItem: Codable, Identifiable, Hashable {
    var id = UUID()
    /// gap, risk, question, conflict
    var kind: String
    var text: String
    var quote: String?
    var page: Int?
    var verified: Bool
}

struct ScreenItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var screen: String
    var states: [String]
    var quote: String?
    var page: Int?
    var verified: Bool
}

struct DocumentAnalysis: Codable {
    var overview: String
    var points: [GroundedPoint]
    var tasks: [ExtractedTask]
    var feedback: [FeedbackItem]
    var screens: [ScreenItem]
    var model: String
    var createdAt: Date
}
