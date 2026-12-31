import Foundation
import SwiftData

private struct RawChunk: Decodable {
    var points: [RawPoint]?
    var tasks: [RawTask]?
    var feedback: [RawFeedback]?
    var screens: [RawScreen]?
}
private struct RawPoint: Decodable { var text: String?; var quote: String? }
private struct RawTask: Decodable { var title: String?; var details: String?; var owner: String?; var due: String?; var quote: String? }
private struct RawFeedback: Decodable { var kind: String?; var text: String?; var quote: String? }
private struct RawScreen: Decodable { var screen: String?; var states: FlexStrings?; var quote: String? }

@MainActor
enum DocumentPipeline {
    struct ImportReport {
        var imported: [StoredDocument] = []
        var skipped: [String] = []
    }

    // MARK: Import

    static func importFiles(_ urls: [URL], space: Space, context: ModelContext) -> ImportReport {
        var report = ImportReport()
        let existing = (try? context.fetch(FetchDescriptor<StoredDocument>())) ?? []

        for url in urls {
            do {
                let stored = try FileStore.importFile(url)
                if existing.contains(where: { $0.sha256 == stored.sha256 && $0.spaceRaw == space.rawValue }) {
                    report.skipped.append("\(url.lastPathComponent) (already in your library)")
                    continue
                }
                let doc = StoredDocument(
                    title: url.deletingPathExtension().lastPathComponent,
                    originalFileName: url.lastPathComponent,
                    storedFileName: stored.storedFileName,
                    fileExtension: url.pathExtension.lowercased(),
                    sha256: stored.sha256,
                    sizeBytes: stored.size,
                    space: space
                )
                context.insert(doc)
                Audit.log(context, kind: "import",
                          detail: "Imported “\(url.lastPathComponent)” · SHA-256 \(stored.sha256.prefix(16))…",
                          space: space)
                report.imported.append(doc)
            } catch {
                report.skipped.append("\(url.lastPathComponent) (\(error.localizedDescription))")
            }
        }
        try? context.save()

        let autoAnalyze = UserDefaults.standard.object(forKey: "autoAnalyze") as? Bool ?? true
        for doc in report.imported {
            Task { await DocumentPipeline.process(doc, context: context, analyze: autoAnalyze) }
        }
        return report
    }

    static func process(_ doc: StoredDocument, context: ModelContext, analyze: Bool) async {
        await extract(doc, context: context)
        if analyze, doc.status == "extracted" {
            await self.analyze(doc, context: context)
        }
    }

    // MARK: Text extraction (exact, no AI)

    static func extract(_ doc: StoredDocument, context: ModelContext) async {
        doc.status = "extracting"
        doc.statusDetail = "Reading the file…"
        do {
            let result = try await TextExtractor.extract(from: doc.fileURL)
            doc.pages = result.pages
            doc.ocrUsed = result.ocrUsed
            doc.unitName = result.unitName
            doc.status = "extracted"
            doc.statusDetail = ""
            Audit.log(context, kind: "extract",
                      detail: "Read text from “\(doc.title)”: \(result.pages.count) \(result.unitName.lowercased())(s)\(result.ocrUsed ? ", scanned pages read with OCR" : "")",
                      space: doc.space)
        } catch {
            doc.status = "failed"
            doc.statusDetail = error.localizedDescription
        }
        try? context.save()
    }

    // MARK: AI analysis (grounded and fact-checked)

    static func analyze(_ doc: StoredDocument, context: ModelContext) async {
        guard !doc.pages.isEmpty else { return }
        let client = AISettings.client
        doc.status = "analyzing"
        doc.statusDetail = "Starting…"

        let normalizedPages = doc.pages.map(Grounding.normalize)
        let chunks = makeChunks(doc.pages, unit: doc.unitName, maxChars: 14000)

        var points: [GroundedPoint] = []
        var tasks: [ExtractedTask] = []
        var feedback: [FeedbackItem] = []
        var screens: [ScreenItem] = []

        func check(_ quote: String?) -> (Bool, Int?) {
            let page = Grounding.locate(quote, in: normalizedPages)
            return (page != nil, page)
        }
        func clean(_ s: String?) -> String? {
            guard let s else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t.isEmpty || t.lowercased() == "null") ? nil : t
        }

        do {
            for (index, chunk) in chunks.enumerated() {
                doc.statusDetail = "Reading part \(index + 1) of \(chunks.count)…"
                let raw = try await client.json(
                    RawChunk.self,
                    system: Prompts.extractSystem,
                    user: Prompts.extractUser(title: doc.title, unit: doc.unitName, excerpt: chunk)
                )
                for p in raw.points ?? [] {
                    guard let text = clean(p.text) else { continue }
                    let (ok, page) = check(p.quote)
                    points.append(GroundedPoint(text: text, quote: clean(p.quote), page: page, verified: ok))
                }
                for t in raw.tasks ?? [] {
                    guard let title = clean(t.title) else { continue }
                    let (ok, page) = check(t.quote)
                    tasks.append(ExtractedTask(title: title, details: clean(t.details) ?? "",
                                               owner: clean(t.owner), due: clean(t.due),
                                               quote: clean(t.quote), page: page, verified: ok))
                }
                for f in raw.feedback ?? [] {
                    guard let text = clean(f.text) else { continue }
                    let (ok, page) = check(f.quote)
                    let kind = (clean(f.kind) ?? "question").lowercased()
                    feedback.append(FeedbackItem(kind: kind, text: text, quote: clean(f.quote), page: page, verified: ok))
                }
                for s in raw.screens ?? [] {
                    guard let name = clean(s.screen) else { continue }
                    let (ok, page) = check(s.quote)
                    screens.append(ScreenItem(screen: name, states: s.states?.values ?? [],
                                              quote: clean(s.quote), page: page, verified: ok))
                }
            }

            tasks = dedupe(tasks) { Grounding.normalize($0.title) }
            points = dedupe(points) { Grounding.normalize($0.text) }
            screens = dedupe(screens) { Grounding.normalize($0.screen) }

            var overview = ""
            let verifiedPoints = points.filter(\.verified)
            if !verifiedPoints.isEmpty {
                doc.statusDetail = "Writing the overview…"
                let list = verifiedPoints.map { "- \($0.text)" }.joined(separator: "\n")
                overview = try await client.chat(system: Prompts.overviewSystem,
                                                 user: "Facts from “\(doc.title)”:\n\(list)",
                                                 json: false)
            }

            doc.analysis = DocumentAnalysis(overview: overview, points: points, tasks: tasks,
                                            feedback: feedback, screens: screens,
                                            model: client.model, createdAt: Date())
            doc.analyzedAt = Date()
            doc.analysisModel = client.model
            doc.status = "analyzed"
            doc.statusDetail = ""
            let verifiedTasks = tasks.filter(\.verified).count
            Audit.log(context, kind: "analyze",
                      detail: "Analysed “\(doc.title)” with \(client.model): \(tasks.count) tasks (\(verifiedTasks) verified), \(feedback.count) feedback items",
                      space: doc.space)
        } catch {
            doc.status = doc.analysisData == nil ? "extracted" : "analyzed"
            doc.statusDetail = error.localizedDescription
        }
        try? context.save()
    }

    static func makeChunks(_ pages: [String], unit: String, maxChars: Int) -> [String] {
        var chunks: [String] = []
        var current = ""
        for (index, page) in pages.enumerated() {
            let block = "[[\(unit) \(index + 1)]]\n\(page)\n"
            if current.count + block.count > maxChars, !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            if block.count > maxChars {
                // Very long single page: split it, keeping the page marker on each piece.
                var start = block.startIndex
                while start < block.endIndex {
                    let end = block.index(start, offsetBy: maxChars, limitedBy: block.endIndex) ?? block.endIndex
                    let piece = String(block[start..<end])
                    chunks.append(start == block.startIndex ? piece : "[[\(unit) \(index + 1)]]\n" + piece)
                    start = end
                }
            } else {
                current += block
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    static func dedupe<T>(_ items: [T], key: (T) -> String) -> [T] {
        var seen = Set<String>()
        return items.filter { seen.insert(key($0)).inserted }
    }

    // MARK: Turning extracted tasks into real tasks

    @discardableResult
    static func addToTasks(_ items: [ExtractedTask], from doc: StoredDocument, context: ModelContext) -> Int {
        let existing = (try? context.fetch(FetchDescriptor<TaskItem>())) ?? []
        var added = 0
        for item in items {
            let key = Grounding.normalize(item.title)
            if existing.contains(where: { $0.sourceDocumentID == doc.id && Grounding.normalize($0.title) == key }) { continue }
            let task = TaskItem(title: item.title, space: doc.space, origin: "document")
            task.details = item.details
            task.due = item.due
            task.sourceDocumentID = doc.id
            task.sourceTitle = doc.title
            task.sourceQuote = item.quote
            task.sourcePage = item.page
            task.sourceUnit = doc.unitName
            task.verified = item.verified
            context.insert(task)
            added += 1
        }
        if added > 0 {
            Audit.log(context, kind: "task", detail: "Added \(added) task(s) from “\(doc.title)”", space: doc.space)
        }
        try? context.save()
        return added
    }

    // MARK: Integrity

    static func verifyIntegrity(_ doc: StoredDocument, context: ModelContext) -> Bool {
        let current = (try? FileStore.sha256(of: doc.fileURL)) ?? ""
        let ok = current == doc.sha256
        Audit.log(context, kind: ok ? "integrity" : "integrity-failed",
                  detail: ok ? "Integrity check passed for “\(doc.title)” (unchanged since import)"
                             : "Integrity check FAILED for “\(doc.title)”: the stored file has changed",
                  space: doc.space)
        try? context.save()
        return ok
    }
}

enum Audit {
    @MainActor
    static func log(_ context: ModelContext, kind: String, detail: String, space: Space) {
        context.insert(AuditEvent(kind: kind, detail: detail, space: space))
    }
}
