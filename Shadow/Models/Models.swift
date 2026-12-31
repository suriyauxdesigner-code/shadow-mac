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
    case high, medium, low
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var rank: Int {
        switch self {
        case .high: return 0
        case .medium: return 1
        case .low: return 2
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

    init(screen: String, comment: String, fromWho: String, space: Space) {
        self.screen = screen
        self.comment = comment
        self.fromWho = fromWho
        self.spaceRaw = space.rawValue
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }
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
