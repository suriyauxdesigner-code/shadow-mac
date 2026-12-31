import SwiftUI
import SwiftData
import AppKit

/// Edit every field of a decision. Changes are recorded in Activity so they can be undone.
struct DecisionEditor: View {
    @Bindable var decision: Decision
    var isNew: Bool
    var onDone: () -> Void
    @Environment(\.modelContext) private var context
    @Query private var allDecisions: [Decision]

    @State private var title = ""
    @State private var statement = ""
    @State private var why = ""
    @State private var background = ""
    @State private var beforeThis = ""
    @State private var owner = ""
    @State private var contributors = ""
    @State private var project = ""
    @State private var topic = ""
    @State private var labels = ""
    @State private var kind = ""
    @State private var status: DecisionStatus = .decided
    @State private var impact: Priority = .medium
    @State private var decided: Date? = Date()
    @State private var alternatives: [DecisionAlternative] = []
    @State private var newAlt = ""
    @State private var newAltNote = ""
    @State private var loaded = false

    private var topics: [String] { Array(Set(allDecisions.map(\.topic).filter { !$0.isEmpty })).sorted() }
    private var projects: [String] { Array(Set(allDecisions.map(\.project).filter { !$0.isEmpty })).sorted() }

    var body: some View {
        DialogFrame(title: isNew ? "New decision" : "Edit \(decision.displayID)",
                    subtitle: "Write it the way you’d explain it to someone joining the team.") {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    field("What was decided") { TextField("e.g. Merchants can’t edit targeting", text: $title).textFieldStyle(.shadow) }
                    field("The decision in one or two sentences") { TextEditor(text: $statement).editorBox(minHeight: 60) }
                    field("Why") { TextEditor(text: $why).editorBox(minHeight: 70) }
                    HStack(alignment: .top, spacing: 12) {
                        field("Background") { TextEditor(text: $background).editorBox(minHeight: 60) }
                        field("Before this (what was true)") { TextEditor(text: $beforeThis).editorBox(minHeight: 60) }
                    }
                    HStack(spacing: 12) {
                        field("Status") {
                            Dropdown(selection: $status, options: DecisionStatus.allCases, title: { $0.title })
                        }
                        field("Impact") {
                            Dropdown(selection: $impact, options: Priority.allCases, title: { $0.title })
                        }
                        field("Decided on") { DateField(date: $decided, allowsClear: false) }
                    }
                    HStack(spacing: 12) {
                        field("Owner") { TextField("Who made the call", text: $owner).textFieldStyle(.shadow) }
                        field("Contributors (comma separated)") { TextField("Names", text: $contributors).textFieldStyle(.shadow) }
                    }
                    HStack(spacing: 12) {
                        field("Topic") { comboField($topic, options: topics, placeholder: "e.g. Campaign budget") }
                        field("Project") { comboField($project, options: projects, placeholder: "Project") }
                    }
                    HStack(spacing: 12) {
                        field("Labels (comma separated)") { TextField("e.g. budget, copy", text: $labels).textFieldStyle(.shadow) }
                        field("Type") { TextField("Product, Design, Technical…", text: $kind).textFieldStyle(.shadow) }
                    }
                    field("Options that were not chosen") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(alternatives) { a in
                                HStack {
                                    Image(systemName: "circle.dotted").font(.system(size: 10)).foregroundStyle(Theme.muted)
                                    Text(a.title).font(.sBodyS)
                                    if !a.note.isEmpty { Text("· \(a.note)").font(.sCaption).foregroundStyle(Theme.gray) }
                                    Spacer()
                                    Button { alternatives.removeAll { $0.id == a.id } } label: { Image(systemName: "xmark").font(.system(size: 9)) }
                                        .buttonStyle(.plain).foregroundStyle(Theme.muted)
                                }
                            }
                            HStack(spacing: 8) {
                                TextField("Option", text: $newAlt).textFieldStyle(.shadow)
                                TextField("Why not (optional)", text: $newAltNote).textFieldStyle(.shadow)
                                Button("Add") { addAlt() }.buttonStyle(.shadowSecondarySmall)
                            }
                            .onSubmit(addAlt)
                        }
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 8)
            }
            .frame(maxHeight: 560)
        } footer: {
            HStack {
                Spacer()
                Button("Cancel") { onDone() }.buttonStyle(.shadowSecondary)
                Button(isNew ? "Save decision" : "Save changes") { save() }.buttonStyle(.shadowPrimary)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .onAppear(perform: load)
    }

    private func field<C: View>(_ label: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldCaption(text: label)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func comboField(_ text: Binding<String>, options: [String], placeholder: String) -> some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: text).textFieldStyle(.shadow)
            if !options.isEmpty {
                Menu {
                    ForEach(options, id: \.self) { o in Button(o) { text.wrappedValue = o } }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.gray)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
                }
            }
        }
    }

    private func addAlt() {
        let t = newAlt.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        alternatives.append(DecisionAlternative(title: t, note: newAltNote.trimmingCharacters(in: .whitespaces)))
        newAlt = ""; newAltNote = ""
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        title = decision.title; statement = decision.outcome; why = decision.rationale
        background = decision.context; beforeThis = decision.beforeThis
        owner = decision.decidedBy; contributors = decision.contributors.joined(separator: ", ")
        project = decision.project; topic = decision.topic; labels = decision.labels.joined(separator: ", ")
        kind = decision.kind; status = decision.status; impact = decision.impact; decided = decision.decidedAt
        alternatives = decision.rejected
    }

    private func split(_ s: String) -> [String] {
        s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func save() {
        let d = decision
        if !isNew {
            d.recordEdit("Title", from: d.title, to: title)
            d.recordEdit("Statement", from: d.outcome, to: statement)
            d.recordEdit("Why", from: d.rationale, to: why)
            d.recordEdit("Background", from: d.context, to: background)
            d.recordEdit("Owner", from: d.decidedBy, to: owner)
            d.recordEdit("Project", from: d.project, to: project)
            d.recordEdit("Topic", from: d.topic, to: topic)
            if d.status != status { d.log(DecisionChange(kind: "status", field: "Status", oldValue: d.status.title, newValue: status.title)) }
        }
        d.title = title.trimmingCharacters(in: .whitespaces)
        d.outcome = statement; d.rationale = why; d.context = background; d.beforeThis = beforeThis
        d.decidedBy = owner; d.contributors = split(contributors)
        d.project = project; d.topic = topic; d.labels = split(labels); d.kind = kind
        d.status = status; d.impact = impact; d.decidedAt = decided ?? Date()
        d.rejected = alternatives
        d.updatedAt = Date()
        try? context.save()
        onDone()
    }
}

/// Replace a decision with a new one; the old one becomes "Superseded" and both stay linked.
struct SupersedeDialog: View {
    let old: Decision
    var onCreated: (UUID) -> Void
    @Environment(\.modelContext) private var context
    @State private var title = ""
    @State private var statement = ""
    @State private var why = ""

    var body: some View {
        DialogFrame(title: "Supersede \(old.displayID)", subtitle: "Record what replaces “\(old.displayTitle)”. The old decision stays, marked superseded, so the history is kept.") {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    FieldCaption(text: "New decision")
                    TextField("What was decided instead", text: $title).textFieldStyle(.shadow)
                }
                VStack(alignment: .leading, spacing: 6) {
                    FieldCaption(text: "In one or two sentences")
                    TextEditor(text: $statement).editorBox(minHeight: 60)
                }
                VStack(alignment: .leading, spacing: 6) {
                    FieldCaption(text: "Why it changed")
                    TextEditor(text: $why).editorBox(minHeight: 70)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 8)
        } footer: {
            HStack {
                Spacer()
                Button("Supersede") { create() }.buttonStyle(.shadowPrimary)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
    }

    private func create() {
        let d = Decision(title: title.trimmingCharacters(in: .whitespaces), space: old.space)
        d.number = Decision.nextNumber(in: context)
        d.outcome = statement; d.rationale = why
        d.topic = old.topic; d.project = old.project; d.labels = old.labels; d.kind = old.kind
        d.decidedBy = old.decidedBy; d.impact = old.impact
        d.replacesID = old.id
        d.beforeThis = "\(old.displayTitle) (\(old.displayID), \(old.decidedAt.formatted(.dateTime.day().month(.abbreviated))))"
        d.log(DecisionChange(kind: "capture", text: "Created to replace \(old.displayID)"))
        old.log(DecisionChange(kind: "status", field: "Status", oldValue: old.status.title, newValue: DecisionStatus.superseded.title))
        old.status = .superseded
        context.insert(d)
        try? context.save()
        onCreated(d.id)
    }
}

// MARK: - Evidence dialogs

struct AddEvidenceDialog: View {
    let space: Space
    var onAdd: (EvidenceLink) -> Void
    @Query(sort: \StoredDocument.importedAt, order: .reverse) private var docs: [StoredDocument]
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @Query(sort: \Note.updatedAt, order: .reverse) private var notes: [Note]
    @State private var kind = "Document"
    @State private var sourceID: UUID?
    @State private var quote = ""

    private struct Source: Hashable { var id: UUID; var title: String }

    private var sources: [Source] {
        switch kind {
        case "Meeting": return meetings.filter { $0.spaceRaw == space.rawValue }.map { Source(id: $0.id, title: $0.title) }
        case "Note": return notes.filter { $0.spaceRaw == space.rawValue }.map { Source(id: $0.id, title: $0.displayTitle) }
        default: return docs.filter { $0.spaceRaw == space.rawValue }.map { Source(id: $0.id, title: $0.title) }
        }
    }

    private var check: (verified: Bool, location: String) {
        guard let sourceID, !quote.trimmingCharacters(in: .whitespaces).isEmpty else { return (false, "") }
        switch kind {
        case "Meeting":
            guard let m = meetings.first(where: { $0.id == sourceID }) else { return (false, "") }
            let lines = m.transcript
            if let i = Grounding.locateLine(quote, in: lines.map { Grounding.normalize($0.text) }) { return (true, formatClock(lines[i].start)) }
            return (false, "")
        case "Note":
            guard let n = notes.first(where: { $0.id == sourceID }) else { return (false, "") }
            return (Grounding.contains(quote, in: n.body), "Note")
        default:
            guard let d = docs.first(where: { $0.id == sourceID }) else { return (false, "") }
            if let p = Grounding.locate(quote, in: d.pages.map(Grounding.normalize)) { return (true, "\(d.unitName) \(p)") }
            return (false, "")
        }
    }

    var body: some View {
        DialogFrame(title: "Add evidence", subtitle: "Paste a sentence exactly as it appears in the source.") {
            VStack(alignment: .leading, spacing: 16) {
                PillTabs(options: ["Document", "Meeting", "Note"], selection: $kind, title: { $0 })
                    .onChange(of: kind) { sourceID = nil }
                VStack(alignment: .leading, spacing: 6) {
                    FieldCaption(text: "Source")
                    Dropdown(selection: Binding(get: { sources.first { $0.id == sourceID } }, set: { sourceID = $0?.id }),
                             options: sources, noneTitle: "Choose a \(kind.lowercased())", title: { $0.title })
                }
                VStack(alignment: .leading, spacing: 6) {
                    FieldCaption(text: "Quote")
                    TextEditor(text: $quote).editorBox(minHeight: 90)
                }
                let c = check
                HStack(spacing: 8) {
                    if sourceID != nil && !quote.isEmpty {
                        VerifiedBadge(verified: c.verified)
                        Text(c.verified ? "Found at \(c.location)" : "Not found word for word. You can still add it; it will be marked unverified.")
                            .font(.sCaption).foregroundStyle(Theme.gray)
                    }
                    Spacer()
                    Button("Add evidence") {
                        guard let s = sources.first(where: { $0.id == sourceID }) else { return }
                        onAdd(EvidenceLink(kind: kind.lowercased(), sourceID: s.id, sourceTitle: s.title,
                                           quote: quote.trimmingCharacters(in: .whitespacesAndNewlines), location: c.location, verified: c.verified))
                    }
                    .buttonStyle(.shadowPrimary)
                    .disabled(sourceID == nil || quote.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 22)
        }
    }
}

struct FindEvidenceDialog: View {
    let query: String
    let space: Space
    var onAdd: (EvidenceLink) -> Void
    @Environment(\.modelContext) private var context
    @State private var hits: [Indexer.Hit] = []
    @State private var busy = true
    @State private var error: String?
    @State private var added: Set<UUID> = []
    @State private var indexer = Indexer.shared

    var body: some View {
        DialogFrame(title: "Find evidence", subtitle: "Passages from your material that match this decision. Add the ones that support it.") {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if busy {
                        HStack(spacing: 10) { Spinner(size: 14); Text(indexer.statusText).font(.sBodyS).foregroundStyle(Theme.gray) }
                    }
                    if let error { Text(error).font(.sBodyS).foregroundStyle(Theme.amber) }
                    if !busy && hits.isEmpty && error == nil {
                        Text("Nothing similar found in your \(space.title) space.").font(.sBodyS).foregroundStyle(Theme.gray)
                    }
                    ForEach(hits, id: \.chunk.id) { hit in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(hit.chunk.sourceTitle).font(.sBodySStrong).lineLimit(1)
                                Text("· \(hit.chunk.location)").font(.sCaption).foregroundStyle(Theme.muted)
                                Spacer()
                                if added.contains(hit.chunk.id) {
                                    Pill(text: "Added", color: Theme.accentText)
                                } else {
                                    Button("Add") {
                                        let excerpt = bestSentence(hit.chunk.text)
                                        onAdd(EvidenceLink(kind: hit.chunk.sourceKind, sourceID: hit.chunk.sourceID, sourceTitle: hit.chunk.sourceTitle,
                                                           quote: excerpt, location: hit.chunk.location, verified: true))
                                        added.insert(hit.chunk.id)
                                    }
                                    .buttonStyle(.shadowSecondarySmall)
                                }
                            }
                            Text(hit.chunk.text).font(.sBodyS).foregroundStyle(Theme.gray).lineLimit(6).textSelection(.enabled)
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 22)
            }
            .frame(height: 460)
        }
        .task {
            do {
                await Indexer.shared.refresh(context: context)
                hits = try await Indexer.shared.search(query, space: space, kinds: ["document", "meeting", "note"], limit: 8, context: context)
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    /// The sentence in the passage that shares the most words with the decision (copied exactly, so it verifies).
    private func bestSentence(_ text: String) -> String {
        let terms = Set(Grounding.normalize(query).split(separator: " ").map(String.init).filter { $0.count > 3 })
        var best = ""
        var bestScore = -1
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sub, _, _, _ in
            guard let s = sub?.trimmingCharacters(in: .whitespacesAndNewlines), s.count > 12 else { return }
            let words = Set(Grounding.normalize(s).split(separator: " ").map(String.init))
            let score = terms.intersection(words).count
            if score > bestScore { bestScore = score; best = s }
        }
        return best.isEmpty ? String(text.prefix(240)) : String(best.prefix(400))
    }
}
