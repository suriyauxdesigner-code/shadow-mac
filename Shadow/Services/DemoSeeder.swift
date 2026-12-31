import Foundation
import SwiftData
import AppKit
import AVFoundation

/// Demo mode: fills a separate copy of Shadow with sample data from a demo pack
/// (shadow-demo-pack.json kept on this Mac, never in the app or online).
@MainActor
@Observable
final class DemoSeeder {
    static let shared = DemoSeeder()
    private(set) var busy = false
    private(set) var status = ""

    // MARK: Pack format

    struct Pack: Decodable {
        var people: [Person]?
        var meetings: [PMeeting]?
        var documents: [PDocument]?
        var decisions: [PDecision]?
        var tasks: [PTask]?
        var notes: [PNote]?
        var feedback: [PFeedback]?
        var wins: [PWin]?
    }
    struct Person: Decodable { var name: String; var role: String? }
    struct PLine: Decodable { var speaker: String; var t: Double; var text: String }
    struct PItem: Decodable { var text: String; var quote: String? }
    struct PAction: Decodable { var title: String; var owner: String?; var quote: String? }
    struct PMeeting: Decodable {
        var key: String; var title: String; var date: String; var minutes: Double?; var app: String?
        var project: String?; var attendees: [String]?; var summary: String?
        var lines: [PLine]; var points: [PItem]?; var actions: [PAction]?; var questions: [PItem]?
    }
    struct PDocument: Decodable { var key: String; var title: String; var date: String?; var project: String?; var pages: [String] }
    struct PAlt: Decodable { var title: String; var note: String? }
    struct PEvidence: Decodable { var source: String; var quote: String; var field: String? }
    struct PAssumption: Decodable { var text: String; var status: String?; var source: String? }
    struct PDecision: Decodable {
        var key: String; var number: Int?; var title: String; var statement: String?; var why: String?
        var background: String?; var beforeThis: String?; var topic: String?; var project: String?
        var status: String?; var impact: String?; var owner: String?; var contributors: [String]?
        var date: String; var alternatives: [PAlt]?; var replaces: String?; var related: [String]?; var dependsOn: [String]?
        var evidence: [PEvidence]?; var assumptions: [PAssumption]?; var review: String?; var labels: [String]?
        var kind: String?; var reversibility: String?; var confidence: String?; var captured: Bool?
        var conflict: String?; var conflictNote: String?; var expected: String?; var actual: String?; var outcome: String?
        var comments: [PComment]?
    }
    struct PComment: Decodable { var who: String; var text: String; var date: String? }
    struct PTask: Decodable { var title: String; var priority: String?; var status: String?; var due: String?; var project: String?; var difficulty: String?; var details: String? }
    struct PNote: Decodable { var title: String; var body: String; var project: String?; var pinned: Bool? }
    struct PFeedback: Decodable { var screen: String; var comment: String; var from: String; var status: String?; var priority: String? }
    struct PWin: Decodable { var title: String; var details: String?; var date: String?; var tag: String?; var metric: String? }

    // MARK: Finding the pack

    nonisolated static func findPack() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let name = "shadow-demo-pack.json"
        let candidates = [
            home.appendingPathComponent("Personal Mac apps /Shadow Demo Pack/\(name)"),
            home.appendingPathComponent("Personal Mac apps/Shadow Demo Pack/\(name)"),
            FileStore.appSupport.appendingPathComponent(name),
            home.appendingPathComponent("Documents/Shadow Demo Pack/\(name)"),
            home.appendingPathComponent("Downloads/\(name)"),
            home.appendingPathComponent("Desktop/\(name)"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: Seeding

    func seedIfNeeded() async {
        guard FileStore.isDemo, UserDefaults.standard.bool(forKey: "demoNeedsSeed") else { return }
        await seed()
        UserDefaults.standard.set(false, forKey: "demoNeedsSeed")
    }

    func reseed() async {
        guard FileStore.isDemo else { return }
        let context = Persistence.container.mainContext
        busy = true
        status = "Clearing the demo copy…"
        try? context.delete(model: Decision.self)
        try? context.delete(model: Meeting.self)
        try? context.delete(model: StoredDocument.self)
        try? context.delete(model: TaskItem.self)
        try? context.delete(model: Note.self)
        try? context.delete(model: FeedbackEntry.self)
        try? context.delete(model: Achievement.self)
        try? context.delete(model: IndexChunk.self)
        try? context.delete(model: AuditEvent.self)
        try? context.save()
        for folder in ["Meetings", "Originals"] {
            try? FileManager.default.removeItem(at: FileStore.dataRoot.appendingPathComponent(folder))
        }
        Inbox.read = []
        await seed()
    }

    private func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    func seed() async {
        busy = true
        defer { busy = false }
        let context = Persistence.container.mainContext
        var pack: Pack?
        if let url = Self.findPack(), let data = try? Data(contentsOf: url) {
            do { pack = try JSONDecoder().decode(Pack.self, from: data) } catch { status = "The demo pack couldn’t be read: \(error.localizedDescription)" }
        }
        let p = pack ?? Self.builtIn
        let space = Space.work
        status = "Adding meetings…"

        var meetingsByKey: [String: Meeting] = [:]
        for pm in p.meetings ?? [] {
            let start = date(pm.date) ?? Date()
            let m = Meeting(title: pm.title, space: space, appName: pm.app ?? "Google Meet")
            m.startedAt = start
            m.endedAt = start.addingTimeInterval((pm.minutes ?? max(10, (pm.lines.last?.t ?? 600) / 60 + 2)) * 60)
            m.project = pm.project ?? ""
            m.attendees = pm.attendees ?? []
            m.isDemo = true
            m.status = "ready"
            let lines = pm.lines.enumerated().map { i, l -> TranscriptLine in
                let next = i + 1 < pm.lines.count ? pm.lines[i + 1].t : l.t + 8
                return TranscriptLine(speaker: l.speaker, start: l.t, end: max(l.t + 2, next - 0.5), text: l.text)
            }
            m.transcript = lines
            let normalized = lines.map { Grounding.normalize($0.text) }
            func item(_ i: PItem) -> MeetingItem {
                let index = i.quote.flatMap { Grounding.locateLine($0, in: normalized) }
                return MeetingItem(text: i.text, quote: i.quote, time: index.map { lines[$0].start }, verified: index != nil)
            }
            m.notes = MeetingNotes(
                summary: pm.summary ?? "",
                points: (pm.points ?? []).map(item),
                decisions: [],
                actions: (pm.actions ?? []).map { a in
                    let index = a.quote.flatMap { Grounding.locateLine($0, in: normalized) }
                    return MeetingAction(title: a.title, owner: a.owner, due: nil, quote: a.quote, time: index.map { lines[$0].start }, verified: index != nil)
                },
                questions: (pm.questions ?? []).map(item),
                model: "demo pack",
                createdAt: start
            )
            try? FileManager.default.createDirectory(at: m.folder, withIntermediateDirectories: true)
            context.insert(m)
            meetingsByKey[pm.key] = m
        }

        status = "Adding documents…"
        var docsByKey: [String: StoredDocument] = [:]
        for pd in p.documents ?? [] {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(pd.title.replacingOccurrences(of: "/", with: "-")).txt")
            try? pd.pages.joined(separator: "\n\n\u{0C}\n\n").write(to: tmp, atomically: true, encoding: .utf8)
            guard let imported = try? FileStore.importFile(tmp) else { continue }
            let d = StoredDocument(title: pd.title, originalFileName: tmp.lastPathComponent, storedFileName: imported.storedFileName,
                                   fileExtension: "txt", sha256: imported.sha256, sizeBytes: imported.size, space: space)
            d.pages = pd.pages
            d.project = pd.project ?? ""
            d.status = "extracted"
            if let when = date(pd.date) { d.importedAt = when }
            context.insert(d)
            docsByKey[pd.key] = d
        }

        status = "Adding decisions…"
        var decisionsByKey: [String: Decision] = [:]
        var number = 101
        for pd in (p.decisions ?? []).sorted(by: { (date($0.date) ?? .distantPast) < (date($1.date) ?? .distantPast) }) {
            let d = Decision(title: pd.title, space: space)
            d.number = pd.number ?? number
            number = max(number, d.number) + 1
            d.outcome = pd.statement ?? ""
            d.rationale = pd.why ?? ""
            d.context = pd.background ?? ""
            d.beforeThis = pd.beforeThis ?? ""
            d.topic = pd.topic ?? ""
            d.project = pd.project ?? ""
            d.status = DecisionStatus(rawValue: pd.status ?? "decided") ?? .decided
            d.impact = Priority(rawValue: pd.impact ?? "medium") ?? .medium
            d.decidedBy = pd.owner ?? ""
            d.contributors = pd.contributors ?? []
            d.decidedAt = date(pd.date) ?? Date()
            d.createdAt = d.decidedAt
            d.rejected = (pd.alternatives ?? []).map { DecisionAlternative(title: $0.title, note: $0.note ?? "") }
            d.labels = pd.labels ?? []
            d.kind = pd.kind ?? "Product"
            d.reversibility = pd.reversibility ?? "two-way"
            d.confidence = pd.confidence ?? "medium"
            d.reviewDate = date(pd.review)
            d.needsCheck = pd.captured ?? false
            d.expected = pd.expected ?? ""
            d.actual = pd.actual ?? ""
            d.outcomeRaw = pd.outcome ?? ""
            d.isDemo = true
            d.assumptions = (pd.assumptions ?? []).map { Assumption(text: $0.text, status: $0.status ?? "holding", source: $0.source ?? "") }
            var links: [EvidenceLink] = []
            for e in pd.evidence ?? [] {
                let parts = e.source.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                if parts[0] == "meeting", let m = meetingsByKey[parts[1]] {
                    let lines = m.transcript
                    let index = Grounding.locateLine(e.quote, in: lines.map { Grounding.normalize($0.text) })
                    links.append(EvidenceLink(kind: "meeting", sourceID: m.id, sourceTitle: m.title, quote: e.quote,
                                              location: index.map { formatClock(lines[$0].start) } ?? "", verified: index != nil,
                                              speaker: index.map { lines[$0].speaker }, time: index.map { lines[$0].start }, field: e.field))
                    if d.meetingID == nil { d.meetingID = m.id; d.capturedFrom = m.title; d.origin = "meeting" }
                } else if parts[0] == "doc", let doc = docsByKey[parts[1]] {
                    let page = Grounding.locate(e.quote, in: doc.pages.map(Grounding.normalize))
                    links.append(EvidenceLink(kind: "document", sourceID: doc.id, sourceTitle: doc.title, quote: e.quote,
                                              location: page.map { "\(doc.unitName) \($0)" } ?? "", verified: page != nil, field: e.field))
                    if d.documentID == nil { d.documentID = doc.id }
                }
            }
            d.evidence = links
            var history = [DecisionChange(at: d.decidedAt, kind: "capture", who: "Shadow",
                                          text: d.capturedFrom.isEmpty ? "Recorded from the documents" : "Captured from “\(d.capturedFrom)”")]
            for c in pd.comments ?? [] {
                history.append(DecisionChange(at: date(c.date) ?? d.decidedAt.addingTimeInterval(3600), kind: "comment", who: c.who, text: c.text))
            }
            d.history = history
            context.insert(d)
            decisionsByKey[pd.key] = d
            if let m = d.meetingID.flatMap({ id in meetingsByKey.values.first { $0.id == id } }), var notes = m.notes,
               let q = links.first(where: { $0.kind == "meeting" }) {
                notes.decisions.append(MeetingItem(text: d.title, quote: q.quote, time: q.time, verified: q.verified, savedID: d.id))
                m.notes = notes
            }
        }
        for pd in p.decisions ?? [] {
            guard let d = decisionsByKey[pd.key] else { continue }
            if let r = pd.replaces, let old = decisionsByKey[r] { d.replacesID = old.id }
            d.relatedIDs = (pd.related ?? []).compactMap { decisionsByKey[$0]?.id }
            d.dependsOnIDs = (pd.dependsOn ?? []).compactMap { decisionsByKey[$0]?.id }
            if let c = pd.conflict, let other = decisionsByKey[c] {
                d.conflictID = other.id
                d.conflictNote = pd.conflictNote ?? ""
            }
        }

        status = "Adding tasks, notes and feedback…"
        for t in p.tasks ?? [] {
            let task = TaskItem(title: t.title, space: space, origin: "demo", priority: Priority(rawValue: t.priority ?? "medium") ?? .medium)
            task.project = t.project ?? ""
            task.details = t.details ?? ""
            task.status = TaskStatus(rawValue: t.status ?? "todo") ?? .todo
            task.difficulty = Difficulty(rawValue: t.difficulty ?? "medium") ?? .medium
            if task.status == .done { task.isDone = true; task.completedAt = Date().addingTimeInterval(-Double.random(in: 3600...400000)) }
            if let d = date(t.due) { task.dueDate = d }
            context.insert(task)
        }
        for n in p.notes ?? [] {
            let note = Note(title: n.title, body: n.body, space: space)
            note.project = n.project ?? ""
            note.pinned = n.pinned ?? false
            context.insert(note)
        }
        for f in p.feedback ?? [] {
            let entry = FeedbackEntry(screen: f.screen, comment: f.comment, fromWho: f.from, space: space)
            entry.statusRaw = f.status ?? "open"
            entry.priorityRaw = f.priority ?? "medium"
            entry.isAddressed = entry.statusRaw == "resolved"
            context.insert(entry)
        }
        for w in p.wins ?? [] {
            let a = Achievement(title: w.title, details: w.details ?? "", tag: w.tag ?? "Win", space: space)
            if let d = date(w.date) { a.date = d }
            a.metric = w.metric ?? ""
            context.insert(a)
        }
        try? context.save()
        status = "Demo data ready · \(decisionsByKey.count) decisions, \(meetingsByKey.count) meetings, \(docsByKey.count) documents"

        // Voices for the demo meetings, so "play this moment" works. Runs quietly in the background.
        let meetings = Array(meetingsByKey.values)
        Task {
            for m in meetings {
                status = "Recording voices for “\(m.title)”…"
                await DemoVoices.render(m)
                try? context.save()
            }
            status = "Demo data ready"
            await Indexer.shared.refresh(context: context)
        }
    }

    // A tiny fallback so demo mode works even without a pack.
    static let builtIn = Pack(
        people: [Person(name: "Maya Chen", role: "Product manager"), Person(name: "Lena Ortiz", role: "Design lead")],
        meetings: [PMeeting(key: "m1", title: "Weekly product review", date: "2026-12-14T10:00:00", minutes: 30, app: "Google Meet",
                            project: "Sample project", attendees: ["Maya Chen", "Lena Ortiz", "You"],
                            summary: "The team agreed to ship uploads first and leave booking for later.",
                            lines: [PLine(speaker: "Maya Chen", t: 4, text: "Let's decide how people add bookings to a trip."),
                                    PLine(speaker: "Lena Ortiz", t: 12, text: "In the study nobody booked in one place, they kept PDFs and screenshots."),
                                    PLine(speaker: "Maya Chen", t: 24, text: "So we don't sell tickets. You add the ones you've bought."),
                                    PLine(speaker: "You", t: 33, text: "Then Add ticket should be a quick action on Home.")],
                            points: nil, actions: [PAction(title: "Design the Add ticket quick action", owner: "You", quote: "Then Add ticket should be a quick action on Home.")],
                            questions: nil)],
        documents: nil,
        decisions: [PDecision(key: "d1", number: 101, title: "Travellers upload tickets instead of booking in the app",
                              statement: "People book wherever they like and add the ticket to the trip.",
                              why: "Without partner integrations, in-app booking can't work.", background: nil, beforeThis: nil,
                              topic: "Bookings", project: "Sample project", status: "implemented", impact: "high", owner: "Maya Chen",
                              contributors: ["Lena Ortiz", "You"], date: "2026-12-14", alternatives: [PAlt(title: "Partner booking APIs", note: "Needs integrations we can't afford")],
                              replaces: nil, related: nil, dependsOn: nil,
                              evidence: [PEvidence(source: "meeting:m1", quote: "So we don't sell tickets. You add the ones you've bought.", field: "statement")],
                              assumptions: [PAssumption(text: "Most travellers keep tickets as PDFs or screenshots", status: "holding", source: "Diary study")],
                              review: "2027-03-14", labels: ["tickets"], kind: "Product", reversibility: "two-way", confidence: "high",
                              captured: true, conflict: nil, conflictNote: nil, expected: nil, actual: nil, outcome: nil, comments: nil)],
        tasks: [PTask(title: "Design the Add ticket quick action", priority: "high", status: "doing", due: nil, project: "Sample project", difficulty: "medium", details: nil)],
        notes: nil, feedback: nil, wins: nil)
}

/// Speaks a demo meeting's transcript with different system voices and saves it as the meeting's audio,
/// keeping the two sides (you / others) in step, then updates the line times to match.
@MainActor
enum DemoVoices {
    static func render(_ meeting: Meeting) async {
        let lines = meeting.transcript
        guard !lines.isEmpty, !FileManager.default.fileExists(atPath: meeting.systemURL.path) else { return }
        guard let you = try? AudioFileSink(url: meeting.micURL), let others = try? AudioFileSink(url: meeting.systemURL) else { return }
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") }
        var voiceFor: [String: AVSpeechSynthesisVoice] = [:]
        var cursor = 0.0
        var out: [TranscriptLine] = []
        let speakers = meeting.speakers
        for (i, s) in speakers.enumerated() where !voices.isEmpty {
            voiceFor[s] = voices[(i * 7 + 3) % voices.count]
        }
        for line in lines {
            let buffers = await synthesize(line.text, voice: voiceFor[line.speaker])
            let frames = buffers.reduce(0) { $0 + Double($1.frameLength) / $1.format.sampleRate }
            let isYou = line.speaker == "You" || line.speaker.lowercased().hasPrefix("suriya")
            for b in buffers {
                (isYou ? you : others).append(b)
                if let silent = silence(like: b) { (isYou ? others : you).append(silent) }
            }
            // Short pause between speakers.
            if let fmt = buffers.first?.format, let gap = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(fmt.sampleRate * 0.6)) {
                gap.frameLength = gap.frameCapacity
                you.append(gap); others.append(gap)
            }
            out.append(TranscriptLine(speaker: line.speaker, start: cursor, end: cursor + frames, text: line.text))
            cursor += frames + 0.6
        }
        try? await Task.sleep(for: .milliseconds(400))
        you.close()
        others.close()
        meeting.transcript = out
        meeting.hasSystemAudio = true
        meeting.endedAt = meeting.startedAt.addingTimeInterval(cursor)
        // Re-point evidence times at the new line times.
        if var notes = meeting.notes {
            let normalized = out.map { Grounding.normalize($0.text) }
            func retime(_ q: String?) -> Double? { q.flatMap { Grounding.locateLine($0, in: normalized) }.map { out[$0].start } }
            notes.decisions = notes.decisions.map { var c = $0; c.time = retime(c.quote) ?? c.time; return c }
            notes.actions = notes.actions.map { var c = $0; c.time = retime(c.quote) ?? c.time; return c }
            notes.points = notes.points.map { var c = $0; c.time = retime(c.quote) ?? c.time; return c }
            meeting.notes = notes
        }
        let context = Persistence.container.mainContext
        let decisions = (try? context.fetch(FetchDescriptor<Decision>())) ?? []
        let normalized = out.map { Grounding.normalize($0.text) }
        for d in decisions where d.meetingID == meeting.id {
            d.evidence = d.evidence.map { e in
                guard e.kind == "meeting", e.sourceID == meeting.id, let i = Grounding.locateLine(e.quote, in: normalized) else { return e }
                var c = e
                c.time = out[i].start
                c.location = formatClock(out[i].start)
                return c
            }
        }
    }

    private static func silence(like b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let s = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength) else { return nil }
        s.frameLength = b.frameLength
        return s
    }

    private final class Collector: @unchecked Sendable {
        var buffers: [AVAudioPCMBuffer] = []
        var done = false
    }

    private static let synth = AVSpeechSynthesizer()

    private static func synthesize(_ text: String, voice: AVSpeechSynthesisVoice?) async -> [AVAudioPCMBuffer] {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = 0.5
        let collector = Collector()
        return await withCheckedContinuation { continuation in
            synth.write(utterance) { buffer in
                guard !collector.done else { return }
                if let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 {
                    collector.buffers.append(pcm)
                } else {
                    collector.done = true
                    continuation.resume(returning: collector.buffers)
                }
            }
        }
    }
}

enum Relauncher {
    /// Quits and opens Shadow again (used when switching to or from demo data).
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1.2; /usr/bin/open \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}
