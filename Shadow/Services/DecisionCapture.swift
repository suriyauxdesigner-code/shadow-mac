import Foundation
import SwiftData

/// Turns decisions found in meeting notes into full decision records (Figma: "Shadow saved these on its own").
/// Each one keeps the exact transcript line as evidence, is marked "Captured" for checking in the Inbox,
/// and is compared with earlier decisions on the same topic to flag replacements and conflicts.
@MainActor
enum DecisionCapture {
    private struct Structured: Decodable {
        var title: String?
        var statement: String?
        var why: String?
        var topic: String?
        var owner: String?
        var alternatives: FlexStrings?
        var replaces: String?
        var conflicts: String?
        var conflictNote: String?
    }

    static var autoCapture: Bool { UserDefaults.standard.object(forKey: "autoCaptureDecisions") as? Bool ?? true }

    static func capture(from meeting: Meeting, context: ModelContext) async {
        guard autoCapture, let notes = meeting.notes else { return }
        let existing = ((try? context.fetch(FetchDescriptor<Decision>())) ?? []).filter { $0.spaceRaw == meeting.spaceRaw }
        let already = Set(existing.filter { $0.meetingID == meeting.id }.map { Grounding.normalize($0.title) })
        let topics = Array(Set(existing.map(\.topic).filter { !$0.isEmpty })).sorted()
        let lines = meeting.transcript
        var number = Decision.nextNumber(in: context)
        var created = 0

        for item in notes.decisions where item.verified && item.savedID == nil {
            if already.contains(Grounding.normalize(item.text)) { continue }
            let speakerLine = item.time.flatMap { t in lines.min { abs($0.start - t) < abs($1.start - t) } }
            let nearby = lines.filter { l in
                guard let t = item.time else { return false }
                return l.start >= t - 90 && l.start <= t + 45
            }
            let recent = existing.filter { $0.status.isActive }.sorted { $0.decidedAt > $1.decidedAt }.prefix(40)
            let catalogue = recent.map { "\($0.displayID) [\($0.topic)] \($0.displayTitle)" }.joined(separator: "\n")
            let user = """
            Decision found in the meeting “\(meeting.title)”: \(item.text)
            Exact line: "\(item.quote ?? "")"

            Conversation around it:
            \(nearby.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n"))

            Existing topics: \(topics.isEmpty ? "(none)" : topics.joined(separator: "; "))

            Earlier decisions still in force:
            \(catalogue.isEmpty ? "(none)" : catalogue)
            """
            var s = Structured()
            if let reply = try? await AISettings.client.json(Structured.self, system: Prompts.captureSystem, user: user, numCtx: 8192) {
                s = reply
            }

            let d = Decision(title: clean(s.title) ?? item.text, space: meeting.space)
            d.number = number; number += 1
            d.outcome = clean(s.statement) ?? item.text
            d.rationale = clean(s.why) ?? ""
            d.topic = clean(s.topic) ?? ""
            d.decidedBy = clean(s.owner) ?? (speakerLine?.speaker ?? "")
            if d.decidedBy == "Others" { d.decidedBy = "" }
            d.rejected = (s.alternatives?.values ?? []).filter { !$0.isEmpty }.map { DecisionAlternative(title: $0) }
            d.decidedAt = meeting.startedAt.addingTimeInterval(item.time ?? 0)
            d.project = meeting.project
            d.origin = "meeting"
            d.meetingID = meeting.id
            d.capturedFrom = meeting.title
            d.needsCheck = true
            d.contributors = meeting.speakers.filter { $0 != "Others" }
            d.reviewDate = Calendar.current.date(byAdding: .month, value: 3, to: Date())
            if let quote = item.quote {
                d.evidence = [EvidenceLink(kind: "meeting", sourceID: meeting.id, sourceTitle: meeting.title, quote: quote,
                                           location: item.time.map(formatClock) ?? "", verified: item.verified,
                                           speaker: speakerLine?.speaker, time: item.time, field: "statement")]
            }
            if let r = clean(s.replaces), let old = existing.first(where: { $0.displayID == r.uppercased() }) {
                d.replacesID = old.id
                d.beforeThis = "\(old.displayTitle) (\(old.displayID))"
                old.log(DecisionChange(kind: "status", who: "Shadow", field: "Status", oldValue: old.status.title, newValue: DecisionStatus.superseded.title,
                                       text: "Replaced by a decision in “\(meeting.title)”"))
                old.status = .superseded
            } else if let c = clean(s.conflicts), let other = existing.first(where: { $0.displayID == c.uppercased() }) {
                d.conflictID = other.id
                d.conflictNote = clean(s.conflictNote) ?? "May contradict \(other.displayID) “\(other.displayTitle)”."
            }
            d.log(DecisionChange(kind: "capture", who: "Shadow", text: "Captured from “\(meeting.title)”"))
            context.insert(d)
            created += 1
            var updated = notes
            if let i = updated.decisions.firstIndex(where: { $0.id == item.id }) {
                updated.decisions[i].savedID = d.id
                meeting.notes = updated
            }
        }
        if created > 0 {
            Audit.log(context, kind: "decision", detail: "Captured \(created) decision\(created == 1 ? "" : "s") from “\(meeting.title)”", space: meeting.space)
            try? context.save()
            Notifier.post(title: "Captured \(created) decision\(created == 1 ? "" : "s")", body: "From \(meeting.title). Check them in the Inbox.")
        }
    }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty,
              !["none", "null", "n/a", "not mentioned", "-"].contains(t.lowercased()) else { return nil }
        return t
    }
}
