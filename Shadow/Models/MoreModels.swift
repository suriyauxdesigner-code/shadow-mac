import Foundation
import SwiftData

// MARK: - Meetings

@Model
final class Meeting {
    var id: UUID = UUID()
    var title: String = ""
    var startedAt: Date = Date()
    var endedAt: Date? = nil
    var spaceRaw: String = Space.work.rawValue
    var project: String = ""
    var appName: String = ""
    /// recording, transcribing, writing, ready, failed
    var status: String = "recording"
    var statusDetail: String = ""
    var folderName: String = ""
    var hasSystemAudio: Bool = false
    var hasVideo: Bool = false
    var slideFiles: [String] = []
    var slideText: [String] = []
    var userNotes: String = ""
    var transcriptData: Data? = nil
    var notesData: Data? = nil
    var speakerNames: [String] = []
    // v1.1
    var videoOffset: Double = 0
    var bookmarksData: Data? = nil
    var liveData: Data? = nil
    var attendees: [String] = []
    var isDemo: Bool = false

    init(title: String, space: Space, appName: String) {
        self.title = title
        self.spaceRaw = space.rawValue
        self.appName = appName
        self.folderName = UUID().uuidString
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }
    var folder: URL { MeetingStore.folder(for: folderName) }
    var micURL: URL { folder.appendingPathComponent("you.wav") }
    var systemURL: URL { folder.appendingPathComponent("others.wav") }
    var videoURL: URL { folder.appendingPathComponent("screen.mp4") }
    var duration: TimeInterval { (endedAt ?? Date()).timeIntervalSince(startedAt) }
    var isBusy: Bool { status == "recording" || status == "transcribing" || status == "writing" }
    var bookmarks: [MeetingBookmark] {
        get { bookmarksData.flatMap { try? JSONDecoder().decode([MeetingBookmark].self, from: $0) } ?? [] }
        set { bookmarksData = try? JSONEncoder().encode(newValue) }
    }
    /// Speakers in the transcript, in order of first appearance.
    var speakers: [String] {
        var seen: [String] = []
        for l in transcript where !seen.contains(l.speaker) { seen.append(l.speaker) }
        return seen
    }

    var transcript: [TranscriptLine] {
        get { transcriptData.flatMap { try? JSONDecoder().decode([TranscriptLine].self, from: $0) } ?? [] }
        set { transcriptData = try? JSONEncoder().encode(newValue) }
    }

    var notes: MeetingNotes? {
        get { notesData.flatMap { try? JSONDecoder().decode(MeetingNotes.self, from: $0) } }
        set { notesData = try? JSONEncoder().encode(newValue) }
    }

    var transcriptText: String {
        transcript.map { "[\(formatClock($0.start))] \($0.speaker): \($0.text)" }.joined(separator: "\n")
    }
}

struct MeetingBookmark: Codable, Identifiable, Hashable {
    var id = UUID()
    var time: Double
    var label: String
}

struct TranscriptLine: Codable, Identifiable, Hashable {
    var id = UUID()
    var speaker: String
    var start: Double
    var end: Double
    var text: String
}

struct MeetingItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    var quote: String?
    var time: Double?
    var verified: Bool
    var savedID: UUID? = nil
}

struct MeetingAction: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var owner: String?
    var due: String?
    var quote: String?
    var time: Double?
    var verified: Bool
    var taskID: UUID? = nil
}

struct MeetingNotes: Codable {
    var summary: String
    var points: [MeetingItem]
    var decisions: [MeetingItem]
    var actions: [MeetingAction]
    var questions: [MeetingItem]
    var model: String
    var createdAt: Date
}

func formatClock(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

func formatDuration(_ seconds: Double) -> String {
    let m = Int(seconds / 60)
    if m < 1 { return "\(Int(seconds))s" }
    if m < 60 { return "\(m) min" }
    return "\(m / 60)h \(m % 60)m"
}

enum MeetingStore {
    static var root: URL {
        let dir = FileStore.dataRoot.appendingPathComponent("Meetings", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func folder(for name: String) -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

// MARK: - Decisions

enum DecisionStatus: String, CaseIterable, Identifiable, Codable {
    case proposed, decided, implementing, implemented, revisit, superseded, reversed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .proposed: return "Proposed"
        case .decided: return "Decided"
        case .implementing: return "Implementing"
        case .implemented: return "Implemented"
        case .revisit: return "To revisit"
        case .superseded: return "Superseded"
        case .reversed: return "Reversed"
        }
    }
    var icon: String {
        switch self {
        case .proposed: return "circle.dashed"
        case .decided: return "circle.circle"
        case .implementing: return "circle.lefthalf.filled"
        case .implemented: return "checkmark.circle.fill"
        case .revisit: return "arrow.clockwise.circle"
        case .superseded: return "arrow.uturn.right.circle"
        case .reversed: return "xmark.circle"
        }
    }
    /// Still in force (not replaced or reversed).
    var isActive: Bool { self != .superseded && self != .reversed }
}

struct Assumption: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    /// holding, changed, unknown
    var status: String = "holding"
    var note: String = ""
    var source: String = ""
}

struct DecisionChange: Codable, Identifiable, Hashable {
    var id = UUID()
    var at: Date = Date()
    /// change, comment, capture, review, status
    var kind: String
    var who: String = "You"
    var field: String = ""
    var oldValue: String = ""
    var newValue: String = ""
    var text: String = ""
}

struct DecisionAlternative: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var note: String = ""
}

struct EvidenceLink: Codable, Identifiable, Hashable {
    var id = UUID()
    /// document, meeting, note, manual
    var kind: String
    var sourceID: UUID?
    var sourceTitle: String
    var quote: String
    var location: String
    var verified: Bool
    var addedAt: Date = Date()
    var speaker: String? = nil
    var time: Double? = nil
    /// Which decision field this quote backs (statement, why, owner, alternatives…).
    var field: String? = nil
}

@Model
final class Decision {
    var id: UUID = UUID()
    var title: String = ""
    var context: String = ""
    var outcome: String = ""
    var rationale: String = ""
    var alternatives: [String] = []
    var decidedBy: String = ""
    var decidedAt: Date = Date()
    var statusRaw: String = DecisionStatus.decided.rawValue
    var impactRaw: String = Priority.medium.rawValue
    var project: String = ""
    var tags: [String] = []
    var spaceRaw: String = Space.work.rawValue
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var reviewDate: Date? = nil
    var origin: String = "manual"
    var evidenceData: Data? = nil
    // v1.1 — Figma decision record
    var number: Int = 0
    var topic: String = ""
    var beforeThis: String = ""
    var labels: [String] = []
    var contributors: [String] = []
    var reversibility: String = "two-way"
    var confidence: String = "medium"
    var kind: String = "Product"
    var replacesID: UUID? = nil
    var relatedIDs: [UUID] = []
    var dependsOnIDs: [UUID] = []
    var meetingID: UUID? = nil
    var documentID: UUID? = nil
    var capturedFrom: String = ""
    var needsCheck: Bool = false
    var conflictID: UUID? = nil
    var conflictNote: String = ""
    var expected: String = ""
    var actual: String = ""
    var outcomeRaw: String = ""
    var snoozedUntil: Date? = nil
    var assumptionsData: Data? = nil
    var historyData: Data? = nil
    var alternativesData: Data? = nil
    var isDemo: Bool = false

    init(title: String, space: Space) {
        self.title = title
        self.spaceRaw = space.rawValue
    }

    var displayID: String { number > 0 ? "DEC-\(number)" : "DEC-new" }
    var displayTitle: String { title.isEmpty ? "Untitled decision" : title }
    var assumptions: [Assumption] {
        get { assumptionsData.flatMap { try? JSONDecoder().decode([Assumption].self, from: $0) } ?? [] }
        set { assumptionsData = try? JSONEncoder().encode(newValue) }
    }
    var history: [DecisionChange] {
        get { historyData.flatMap { try? JSONDecoder().decode([DecisionChange].self, from: $0) } ?? [] }
        set { historyData = try? JSONEncoder().encode(newValue) }
    }
    /// Options that were not chosen, with the reason. Falls back to the older plain list.
    var rejected: [DecisionAlternative] {
        get {
            if let d = alternativesData, let v = try? JSONDecoder().decode([DecisionAlternative].self, from: d) { return v }
            return alternatives.map { DecisionAlternative(title: $0) }
        }
        set {
            alternativesData = try? JSONEncoder().encode(newValue)
            alternatives = newValue.map(\.title)
        }
    }
    var isReviewDue: Bool {
        guard status.isActive, let r = reviewDate else { return false }
        if let s = snoozedUntil, s > Date() { return false }
        return r <= Calendar.current.date(byAdding: .day, value: 7, to: Date())!
    }
    var isReviewOverdue: Bool {
        guard status.isActive, let r = reviewDate else { return false }
        if let s = snoozedUntil, s > Date() { return false }
        return r < Calendar.current.startOfDay(for: Date())
    }
    var hasChangedAssumption: Bool { assumptions.contains { $0.status == "changed" } }
    var needsAttention: Bool { status.isActive && (hasChangedAssumption || conflictID != nil) }

    func log(_ change: DecisionChange) {
        var h = history
        h.append(change)
        history = h
        updatedAt = Date()
    }

    /// Records a field edit so it can be shown in Activity and undone.
    func recordEdit(_ field: String, from old: String, to new: String) {
        guard old != new else { return }
        log(DecisionChange(kind: "change", field: field, oldValue: old, newValue: new))
    }

    static func nextNumber(in context: ModelContext) -> Int {
        let all = (try? context.fetch(FetchDescriptor<Decision>())) ?? []
        return max(100, all.map(\.number).max() ?? 100) + 1
    }

    var space: Space { Space(rawValue: spaceRaw) ?? .work }
    var status: DecisionStatus {
        get { DecisionStatus(rawValue: statusRaw) ?? .decided }
        set { statusRaw = newValue.rawValue }
    }
    var impact: Priority {
        get { Priority(rawValue: impactRaw) ?? .medium }
        set { impactRaw = newValue.rawValue }
    }
    var evidence: [EvidenceLink] {
        get { evidenceData.flatMap { try? JSONDecoder().decode([EvidenceLink].self, from: $0) } ?? [] }
        set { evidenceData = try? JSONEncoder().encode(newValue) }
    }
}

// MARK: - Ask (local search index)

@Model
final class IndexChunk {
    var id: UUID = UUID()
    /// document, note, meeting, decision
    var sourceKind: String = ""
    var sourceID: UUID = UUID()
    var sourceTitle: String = ""
    var sourceVersion: String = ""
    var location: String = ""
    var text: String = ""
    var vector: Data = Data()
    var spaceRaw: String = Space.work.rawValue
    var indexedAt: Date = Date()

    init(sourceKind: String, sourceID: UUID, sourceTitle: String, sourceVersion: String,
         location: String, text: String, vector: Data, space: Space) {
        self.sourceKind = sourceKind
        self.sourceID = sourceID
        self.sourceTitle = sourceTitle
        self.sourceVersion = sourceVersion
        self.location = location
        self.text = text
        self.vector = vector
        self.spaceRaw = space.rawValue
    }
}

struct AskCitation: Codable, Identifiable, Hashable {
    var id = UUID()
    var number: Int
    var sourceKind: String
    var sourceID: UUID
    var sourceTitle: String
    var location: String
    var quote: String
    var verified: Bool
}

@Model
final class AskEntry {
    var id: UUID = UUID()
    var question: String = ""
    var answer: String = ""
    var notFound: Bool = false
    var citationsData: Data? = nil
    var createdAt: Date = Date()
    var spaceRaw: String = Space.work.rawValue

    init(question: String, space: Space) {
        self.question = question
        self.spaceRaw = space.rawValue
    }

    var citations: [AskCitation] {
        get { citationsData.flatMap { try? JSONDecoder().decode([AskCitation].self, from: $0) } ?? [] }
        set { citationsData = try? JSONEncoder().encode(newValue) }
    }
}

// MARK: - Dictation

@Model
final class DictationEntry {
    var id: UUID = UUID()
    var text: String = ""
    var raw: String = ""
    /// dictate, rewrite, note
    var mode: String = "dictate"
    var appName: String = ""
    var createdAt: Date = Date()
    var seconds: Double = 0

    init(text: String, raw: String, mode: String, appName: String, seconds: Double) {
        self.text = text
        self.raw = raw
        self.mode = mode
        self.appName = appName
        self.seconds = seconds
    }

    var words: Int { text.split(whereSeparator: { $0.isWhitespace }).count }
}

@Model
final class VocabWord {
    var id: UUID = UUID()
    var word: String = ""
    var heardAs: String = ""
    var createdAt: Date = Date()

    init(word: String, heardAs: String = "") {
        self.word = word
        self.heardAs = heardAs
    }
}

// MARK: - Planner

@Model
final class PlanBlock {
    var id: UUID = UUID()
    var taskID: UUID? = nil
    var title: String = ""
    var start: Date = Date()
    var minutes: Int = 60
    var spaceRaw: String = Space.work.rawValue
    var done: Bool = false
    var kind: String = "task"

    init(title: String, start: Date, minutes: Int, space: Space, taskID: UUID? = nil) {
        self.title = title
        self.start = start
        self.minutes = minutes
        self.spaceRaw = space.rawValue
        self.taskID = taskID
    }

    var end: Date { start.addingTimeInterval(Double(minutes) * 60) }
}

// MARK: - Figma helper

@Model
final class WorkSession {
    var id: UUID = UUID()
    var app: String = "Figma"
    var fileName: String = ""
    var start: Date = Date()
    var end: Date = Date()
    var spaceRaw: String = Space.work.rawValue
    var logged: Bool = false

    init(fileName: String, space: Space) {
        self.fileName = fileName
        self.spaceRaw = space.rawValue
    }

    var seconds: Double { end.timeIntervalSince(start) }
}

// MARK: - Screenshot inbox

@Model
final class ScreenshotItem {
    var id: UUID = UUID()
    var fileName: String = ""
    var originalPath: String = ""
    var takenAt: Date = Date()
    var ocrText: String = ""
    /// inbox, filed, dismissed
    var status: String = "inbox"
    var note: String = ""
    var spaceRaw: String = Space.work.rawValue

    init(fileName: String, originalPath: String, space: Space) {
        self.fileName = fileName
        self.originalPath = originalPath
        self.spaceRaw = space.rawValue
    }

    var fileURL: URL { ScreenshotInbox.storeFolder.appendingPathComponent(fileName) }
}

// MARK: - PRD vs design check

enum CoverageStatus: String, CaseIterable, Identifiable, Codable {
    case covered, partial, missing, unclear
    var id: String { rawValue }
    var title: String {
        switch self {
        case .covered: return "Covered"
        case .partial: return "Partly covered"
        case .missing: return "Missing"
        case .unclear: return "Unclear"
        }
    }
}

struct RequirementCheck: Codable, Identifiable, Hashable {
    var id = UUID()
    var requirement: String
    var quote: String?
    var page: Int?
    var verified: Bool
    var statusRaw: String
    var screen: String?
    var evidence: String?
    var evidenceVerified: Bool
    var note: String?
    var status: CoverageStatus { CoverageStatus(rawValue: statusRaw) ?? .unclear }
}

@Model
final class DesignCheck {
    var id: UUID = UUID()
    var title: String = ""
    var prdID: UUID = UUID()
    var designIDs: [UUID] = []
    var resultsData: Data? = nil
    /// running, ready, failed
    var status: String = "running"
    var statusDetail: String = ""
    var createdAt: Date = Date()
    var spaceRaw: String = Space.work.rawValue

    init(title: String, prdID: UUID, designIDs: [UUID], space: Space) {
        self.title = title
        self.prdID = prdID
        self.designIDs = designIDs
        self.spaceRaw = space.rawValue
    }

    var results: [RequirementCheck] {
        get { resultsData.flatMap { try? JSONDecoder().decode([RequirementCheck].self, from: $0) } ?? [] }
        set { resultsData = try? JSONEncoder().encode(newValue) }
    }
}
