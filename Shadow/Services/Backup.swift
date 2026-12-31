import Foundation
import SwiftData
import AppKit

/// Export and erase tools, so your own data can move to a new Mac and work data can be left behind.
@MainActor
enum Backup {
    struct ExportFile: Codable {
        struct NoteDTO: Codable { var title, body, space: String; var createdAt, updatedAt: Date }
        struct TaskDTO: Codable {
            var title, details, space, origin, priority: String
            var isDone: Bool; var due: String?; var plannedFor, completedAt: Date?; var createdAt: Date
            var sourceTitle, sourceQuote: String?; var sourcePage: Int?; var verified: Bool; var steps: [String]
            // v0.8+
            var doneSteps: [Int]? = nil
            var status: String? = nil, difficulty: String? = nil, estimate: Int? = nil
            var dueDate: Date? = nil, dueHasTime: Bool? = nil, remind: Bool? = nil
            var project: String? = nil, tags: [String]? = nil, recurrence: String? = nil
        }
        struct DocDTO: Codable {
            var title, originalFileName, storedFileName, sha256, space, unitName: String
            var importedAt: Date; var pages: [String]; var analysis: DocumentAnalysis?
        }
        struct DayDTO: Codable { var day: Date; var space: String; var logLines: [String]; var summary: String }
        struct AchievementDTO: Codable { var title, details, tag, space: String; var date: Date }
        struct FeedbackDTO: Codable { var screen, comment, fromWho, response, space: String; var isAddressed: Bool; var createdAt: Date }
        struct AuditDTO: Codable { var at: Date; var kind, detail, space: String }

        var exportedAt: Date
        var spaces: [String]
        var notes: [NoteDTO]
        var tasks: [TaskDTO]
        var documents: [DocDTO]
        var days: [DayDTO]
        var achievements: [AchievementDTO]
        var feedback: [FeedbackDTO]
        var audit: [AuditDTO]
    }

    /// Writes a folder with data.json and the original files for the chosen spaces.
    static func export(spaces: Set<Space>, to folder: URL, context: ModelContext) throws -> URL {
        let keep = Set(spaces.map(\.rawValue))
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let root = folder.appendingPathComponent("Shadow Export \(stamp)", isDirectory: true)
        let filesDir = root.appendingPathComponent("Originals", isDirectory: true)
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)

        let notes = try context.fetch(FetchDescriptor<Note>()).filter { keep.contains($0.spaceRaw) }
        let tasks = try context.fetch(FetchDescriptor<TaskItem>()).filter { keep.contains($0.spaceRaw) }
        let docs = try context.fetch(FetchDescriptor<StoredDocument>()).filter { keep.contains($0.spaceRaw) }
        let days = try context.fetch(FetchDescriptor<DayEntry>()).filter { keep.contains($0.spaceRaw) }
        let wins = try context.fetch(FetchDescriptor<Achievement>()).filter { keep.contains($0.spaceRaw) }
        let feedback = try context.fetch(FetchDescriptor<FeedbackEntry>()).filter { keep.contains($0.spaceRaw) }
        let audit = try context.fetch(FetchDescriptor<AuditEvent>()).filter { keep.contains($0.spaceRaw) }

        for doc in docs {
            let dest = filesDir.appendingPathComponent(doc.storedFileName)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.copyItem(at: doc.fileURL, to: dest)
            }
        }

        let file = ExportFile(
            exportedAt: Date(),
            spaces: Array(keep).sorted(),
            notes: notes.map { ExportFile.NoteDTO(title: $0.title, body: $0.body, space: $0.spaceRaw, createdAt: $0.createdAt, updatedAt: $0.updatedAt) },
            tasks: tasks.map { ExportFile.TaskDTO(title: $0.title, details: $0.details, space: $0.spaceRaw, origin: $0.origin, priority: $0.priorityRaw,
                                     isDone: $0.isDone, due: $0.due, plannedFor: $0.plannedFor, completedAt: $0.completedAt, createdAt: $0.createdAt,
                                     sourceTitle: $0.sourceTitle, sourceQuote: $0.sourceQuote, sourcePage: $0.sourcePage, verified: $0.verified, steps: $0.steps,
                                     doneSteps: $0.doneSteps, status: $0.statusRaw, difficulty: $0.difficultyRaw, estimate: $0.estimateMinutes,
                                     dueDate: $0.dueDate, dueHasTime: $0.dueHasTime, remind: $0.remind, project: $0.project, tags: $0.tags,
                                     recurrence: $0.recurrenceRaw) },
            documents: docs.map { ExportFile.DocDTO(title: $0.title, originalFileName: $0.originalFileName, storedFileName: $0.storedFileName,
                                        sha256: $0.sha256, space: $0.spaceRaw, unitName: $0.unitName, importedAt: $0.importedAt,
                                        pages: $0.pages, analysis: $0.analysis) },
            days: days.map { ExportFile.DayDTO(day: $0.day, space: $0.spaceRaw, logLines: $0.logLines, summary: $0.summary) },
            achievements: wins.map { ExportFile.AchievementDTO(title: $0.title, details: $0.details, tag: $0.tag, space: $0.spaceRaw, date: $0.date) },
            feedback: feedback.map { ExportFile.FeedbackDTO(screen: $0.screen, comment: $0.comment, fromWho: $0.fromWho, response: $0.response,
                                           space: $0.spaceRaw, isAddressed: $0.isAddressed, createdAt: $0.createdAt) },
            audit: audit.map { ExportFile.AuditDTO(at: $0.at, kind: $0.kind, detail: $0.detail, space: $0.spaceRaw) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(file).write(to: root.appendingPathComponent("data.json"))
        return root
    }

    /// Restores an export folder made by `export`. Items are added; nothing existing is deleted.
    static func restore(from folder: URL, context: ModelContext) throws -> Int {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try Data(contentsOf: folder.appendingPathComponent("data.json"))
        let file = try decoder.decode(ExportFile.self, from: data)
        var count = 0
        func space(_ raw: String) -> Space { Space(rawValue: raw) ?? .personal }

        for n in file.notes {
            let note = Note(title: n.title, body: n.body, space: space(n.space))
            note.createdAt = n.createdAt; note.updatedAt = n.updatedAt
            context.insert(note); count += 1
        }
        for t in file.tasks {
            let task = TaskItem(title: t.title, space: space(t.space), origin: t.origin, priority: Priority(rawValue: t.priority) ?? .medium)
            task.details = t.details; task.isDone = t.isDone; task.due = t.due; task.plannedFor = t.plannedFor
            task.completedAt = t.completedAt; task.createdAt = t.createdAt; task.sourceTitle = t.sourceTitle
            task.sourceQuote = t.sourceQuote; task.sourcePage = t.sourcePage; task.verified = t.verified; task.steps = t.steps
            task.doneSteps = t.doneSteps ?? []; task.statusRaw = t.status ?? (t.isDone ? "done" : "todo")
            task.difficultyRaw = t.difficulty ?? "medium"; task.estimateMinutes = t.estimate ?? 0
            task.dueDate = t.dueDate; task.dueHasTime = t.dueHasTime ?? false; task.remind = t.remind ?? true
            task.project = t.project ?? ""; task.tags = t.tags ?? []; task.recurrenceRaw = t.recurrence ?? "none"
            context.insert(task); count += 1
        }
        for d in file.documents {
            let source = folder.appendingPathComponent("Originals").appendingPathComponent(d.storedFileName)
            let dest = FileStore.url(for: d.storedFileName)
            if !FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.copyItem(at: source, to: dest)
                try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: dest.path)
            }
            let doc = StoredDocument(title: d.title, originalFileName: d.originalFileName, storedFileName: d.storedFileName,
                                     fileExtension: (d.storedFileName as NSString).pathExtension, sha256: d.sha256,
                                     sizeBytes: 0, space: space(d.space))
            doc.importedAt = d.importedAt; doc.pages = d.pages; doc.unitName = d.unitName
            doc.analysis = d.analysis; doc.status = d.analysis == nil ? "extracted" : "analyzed"
            context.insert(doc); count += 1
        }
        for d in file.days {
            let entry = DayEntry(day: d.day, space: space(d.space))
            entry.logLines = d.logLines; entry.summary = d.summary
            context.insert(entry)
        }
        for a in file.achievements {
            let win = Achievement(title: a.title, details: a.details, tag: a.tag, space: space(a.space))
            win.date = a.date
            context.insert(win); count += 1
        }
        for f in file.feedback {
            let item = FeedbackEntry(screen: f.screen, comment: f.comment, fromWho: f.fromWho, space: space(f.space))
            item.response = f.response; item.isAddressed = f.isAddressed; item.createdAt = f.createdAt
            context.insert(item); count += 1
        }
        Audit.log(context, kind: "restore", detail: "Restored \(count) items from “\(folder.lastPathComponent)”", space: .personal)
        try context.save()
        return count
    }

    /// Permanently deletes everything in one space, including its original files.
    static func erase(space: Space, context: ModelContext) throws {
        let raw = space.rawValue
        let docs = try context.fetch(FetchDescriptor<StoredDocument>()).filter { $0.spaceRaw == raw }
        let allDocs = try context.fetch(FetchDescriptor<StoredDocument>())
        for doc in docs {
            // Only delete the file if no document in another space shares it.
            let shared = allDocs.contains { $0.storedFileName == doc.storedFileName && $0.spaceRaw != raw }
            if !shared {
                try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: doc.fileURL.path)
                try? FileManager.default.removeItem(at: doc.fileURL)
            }
            context.delete(doc)
        }
        try context.fetch(FetchDescriptor<Note>()).filter { $0.spaceRaw == raw }.forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<TaskItem>()).filter { $0.spaceRaw == raw }.forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<DayEntry>()).filter { $0.spaceRaw == raw }.forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<Achievement>()).filter { $0.spaceRaw == raw }.forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<FeedbackEntry>()).filter { $0.spaceRaw == raw }.forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<AuditEvent>()).filter { $0.spaceRaw == raw }.forEach { context.delete($0) }
        try context.save()
    }

    static func chooseFolder(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
}
