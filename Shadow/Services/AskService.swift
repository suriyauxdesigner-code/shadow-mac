import Foundation
import SwiftData
import Accelerate

/// Local search index for Ask: splits documents, notes, meetings and decisions into passages,
/// turns them into vectors with Ollama's nomic-embed-text, and searches them. Everything stays on this Mac.
@MainActor
@Observable
final class Indexer {
    static let shared = Indexer()
    static let embedModel = "nomic-embed-text"

    enum Phase: Equatable {
        case idle
        case preparing(Double)
        case indexing(Int, Int)
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var lastRun: Date?
    private var running = false

    var statusText: String {
        switch phase {
        case .idle: return "Search index not built yet"
        case .preparing(let f): return "Getting the search model · \(Int(f * 100))%"
        case .indexing(let d, let t): return "Indexing \(d) of \(t)…"
        case .ready: return "Search index up to date"
        case .failed(let m): return m
        }
    }

    // MARK: Embeddings

    private struct EmbedResponse: Decodable { var embeddings: [[Float]] }

    func embed(_ texts: [String]) async throws -> [[Float]] {
        var request = URLRequest(url: AISettings.baseURL.appendingPathComponent("api/embed"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": Self.embedModel, "input": texts, "keep_alive": "3m"])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AIError.server(String(data: data, encoding: .utf8) ?? "embedding failed")
        }
        return try JSONDecoder().decode(EmbedResponse.self, from: data).embeddings.map(Self.normalized)
    }

    private func ensureEmbedModel() async throws {
        await AIRuntime.shared.ensureReady()
        guard AIRuntime.shared.isReady else { throw AIError.notRunning }
        let installed = (try? await AISettings.client.installedModels()) ?? []
        if installed.contains(where: { $0 == Self.embedModel || $0 == Self.embedModel + ":latest" }) { return }
        phase = .preparing(0)
        var request = URLRequest(url: AISettings.baseURL.appendingPathComponent("api/pull"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60 * 60
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": Self.embedModel, "stream": true])
        let (bytes, _) = try await URLSession.shared.bytes(for: request)
        for try await line in bytes.lines {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let error = obj["error"] as? String { throw RuntimeError("Search model download failed: \(error)") }
            if (obj["status"] as? String) == "success" { return }
            let total = (obj["total"] as? NSNumber)?.doubleValue ?? 0
            let done = (obj["completed"] as? NSNumber)?.doubleValue ?? 0
            if total > 0 { phase = .preparing(min(1, done / total)) }
        }
    }

    nonisolated static func normalized(_ v: [Float]) -> [Float] {
        var norm: Float = 0
        vDSP_svesq(v, 1, &norm, vDSP_Length(v.count))
        norm = sqrt(norm)
        guard norm > 0 else { return v }
        return v.map { $0 / norm }
    }

    nonisolated static func pack(_ v: [Float]) -> Data { v.withUnsafeBufferPointer { Data(buffer: $0) } }
    nonisolated static func unpack(_ d: Data) -> [Float] {
        d.withUnsafeBytes { raw in Array(raw.bindMemory(to: Float.self)) }
    }

    // MARK: Building the index

    private struct Passage {
        var kind: String
        var id: UUID
        var title: String
        var version: String
        var location: String
        var text: String
        var space: Space
    }

    /// Indexes anything new or changed. Cheap to call often.
    func refresh(context: ModelContext) async {
        guard !running else { return }
        running = true
        defer { running = false }
        do {
            try await ensureEmbedModel()
            let existing = (try? context.fetch(FetchDescriptor<IndexChunk>())) ?? []
            var versions: [UUID: String] = [:]
            for c in existing { versions[c.sourceID] = c.sourceVersion }

            var sources: [(UUID, String, [Passage])] = []
            var liveIDs = Set<UUID>()
            for doc in (try? context.fetch(FetchDescriptor<StoredDocument>())) ?? [] where !doc.pages.isEmpty {
                liveIDs.insert(doc.id)
                let v = doc.sha256 + "-\(doc.pages.count)"
                if versions[doc.id] == v { continue }
                sources.append((doc.id, v, passages(doc: doc, version: v)))
            }
            for note in (try? context.fetch(FetchDescriptor<Note>())) ?? [] where !note.body.isEmpty {
                liveIDs.insert(note.id)
                let v = "\(note.updatedAt.timeIntervalSince1970)"
                if versions[note.id] == v { continue }
                sources.append((note.id, v, split(note.body).map {
                    Passage(kind: "note", id: note.id, title: note.displayTitle, version: v, location: "Note", text: $0, space: note.space)
                }))
            }
            for meeting in (try? context.fetch(FetchDescriptor<Meeting>())) ?? [] where meeting.status == "ready" {
                liveIDs.insert(meeting.id)
                let v = "\(meeting.transcript.count)-\(meeting.notes?.createdAt.timeIntervalSince1970 ?? 0)"
                if versions[meeting.id] == v { continue }
                sources.append((meeting.id, v, passages(meeting: meeting, version: v)))
            }
            for d in (try? context.fetch(FetchDescriptor<Decision>())) ?? [] {
                liveIDs.insert(d.id)
                let v = "\(d.updatedAt.timeIntervalSince1970)"
                if versions[d.id] == v { continue }
                let text = "Decision: \(d.title)\nContext: \(d.context)\nDecided: \(d.outcome)\nWhy: \(d.rationale)\nBy: \(d.decidedBy) on \(d.decidedAt.formatted(date: .abbreviated, time: .omitted))"
                sources.append((d.id, v, [Passage(kind: "decision", id: d.id, title: d.title, version: v, location: "Decision", text: text, space: d.space)]))
            }

            // Remove chunks for deleted sources.
            for c in existing where !liveIDs.contains(c.sourceID) { context.delete(c) }

            let total = sources.count
            for (index, source) in sources.enumerated() {
                phase = .indexing(index + 1, total)
                for c in existing where c.sourceID == source.0 { context.delete(c) }
                let items = source.2
                var start = 0
                while start < items.count {
                    let batch = Array(items[start..<min(items.count, start + 16)])
                    let vectors = try await embed(batch.map { "search_document: " + $0.title + "\n" + $0.text })
                    for (p, v) in zip(batch, vectors) {
                        context.insert(IndexChunk(sourceKind: p.kind, sourceID: p.id, sourceTitle: p.title, sourceVersion: p.version,
                                                  location: p.location, text: p.text, vector: Self.pack(v), space: p.space))
                    }
                    start += 16
                }
                try? context.save()
            }
            try? context.save()
            lastRun = Date()
            phase = .ready
        } catch {
            phase = .failed("Search index paused: \(error.localizedDescription)")
        }
    }

    func indexMeeting(_ meeting: Meeting, context: ModelContext) async {
        await refresh(context: context)
    }

    private func passages(doc: StoredDocument, version: String) -> [Passage] {
        var out: [Passage] = []
        for (i, page) in doc.pages.enumerated() {
            for piece in split(page) {
                out.append(Passage(kind: "document", id: doc.id, title: doc.title, version: version,
                                   location: "\(doc.unitName) \(i + 1)", text: piece, space: doc.space))
            }
        }
        return out
    }

    private func passages(meeting: Meeting, version: String) -> [Passage] {
        var out: [Passage] = []
        var current = ""
        var startTime: Double = 0
        for line in meeting.transcript {
            if current.isEmpty { startTime = line.start }
            current += "\(line.speaker): \(line.text)\n"
            if current.count > 900 {
                out.append(Passage(kind: "meeting", id: meeting.id, title: meeting.title, version: version,
                                   location: formatClock(startTime), text: current, space: meeting.space))
                current = ""
            }
        }
        if !current.isEmpty {
            out.append(Passage(kind: "meeting", id: meeting.id, title: meeting.title, version: version,
                               location: formatClock(startTime), text: current, space: meeting.space))
        }
        for (i, text) in meeting.slideText.enumerated() where !text.isEmpty {
            out.append(Passage(kind: "meeting", id: meeting.id, title: meeting.title, version: version,
                               location: "Slide \(i + 1)", text: text, space: meeting.space))
        }
        return out
    }

    /// ~900 character passages on paragraph/sentence boundaries.
    private func split(_ text: String) -> [String] {
        let paragraphs = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var out: [String] = []
        var current = ""
        for p in paragraphs {
            if current.count + p.count > 900, !current.isEmpty {
                out.append(current)
                current = ""
            }
            if p.count > 1200 {
                var rest = Substring(p)
                while !rest.isEmpty {
                    let piece = rest.prefix(900)
                    out.append(String(piece))
                    rest = rest.dropFirst(piece.count)
                }
            } else {
                current += (current.isEmpty ? "" : "\n") + p
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    // MARK: Search

    struct Hit {
        var chunk: IndexChunk
        var score: Float
    }

    func search(_ query: String, space: Space, kinds: Set<String>? = nil, limit: Int = 8, context: ModelContext) async throws -> [Hit] {
        let vector = try await embed(["search_query: " + query]).first ?? []
        let chunks = ((try? context.fetch(FetchDescriptor<IndexChunk>())) ?? [])
            .filter { $0.spaceRaw == space.rawValue && (kinds == nil || kinds!.contains($0.sourceKind)) }
        let terms = Set(Grounding.normalize(query).split(separator: " ").map(String.init).filter { $0.count > 3 })
        var hits: [Hit] = []
        for c in chunks {
            let v = Self.unpack(c.vector)
            guard v.count == vector.count else { continue }
            var dot: Float = 0
            vDSP_dotpr(v, 1, vector, 1, &dot, vDSP_Length(v.count))
            if !terms.isEmpty {
                let hay = Grounding.normalize(c.text)
                let matched = terms.filter { hay.contains($0) }.count
                dot += 0.08 * Float(matched) / Float(terms.count)
            }
            hits.append(Hit(chunk: c, score: dot))
        }
        hits.sort { $0.score > $1.score }
        // Keep at most 3 passages per source so one long document doesn't crowd out the rest.
        var perSource: [UUID: Int] = [:]
        var out: [Hit] = []
        for h in hits {
            let n = perSource[h.chunk.sourceID, default: 0]
            if n >= 3 { continue }
            perSource[h.chunk.sourceID] = n + 1
            out.append(h)
            if out.count >= limit { break }
        }
        return out
    }
}

/// Answers questions from your own material, with verified quotes.
@MainActor
enum AskService {
    private struct RawCitation: Decodable { var source: Int?; var quote: String? }
    private struct RawAnswer: Decodable { var found: Bool?; var answer: String?; var citations: [RawCitation]? }

    static func ask(_ question: String, space: Space, kinds: Set<String>?, context: ModelContext) async throws -> AskEntry {
        await Indexer.shared.refresh(context: context)
        let hits = try await Indexer.shared.search(question, space: space, kinds: kinds, limit: 8, context: context)
        let entry = AskEntry(question: question, space: space)
        guard !hits.isEmpty else {
            entry.answer = "There’s nothing in your \(space.title) space that answers this yet. Add documents, notes or meetings first."
            entry.notFound = true
            context.insert(entry)
            return entry
        }
        var sources = ""
        for (i, h) in hits.enumerated() {
            sources += "[\(i + 1)] \(h.chunk.sourceTitle) — \(h.chunk.location)\n\(h.chunk.text)\n\n"
        }
        let user = "SOURCES\n\(sources)QUESTION\n\(question)"
        let raw = try await AISettings.client.json(RawAnswer.self, system: Prompts.askSystem, user: user, numCtx: 12288)
        entry.answer = (raw.answer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        entry.notFound = raw.found == false
        var citations: [AskCitation] = []
        var seen = Set<Int>()
        for c in raw.citations ?? [] {
            guard let n = c.source, n >= 1, n <= hits.count else { continue }
            let chunk = hits[n - 1].chunk
            let quote = (c.quote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            citations.append(AskCitation(number: n, sourceKind: chunk.sourceKind, sourceID: chunk.sourceID,
                                         sourceTitle: chunk.sourceTitle, location: chunk.location, quote: quote,
                                         verified: !quote.isEmpty && Grounding.contains(quote, in: chunk.text)))
            seen.insert(n)
        }
        // Sources cited in the answer text but missing from the list.
        let regex = try? NSRegularExpression(pattern: "\\[(\\d+)\\]")
        let ns = entry.answer as NSString
        for m in regex?.matches(in: entry.answer, range: NSRange(location: 0, length: ns.length)) ?? [] {
            if let n = Int(ns.substring(with: m.range(at: 1))), n >= 1, n <= hits.count, !seen.contains(n) {
                let chunk = hits[n - 1].chunk
                citations.append(AskCitation(number: n, sourceKind: chunk.sourceKind, sourceID: chunk.sourceID,
                                             sourceTitle: chunk.sourceTitle, location: chunk.location, quote: "", verified: false))
                seen.insert(n)
            }
        }
        entry.citations = citations.sorted { $0.number < $1.number }
        context.insert(entry)
        try? context.save()
        return entry
    }
}
