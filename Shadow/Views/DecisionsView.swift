import SwiftUI
import SwiftData
import AppKit

struct DecisionsView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query(sort: \Decision.decidedAt, order: .reverse) private var all: [Decision]
    @State private var selectedID: UUID?
    @State private var search = ""
    @State private var statusFilter: DecisionStatus?
    @State private var projectFilter: String?

    private var spaceItems: [Decision] { all.filter { $0.spaceRaw == space.rawValue } }
    private var projects: [String] { Array(Set(spaceItems.map(\.project).filter { !$0.isEmpty })).sorted() }
    private var items: [Decision] {
        spaceItems.filter { d in
            if let statusFilter, d.status != statusFilter { return false }
            if let projectFilter, d.project != projectFilter { return false }
            if !search.isEmpty {
                return [d.title, d.context, d.outcome, d.rationale, d.decidedBy, d.project].joined(separator: " ").localizedCaseInsensitiveContains(search)
            }
            return true
        }
    }
    private var selected: Decision? { items.first { $0.id == selectedID } ?? items.first }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Decisions").font(.sTitleL)
                            Text("What was decided, why, and the proof.").font(.sCaption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button { newDecision() } label: { Label("New", systemImage: "plus") }.buttonStyle(.shadowPrimarySmall)
                    }
                    HStack(spacing: 8) {
                        StatTile(value: "\(spaceItems.count)", label: "Total")
                        StatTile(value: "\(spaceItems.filter { $0.status == .revisit }.count)", label: "To revisit", tint: Theme.orange)
                        StatTile(value: "\(spaceItems.filter { $0.evidence.isEmpty }.count)", label: "No evidence", tint: Theme.amber)
                    }
                    searchField($search, "Search decisions").frame(maxWidth: .infinity)
                    HStack(spacing: 8) {
                        FilterMenu(title: "Status", icon: "flag", options: DecisionStatus.allCases, selection: $statusFilter, label: { $0.title })
                        if !projects.isEmpty {
                            FilterMenu(title: "Project", icon: "folder", options: projects, selection: $projectFilter, label: { $0 })
                        }
                        Spacer()
                        Menu {
                            Button { export(items, title: "Decisions – \(space.title)") } label: { Label("All shown (\(items.count))", systemImage: "doc.richtext") }
                            if let p = projectFilter {
                                Button { export(items, title: "Decisions – \(p)") } label: { Label("Project \(p)", systemImage: "folder") }
                            }
                        } label: {
                            Label("Evidence pack", systemImage: "doc.richtext").font(.sBodyS).foregroundStyle(Theme.ink)
                                .padding(.horizontal, 10).frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
                        }
                    }
                }
                .padding(18)
                Hairline()
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { d in
                            DecisionCard(decision: d, selected: selected?.id == d.id)
                                .onTapGesture { selectedID = d.id }
                                .shadowContextMenu {
                                    Button { export([d], title: d.title) } label: { Label("Evidence pack (PDF)", systemImage: "doc.richtext") }
                                    Button(role: .destructive) { delete(d) } label: { Label("Delete", systemImage: "trash") }
                                }
                        }
                    }
                    .padding(12)
                }
            }
            .frame(width: 360)
            .background(Theme.bg)
            Rectangle().fill(Theme.line).frame(width: 1)
            Group {
                if let d = selected {
                    DecisionDetail(decision: d, onExport: { export([d], title: d.title) }, onDelete: { delete(d) })
                        .id(d.id)
                } else {
                    EmptyState(icon: "signpost.right.and.left", title: "No decisions yet",
                               message: "Log a decision, or save one from meeting notes. Attach quotes from documents and meetings as evidence; Shadow checks each one word for word.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navActions(.newDecision, perform: newDecision, seed: { search = $0 })
    }

    private func newDecision() {
        let d = Decision(title: "", space: space)
        d.project = projectFilter ?? ""
        context.insert(d)
        selectedID = d.id
        try? context.save()
    }

    private func delete(_ d: Decision) {
        overlay?.confirm("Delete “\(d.title.isEmpty ? "Untitled decision" : d.title)”?", message: "The decision and its evidence links are removed. Source documents stay.",
                         confirmTitle: "Delete", destructive: true) {
            Audit.log(context, kind: "decision", detail: "Deleted decision “\(d.title)”", space: d.space)
            context.delete(d)
            try? context.save()
        }
    }

    private func export(_ list: [Decision], title: String) {
        guard !list.isEmpty else { return }
        do {
            let url = try EvidencePack.decisions(list, title: title, context: context)
            Audit.log(context, kind: "export", detail: "Created evidence pack “\(title)”", space: space)
            NSWorkspace.shared.open(url)
        } catch {
            overlay?.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }
}

func decisionColor(_ s: DecisionStatus) -> Color {
    switch s {
    case .proposed: return Theme.blue
    case .decided: return Theme.accentText
    case .revisit: return Theme.orange
    case .reversed: return Theme.redText
    }
}

private struct DecisionCard: View {
    let decision: Decision
    var selected: Bool
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Pill(text: decision.status.title, color: decisionColor(decision.status))
                PriorityMarks(priority: decision.impact)
                Spacer()
                Text(decision.decidedAt.formatted(date: .abbreviated, time: .omitted)).font(.sCaption).foregroundStyle(Theme.muted)
            }
            Text(decision.title.isEmpty ? "Untitled decision" : decision.title).font(.sBodyStrong)
                .foregroundStyle(decision.title.isEmpty ? Theme.muted : Theme.ink).lineLimit(2)
            HStack(spacing: 8) {
                let ev = decision.evidence
                Label("\(ev.count) evidence", systemImage: ev.isEmpty ? "exclamationmark.circle" : "checkmark.seal")
                    .font(.sCaption).foregroundStyle(ev.isEmpty ? Theme.amber : Theme.gray)
                if !decision.decidedBy.isEmpty { Label(decision.decidedBy, systemImage: "person").font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1) }
                if !decision.project.isEmpty { ProjectChip(name: decision.project) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected ? Theme.soft2 : (hover ? Theme.soft : Theme.card)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(selected ? Theme.line2 : Theme.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

private struct DecisionDetail: View {
    @Bindable var decision: Decision
    var onExport: () -> Void
    var onDelete: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @State private var newAlternative = ""
    @State private var newTag = ""
    @State private var hasReview = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    TextField("What was decided?", text: $decision.title, axis: .vertical)
                        .textFieldStyle(.plain).font(.sDisplay).lineLimit(1...3)
                    Spacer()
                    Button { onExport() } label: { Label("Evidence pack", systemImage: "doc.richtext") }.buttonStyle(.shadowSecondarySmall)
                    Menu {
                        Button(role: .destructive) { onDelete() } label: { Label("Delete decision", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
                    }
                }

                Card {
                    VStack(alignment: .leading, spacing: 14) {
                        FieldRow(label: "Status", icon: "flag") {
                            ChoicePills(options: DecisionStatus.allCases, selection: $decision.status, title: { $0.title }, tint: decisionColor)
                        }
                        FieldRow(label: "Impact", icon: "chart.bar") {
                            ChoicePills(options: Priority.allCases, selection: $decision.impact, title: { $0.title }, tint: priorityColor)
                        }
                        FieldRow(label: "Decided on", icon: "calendar") {
                            DateField(date: Binding(get: { decision.decidedAt }, set: { decision.decidedAt = $0 ?? Date() }), allowsClear: false)
                        }
                        FieldRow(label: "Decided by", icon: "person") {
                            TextField("Who made the call", text: $decision.decidedBy).textFieldStyle(.shadow).frame(maxWidth: 280)
                        }
                        FieldRow(label: "Project", icon: "folder") {
                            TextField("Project", text: $decision.project).textFieldStyle(.shadow).frame(maxWidth: 280)
                        }
                        FieldRow(label: "Review on", icon: "arrow.clockwise") {
                            DateField(date: $decision.reviewDate, placeholder: "No review date")
                        }
                    }
                }

                Card("Context", subtitle: "The problem or question.") {
                    TextEditor(text: $decision.context).editorBox(minHeight: 80)
                }
                Card("The decision") {
                    TextEditor(text: $decision.outcome).editorBox(minHeight: 70)
                }
                Card("Why", subtitle: "The reasons, data or constraints behind it.") {
                    TextEditor(text: $decision.rationale).editorBox(minHeight: 80)
                }
                Card("Options considered") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(decision.alternatives.enumerated()), id: \.offset) { i, alt in
                            HStack {
                                Image(systemName: "circle.dotted").font(.system(size: 10)).foregroundStyle(Theme.muted)
                                Text(alt).font(.sBodyS)
                                Spacer()
                                Button { decision.alternatives.remove(at: i) } label: { Image(systemName: "xmark").font(.system(size: 9)) }
                                    .buttonStyle(.plain).foregroundStyle(Theme.muted)
                            }
                        }
                        TextField("Add an option that was not chosen…", text: $newAlternative).textFieldStyle(.shadow)
                            .onSubmit {
                                let t = newAlternative.trimmingCharacters(in: .whitespaces)
                                if !t.isEmpty { decision.alternatives.append(t) }
                                newAlternative = ""
                            }
                    }
                }

                Card("Evidence", subtitle: "Quotes from documents, meetings and notes. Each is checked word for word.", trailing: {
                    HStack(spacing: 6) {
                        Button { findEvidence() } label: { Label("Find", systemImage: "sparkle.magnifyingglass") }.buttonStyle(.shadowSecondarySmall)
                        Button { addEvidence() } label: { Label("Add", systemImage: "plus") }.buttonStyle(.shadowSecondarySmall)
                    }
                }) {
                    let ev = decision.evidence
                    if ev.isEmpty {
                        Text("No evidence yet. Add a quote or let Shadow find passages in your material.")
                            .font(.sBodyS).foregroundStyle(Theme.gray)
                    }
                    VStack(spacing: 10) {
                        ForEach(ev) { e in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: icon(e.kind)).font(.system(size: 11)).foregroundStyle(Theme.gray)
                                    Text(e.sourceTitle).font(.sBodySStrong).lineLimit(1)
                                    if !e.location.isEmpty { Text("· \(e.location)").font(.sCaption).foregroundStyle(Theme.muted) }
                                    Spacer()
                                    Button { remove(e) } label: { Image(systemName: "xmark").font(.system(size: 9)) }
                                        .buttonStyle(.plain).foregroundStyle(Theme.muted)
                                }
                                QuoteBlock(quote: e.quote, page: nil, verified: e.verified)
                            }
                        }
                    }
                }
                Text("Created \(decision.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(decision.origin == "meeting" ? "from a meeting" : "added by you")")
                    .font(.sCaption).foregroundStyle(Theme.muted)
            }
            .padding(28)
            .frame(maxWidth: 880, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: decision.title) { decision.updatedAt = Date() }
        .onChange(of: decision.outcome) { decision.updatedAt = Date() }
        .onChange(of: decision.rationale) { decision.updatedAt = Date() }
        .onChange(of: decision.statusRaw) {
            decision.updatedAt = Date()
            Audit.log(context, kind: "decision", detail: "“\(decision.title)” marked \(decision.status.title)", space: decision.space)
        }
    }

    private func icon(_ kind: String) -> String {
        switch kind {
        case "document": return "doc.text"
        case "meeting": return "waveform"
        case "note": return "note.text"
        default: return "quote.opening"
        }
    }

    private func remove(_ e: EvidenceLink) {
        decision.evidence = decision.evidence.filter { $0.id != e.id }
        decision.updatedAt = Date()
    }

    private func addEvidence() {
        let id = UUID()
        overlay?.present(id: id, width: 620) {
            AddEvidenceDialog(space: decision.space) { link in
                decision.evidence = decision.evidence + [link]
                decision.updatedAt = Date()
                Audit.log(context, kind: "decision", detail: "Added evidence to “\(decision.title)” from “\(link.sourceTitle)”", space: decision.space)
                try? context.save()
                overlay?.dismissModal(id)
            }
        }
    }

    private func findEvidence() {
        let query = [decision.title, decision.outcome].filter { !$0.isEmpty }.joined(separator: ". ")
        guard !query.isEmpty else { overlay?.showToast("Give the decision a title first", icon: "info.circle.fill"); return }
        let id = UUID()
        overlay?.present(id: id, width: 700) {
            FindEvidenceDialog(query: query, space: decision.space) { link in
                decision.evidence = decision.evidence + [link]
                decision.updatedAt = Date()
                try? context.save()
            }
        }
    }
}

// MARK: - Evidence dialogs

private struct AddEvidenceDialog: View {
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

private struct FindEvidenceDialog: View {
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
