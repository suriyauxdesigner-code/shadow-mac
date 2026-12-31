import SwiftUI
import SwiftData
import AppKit

/// The decision record (Figma "Decision – Implemented"): a story column on the left
/// and a properties rail on the right.
struct DecisionPage: View {
    @Bindable var decision: Decision
    let all: [Decision]
    var onBack: () -> Void
    var onOpen: (UUID) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @Query(sort: \StoredDocument.importedAt, order: .reverse) private var docs: [StoredDocument]

    private var meeting: Meeting? { decision.meetingID.flatMap { id in meetings.first { $0.id == id } } }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumb
            ScrollView {
                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 14) {
                        banners
                        DecisionHero(decision: decision, all: all, meeting: meeting,
                                     onEdit: edit, onSupersede: supersede, onExport: export, onOpen: onOpen)
                        DecisionWhy(decision: decision)
                        DecisionEvidence(decision: decision, meeting: meeting, docs: docs, meetings: meetings,
                                         onAdd: addEvidence, onFind: findEvidence)
                        DecisionStory(decision: decision, all: all, onOpen: onOpen)
                        DecisionAssumptions(decision: decision)
                        DecisionActivity(decision: decision)
                    }
                    .frame(maxWidth: .infinity)
                    VStack(spacing: 14) {
                        DecisionProperties(decision: decision, all: all)
                        DecisionReviewCard(decision: decision)
                        DecisionConnections(decision: decision, all: all, onOpen: onOpen)
                        DecisionPeople(decision: decision)
                    }
                    .frame(width: 320)
                }
                .padding(24)
                .frame(maxWidth: 1240)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var breadcrumb: some View {
        HStack(spacing: 6) {
            Button(action: onBack) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                    Text("Decisions")
                }
                .font(.sBodyS).foregroundStyle(Theme.gray)
            }
            .buttonStyle(.plain)
            if !decision.topic.isEmpty {
                Text("/").foregroundStyle(Theme.muted)
                Text(decision.topic).font(.sBodyS).foregroundStyle(Theme.gray).lineLimit(1)
            }
            Text("/").foregroundStyle(Theme.muted)
            Text(decision.displayID).font(.sBodySStrong)
            Spacer()
        }
        .padding(.horizontal, 28).frame(height: 40)
        .overlay(alignment: .bottom) { Hairline() }
    }

    @ViewBuilder private var banners: some View {
        if decision.needsCheck {
            Banner(icon: "sparkles", tint: Theme.accentText, soft: Theme.accentSoft,
                   title: "Captured by Shadow\(decision.capturedFrom.isEmpty ? "" : " from \(decision.capturedFrom)")",
                   message: "Check that it reads right. Edit anything, or undo the capture if it isn’t really a decision.") {
                Button("Looks right") {
                    decision.needsCheck = false
                    decision.log(DecisionChange(kind: "review", text: "Checked the captured decision"))
                    try? context.save()
                }
                .buttonStyle(.shadowPrimarySmall)
                Button("Undo capture") { undoCapture() }.buttonStyle(.shadowSecondarySmall)
            }
        }
        if let cid = decision.conflictID, let other = all.first(where: { $0.id == cid }) {
            Banner(icon: "bolt.fill", tint: Theme.amber, soft: Theme.amberSoft,
                   title: "Possible conflict with \(other.displayID)",
                   message: decision.conflictNote.isEmpty ? "“\(other.displayTitle)” may say the opposite." : decision.conflictNote) {
                Button("Open \(other.displayID)") { onOpen(other.id) }.buttonStyle(.shadowSecondarySmall)
                Button("This replaces it") {
                    other.log(DecisionChange(kind: "status", field: "Status", oldValue: other.status.title, newValue: "Superseded"))
                    other.status = .superseded
                    decision.replacesID = other.id
                    decision.conflictID = nil
                    decision.log(DecisionChange(kind: "change", field: "Replaces", newValue: other.displayID))
                    try? context.save()
                }
                .buttonStyle(.shadowSecondarySmall)
                Button("Not a conflict") {
                    decision.conflictID = nil
                    decision.conflictNote = ""
                    decision.log(DecisionChange(kind: "review", text: "Marked “not a conflict” with \(other.displayID)"))
                    try? context.save()
                }
                .buttonStyle(.shadowGhostSmall)
            }
        }
        if let next = decision.replacedBy(in: all) {
            Banner(icon: "arrow.uturn.right", tint: Theme.gray, soft: Theme.soft,
                   title: "Replaced by \(next.displayID)", message: next.displayTitle) {
                Button("Open \(next.displayID)") { onOpen(next.id) }.buttonStyle(.shadowSecondarySmall)
            }
        }
    }

    // MARK: Actions

    private func edit() {
        let id = UUID()
        overlay?.present(id: id, width: 720) {
            DecisionEditor(decision: decision, isNew: false, onDone: { overlay?.dismissModal(id) })
        }
    }

    private func supersede() {
        let id = UUID()
        overlay?.present(id: id, width: 640) {
            SupersedeDialog(old: decision) { newID in
                overlay?.dismissModal(id)
                onOpen(newID)
            }
        }
    }

    private func export() {
        do {
            let url = try EvidencePack.decisions([decision], title: decision.displayTitle, context: context)
            NSWorkspace.shared.open(url)
        } catch {
            overlay?.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private func undoCapture() {
        overlay?.confirm("Undo this capture?", message: "The decision is removed. The meeting or document it came from stays.",
                         confirmTitle: "Undo capture", destructive: true) {
            context.delete(decision)
            try? context.save()
            onBack()
        }
    }

    private func addEvidence() {
        let id = UUID()
        overlay?.present(id: id, width: 620) {
            AddEvidenceDialog(space: decision.space) { link in
                decision.evidence = decision.evidence + [link]
                decision.log(DecisionChange(kind: "change", field: "Evidence", newValue: "“\(link.quote.prefix(60))” from \(link.sourceTitle)"))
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
                decision.log(DecisionChange(kind: "change", field: "Evidence", newValue: "“\(link.quote.prefix(60))” from \(link.sourceTitle)"))
                try? context.save()
            }
        }
    }
}

struct Banner<Actions: View>: View {
    var icon: String
    var tint: Color
    var soft: Color
    var title: String
    var message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(tint)
                .frame(width: 28, height: 28).background(Circle().fill(Theme.card))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sBodySStrong).foregroundStyle(Theme.ink)
                Text(message).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2)
            }
            Spacer(minLength: 10)
            actions
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(soft))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(tint.opacity(0.25), lineWidth: 1))
    }
}

// MARK: - Hero

private struct DecisionHero: View {
    @Bindable var decision: Decision
    let all: [Decision]
    let meeting: Meeting?
    var onEdit: () -> Void
    var onSupersede: () -> Void
    var onExport: () -> Void
    var onOpen: (UUID) -> Void

    var body: some View {
        Panel(padding: 22) {
            HStack(spacing: 8) {
                MonoID(text: decision.displayID)
                if !decision.topic.isEmpty { LabelChip(text: decision.topic) }
                Spacer()
                Button(action: onEdit) { Label("Edit", systemImage: "pencil") }.buttonStyle(.shadowSecondarySmall)
                Button(action: onSupersede) { Label("Supersede", systemImage: "arrow.uturn.right") }.buttonStyle(.shadowSecondarySmall)
                Button(action: onExport) { Label("Evidence pack", systemImage: "doc.richtext") }.buttonStyle(.shadowSecondarySmall)
            }
            Text(decision.displayTitle)
                .font(.sDisplay).foregroundStyle(decision.title.isEmpty ? Theme.muted : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            if !decision.outcome.isEmpty {
                Text(decision.outcome).font(.sBody).foregroundStyle(Theme.gray)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            if !decision.capturedFrom.isEmpty || decision.origin == "meeting" {
                Label("Captured from \(decision.capturedFrom.isEmpty ? "a meeting" : decision.capturedFrom)", systemImage: "waveform")
                    .font(.sCaption).foregroundStyle(Theme.gray)
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(Capsule().stroke(Theme.line, lineWidth: 1))
                    .padding(.top, 12)
            }
            let chain = decision.chain(in: all)
            if chain.count > 1, let index = chain.firstIndex(where: { $0.id == decision.id }) {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    Text(stepText(index: index, chain: chain)).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1)
                    Spacer()
                    Text("How we got here ↓").font(.sCaptionStrong).foregroundStyle(Theme.ink)
                }
                .padding(.horizontal, 12).frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.soft))
                .padding(.top, 14)
            }
        }
    }

    private func stepText(index: Int, chain: [Decision]) -> String {
        var t = "Step \(index + 1) of \(chain.count)"
        if !decision.topic.isEmpty { t += " on \(decision.topic.lowercased())" }
        if index > 0 {
            let prev = chain[index - 1]
            t += " · previously \(prev.displayID), \(prev.decidedAt.formatted(.dateTime.day().month(.abbreviated)))"
        }
        return t
    }
}

// MARK: - Why

private struct DecisionWhy: View {
    @Bindable var decision: Decision

    var body: some View {
        Panel(padding: 22) {
            Text("Why").font(.sBodyS).foregroundStyle(Theme.gray)
            if decision.rationale.isEmpty {
                Text("No reason recorded yet. Use Edit to add why this was decided.").font(.sBodyS).foregroundStyle(Theme.muted).padding(.top, 8)
            } else {
                Text(decision.rationale).font(.sTitleM).foregroundStyle(Theme.ink).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            if !decision.context.isEmpty {
                SmallCaps(text: "Background").padding(.top, 18)
                Text(decision.context).font(.sBodyS).foregroundStyle(Theme.gray).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
            if !decision.beforeThis.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Text("BEFORE THIS").font(.sMicro).foregroundStyle(Theme.orange)
                    Text(decision.beforeThis).font(.sCaption).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.amberSoft))
                .padding(.top, 14)
            }
            let options = decision.rejected
            HStack(spacing: 6) {
                SmallCaps(text: "Alternatives")
                Text("· \(options.count + 1) considered").font(.sCaption).foregroundStyle(Theme.muted)
            }
            .padding(.top, 18)
            VStack(spacing: 8) {
                AlternativeRow(letter: "A", title: decision.displayTitle, note: decision.outcome, chosen: true)
                ForEach(Array(options.enumerated()), id: \.element.id) { i, alt in
                    AlternativeRow(letter: String(UnicodeScalar(UInt8(66 + min(i, 23)))), title: alt.title, note: alt.note, chosen: false)
                }
            }
            .padding(.top, 8)
        }
    }
}

private struct AlternativeRow: View {
    var letter: String
    var title: String
    var note: String
    var chosen: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(letter).font(.sCaptionStrong).foregroundStyle(chosen ? .white : Theme.gray)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(chosen ? Theme.accent : Theme.soft2))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sBodySStrong).foregroundStyle(Theme.ink).lineLimit(2)
                if !note.isEmpty { Text(note).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2) }
            }
            Spacer()
            Text(chosen ? "Chosen" : "Rejected").font(.sCaption).foregroundStyle(chosen ? Theme.accentText : Theme.muted)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(chosen ? Theme.accentSoft : Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(chosen ? Theme.accent.opacity(0.35) : Theme.line, lineWidth: 1))
    }
}

// MARK: - Evidence ("In their words")

private struct DecisionEvidence: View {
    @Bindable var decision: Decision
    let meeting: Meeting?
    let docs: [StoredDocument]
    let meetings: [Meeting]
    var onAdd: () -> Void
    var onFind: () -> Void
    @State private var player = ClipPlayer.shared
    @State private var nav = AppNav.shared
    @State private var showFields = false

    var body: some View {
        let ev = decision.evidence
        let spoken = ev.filter { $0.kind == "meeting" }
        let written = ev.filter { $0.kind != "meeting" }
        Panel(padding: 22) {
            HStack {
                Text("Evidence").font(.sBodyS).foregroundStyle(Theme.gray)
                Text("what the sources record people saying").font(.sCaption).foregroundStyle(Theme.muted)
                Spacer()
                Button(action: onFind) { Label("Find", systemImage: "sparkle.magnifyingglass") }.buttonStyle(.shadowSecondarySmall)
                Button(action: onAdd) { Label("Add", systemImage: "plus") }.buttonStyle(.shadowSecondarySmall)
            }
            if let m = meeting { decidedIn(m).padding(.top, 14) }

            if ev.isEmpty {
                Text("No evidence yet. Add a quote, or let Shadow find passages in your meetings and documents. Each quote is checked word for word.")
                    .font(.sBodyS).foregroundStyle(Theme.gray).padding(.top, 12)
            }

            if !spoken.isEmpty {
                HStack {
                    Text("What was said").font(.sBodySStrong)
                    Spacer()
                    Text(spoken.allSatisfy(\.verified) ? "Transcript · verified" : "Transcript").font(.sMicro).foregroundStyle(Theme.gray)
                        .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(Theme.soft))
                }
                .padding(.top, 18)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(spoken) { e in spokenRow(e) }
                }
                .padding(.top, 10)
            }

            if !written.isEmpty {
                Text("From documents and notes").font(.sBodySStrong).padding(.top, 18)
                VStack(spacing: 10) {
                    ForEach(written) { e in writtenRow(e) }
                }
                .padding(.top, 10)
            }

            let sources = sourceList(ev)
            if !sources.isEmpty {
                Hairline().padding(.top, 16)
                SmallCaps(text: "Sources").padding(.top, 12)
                VStack(spacing: 6) {
                    ForEach(sources) { s in
                        HStack(spacing: 8) {
                            Image(systemName: s.kind == "meeting" ? "waveform" : "doc.text").font(.system(size: 11)).foregroundStyle(Theme.gray)
                            Text(s.title).font(.sBodySStrong).lineLimit(1)
                            Spacer()
                            Button("Open ↗") { open(kind: s.kind, id: s.id, time: nil) }.buttonStyle(.shadowGhostSmall)
                        }
                    }
                }
                .padding(.top, 6)
                let fielded = ev.filter { ($0.field ?? "").isEmpty == false }
                if !fielded.isEmpty {
                    Button { showFields.toggle() } label: {
                        Text("Where each field came from (\(fielded.count)) \(showFields ? "▴" : "▾")").font(.sCaptionStrong).foregroundStyle(Theme.accentText)
                    }
                    .buttonStyle(.plain).padding(.top, 8)
                    if showFields {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(fielded) { e in
                                HStack(alignment: .top, spacing: 8) {
                                    Text((e.field ?? "").capitalized).font(.sCaptionStrong).frame(width: 90, alignment: .leading)
                                    Text("“\(e.quote)” — \(e.sourceTitle)\(e.location.isEmpty ? "" : ", \(e.location)")").font(.sCaption).foregroundStyle(Theme.gray)
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                }
            }
        }
    }

    private func decidedIn(_ m: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Text("Me").font(.sCaptionStrong).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 8).fill(Theme.inv))
                VStack(alignment: .leading, spacing: 2) {
                    SmallCaps(text: "Decided in")
                    Text(m.title).font(.sBodyStrong)
                    Text("\(m.startedAt.formatted(.dateTime.day().month(.abbreviated))) · \(m.appName.isEmpty ? "Meeting" : m.appName) · \(formatDuration(m.duration))")
                        .font(.sCaption).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button("Recording ↗") { nav.openMeeting(m.id) }.buttonStyle(.shadowGhostSmall)
            }
            if let s = m.notes?.summary, !s.isEmpty {
                Text(s).font(.sBodyS).foregroundStyle(Theme.gray).lineLimit(3)
            }
            let people = m.attendees.isEmpty ? m.speakers : m.attendees
            if !people.isEmpty {
                HStack(spacing: -5) {
                    ForEach(people.prefix(6), id: \.self) { PersonAvatar(name: $0, size: 20).overlay(Circle().stroke(Theme.soft, lineWidth: 2)) }
                    Text("  \(people.count) people involved").font(.sCaption).foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.soft))
    }

    private func spokenRow(_ e: EvidenceLink) -> some View {
        let m = e.sourceID.flatMap { id in meetings.first { $0.id == id } }
        let speaker = e.speaker ?? "Speaker"
        let key = e.id.uuidString
        return HStack(alignment: .top, spacing: 10) {
            PersonAvatar(name: speaker, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(speaker).font(.sBodySStrong)
                    if let t = e.time {
                        Button {
                            if let m { player.toggle(key: key, meeting: m, at: t) }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: player.playingKey == key ? "stop.fill" : "play.fill").font(.system(size: 7))
                                Text(formatClock(t)).font(.sMono)
                            }
                            .foregroundStyle(Theme.gray).padding(.horizontal, 6).frame(height: 18)
                            .background(Capsule().fill(Theme.soft))
                        }
                        .buttonStyle(.plain)
                        .help("Play this moment")
                    }
                    VerifiedBadge(verified: e.verified)
                    Spacer()
                    if let m {
                        Button { nav.openMeeting(m.id, at: e.time) } label: { Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) }
                            .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Open in the meeting")
                    }
                }
                Text(e.quote).font(.sBody).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }

    private func writtenRow(_ e: EvidenceLink) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: e.kind == "note" ? "note.text" : "doc.text").font(.system(size: 11)).foregroundStyle(Theme.gray)
                Text(e.sourceTitle).font(.sBodySStrong).lineLimit(1)
                if !e.location.isEmpty { Text("· \(e.location)").font(.sCaption).foregroundStyle(Theme.muted) }
                Spacer()
                Button {
                    decision.evidence = decision.evidence.filter { $0.id != e.id }
                    decision.log(DecisionChange(kind: "change", field: "Evidence", oldValue: "“\(e.quote.prefix(60))”", newValue: "removed"))
                } label: { Image(systemName: "xmark").font(.system(size: 9)) }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted)
            }
            QuoteBlock(quote: e.quote, page: nil, verified: e.verified)
        }
    }

    private func sourceList(_ ev: [EvidenceLink]) -> [SourceRef] {
        var out: [SourceRef] = []
        for e in ev {
            guard let id = e.sourceID, !out.contains(where: { $0.id == id }) else { continue }
            out.append(SourceRef(id: id, title: e.sourceTitle, kind: e.kind))
        }
        return out
    }

    private func open(kind: String, id: UUID, time: Double?) {
        switch kind {
        case "meeting": nav.openMeeting(id, at: time)
        case "note": nav.go(.notes)
        default:
            if let d = docs.first(where: { $0.id == id }) { nav.go(.library, search: d.title) } else { nav.go(.library) }
        }
    }
}

// MARK: - How we got here

private struct DecisionStory: View {
    let decision: Decision
    let all: [Decision]
    var onOpen: (UUID) -> Void

    var body: some View {
        let chain = decision.chain(in: all)
        let chainIDs = Set(chain.map(\.id))
        let sameTopic = decision.topic.isEmpty ? [] : all.filter { $0.topic == decision.topic && !chainIDs.contains($0.id) }.sorted { $0.decidedAt < $1.decidedAt }
        if chain.count > 1 || !sameTopic.isEmpty {
            Panel(padding: 22) {
                Text("How we got here").font(.sTitleM)
                if !decision.topic.isEmpty {
                    HStack(spacing: 8) {
                        LabelChip(text: decision.topic)
                        Text("\(chain.count) linked decision\(chain.count == 1 ? "" : "s")\(spanText(chain))").font(.sCaption).foregroundStyle(Theme.muted)
                    }
                    .padding(.top, 8)
                }
                if chain.count > 1 {
                    VStack(spacing: 0) {
                        ForEach(Array(chain.enumerated()), id: \.element.id) { i, d in
                            step(d, isLast: i == chain.count - 1)
                        }
                    }
                    .padding(.top, 14)
                }
                if !sameTopic.isEmpty {
                    SmallCaps(text: "Also on this topic").padding(.top, 14)
                    VStack(spacing: 4) {
                        ForEach(sameTopic) { d in
                            Button { onOpen(d.id) } label: {
                                HStack(spacing: 10) {
                                    Text(d.decidedAt.formatted(.dateTime.day().month(.abbreviated))).font(.sCaption).foregroundStyle(Theme.muted).frame(width: 52, alignment: .leading)
                                    DecisionStatusIcon(status: d.status, size: 11)
                                    MonoID(text: d.displayID)
                                    Text(d.displayTitle).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(1)
                                    Spacer()
                                }
                                .frame(height: 28).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 6)
                }
            }
        }
    }

    private func spanText(_ chain: [Decision]) -> String {
        guard let f = chain.first?.decidedAt, let l = chain.last?.decidedAt, chain.count > 1 else { return "" }
        let days = Int(l.timeIntervalSince(f) / 86400)
        return " over \(days) days"
    }

    private func step(_ d: Decision, isLast: Bool) -> some View {
        let current = d.id == decision.id
        return HStack(alignment: .top, spacing: 12) {
            Text(d.decidedAt.formatted(.dateTime.day().month(.abbreviated))).font(.sCaption).foregroundStyle(Theme.muted)
                .frame(width: 52, alignment: .trailing).padding(.top, 2)
            VStack(spacing: 0) {
                Circle().fill(current ? Theme.accent : Theme.card).frame(width: 10, height: 10)
                    .overlay(Circle().stroke(current ? Theme.accent : Theme.line2, lineWidth: 1.5)).padding(.top, 4)
                if !isLast { Rectangle().fill(Theme.line).frame(width: 1.5).frame(maxHeight: .infinity) }
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    MonoID(text: d.displayID)
                    Text(d.displayTitle).font(.sBodySStrong).foregroundStyle(Theme.ink).lineLimit(2)
                    Spacer()
                    if current {
                        Text("You’re here").font(.sMicro).foregroundStyle(Theme.accentText).padding(.horizontal, 7).frame(height: 18)
                            .background(Capsule().fill(Theme.card))
                    }
                }
                HStack(spacing: 6) {
                    DecisionStatusIcon(status: d.status, size: 10)
                    Text(d.status.title).font(.sCaption).foregroundStyle(Theme.muted)
                    if !d.outcome.isEmpty { Text(d.outcome).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1) }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(current ? Theme.accentSoft : .clear))
            .contentShape(Rectangle())
            .onTapGesture { if !current { onOpen(d.id) } }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Assumptions & outcome

private struct DecisionAssumptions: View {
    @Bindable var decision: Decision
    @State private var newText = ""

    var body: some View {
        Panel(padding: 22) {
            HStack {
                Text("Assumptions & outcome").font(.sBodyS).foregroundStyle(Theme.gray)
                Spacer()
                Menu {
                    ForEach(["Held up", "Mixed", "Didn’t hold", "Too early"], id: \.self) { o in
                        Button(o) {
                            decision.recordEdit("Outcome", from: decision.outcomeRaw, to: o)
                            decision.outcomeRaw = o
                        }
                    }
                } label: {
                    Text(decision.outcomeRaw.isEmpty ? "Set outcome" : decision.outcomeRaw).font(.sCaptionStrong)
                        .foregroundStyle(outcomeColor).padding(.horizontal, 8).frame(height: 22)
                        .background(Capsule().fill(outcomeColor.opacity(0.12)))
                }
            }
            let list = decision.assumptions
            if list.isEmpty {
                Text("What has to stay true for this to be right? Add it so Shadow can flag the decision when it changes.")
                    .font(.sCaption).foregroundStyle(Theme.muted).padding(.top, 10)
            }
            VStack(spacing: 6) {
                ForEach(list) { a in assumptionRow(a) }
            }
            .padding(.top, 10)
            TextField("Add an assumption and press Return", text: $newText).textFieldStyle(.shadow).padding(.top, 8)
                .onSubmit {
                    let t = newText.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty else { return }
                    decision.assumptions = decision.assumptions + [Assumption(text: t)]
                    decision.log(DecisionChange(kind: "change", field: "Assumption", newValue: t))
                    newText = ""
                }
            HStack(spacing: 10) {
                outcomeBox("Expected", text: $decision.expected, placeholder: "What should happen")
                outcomeBox("Actual", text: $decision.actual, placeholder: "Not measured yet")
            }
            .padding(.top, 12)
        }
    }

    private var outcomeColor: Color {
        switch decision.outcomeRaw {
        case "Held up": return Theme.accentText
        case "Mixed": return Theme.amber
        case "Didn’t hold": return Theme.redText
        default: return Theme.gray
        }
    }

    private func assumptionRow(_ a: Assumption) -> some View {
        HStack(spacing: 10) {
            Button {
                var list = decision.assumptions
                guard let i = list.firstIndex(where: { $0.id == a.id }) else { return }
                let next = ["holding": "changed", "changed": "unknown", "unknown": "holding"][a.status] ?? "holding"
                list[i].status = next
                decision.assumptions = list
                decision.log(DecisionChange(kind: "change", field: "Assumption", oldValue: "\(a.text) · \(a.status)", newValue: next))
            } label: {
                Text(label(a.status)).font(.sMicro).foregroundStyle(color(a.status))
                    .padding(.horizontal, 7).frame(height: 18).background(Capsule().fill(color(a.status).opacity(0.12)))
            }
            .buttonStyle(.plain).help("Click to change")
            Text(a.text).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(2)
            if !a.source.isEmpty { Text("· \(a.source)").font(.sCaption).foregroundStyle(Theme.muted).lineLimit(1) }
            Spacer()
            Button {
                decision.assumptions = decision.assumptions.filter { $0.id != a.id }
            } label: { Image(systemName: "xmark").font(.system(size: 9)) }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
        }
    }

    private func label(_ s: String) -> String { ["holding": "Still true", "changed": "Changed", "unknown": "Unknown"][s] ?? s }
    private func color(_ s: String) -> Color { s == "changed" ? Theme.orange : (s == "unknown" ? Theme.gray : Theme.accentText) }

    private func outcomeBox(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.sCaption).foregroundStyle(Theme.muted)
            TextField(placeholder, text: text, axis: .vertical).textFieldStyle(.plain).font(.sBodyS).lineLimit(1...3)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
    }
}

// MARK: - Activity

private struct DecisionActivity: View {
    @Bindable var decision: Decision
    @State private var filter = "All"
    @State private var comment = ""

    var body: some View {
        let history = decision.history.sorted { $0.at > $1.at }
        let shown = history.filter { e in
            switch filter {
            case "Comments": return e.kind == "comment"
            case "Changes": return e.kind == "change" || e.kind == "status"
            default: return true
            }
        }
        Panel(padding: 22) {
            HStack {
                Text("Activity").font(.sBodyS).foregroundStyle(Theme.gray)
                Spacer()
                PillTabs(options: ["All", "Comments", "Changes"], selection: $filter, title: { $0 })
            }
            if shown.isEmpty {
                Text("Nothing here yet.").font(.sCaption).foregroundStyle(Theme.muted).padding(.top, 12)
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(shown) { e in entry(e) }
            }
            .padding(.top, 12)
            HStack(spacing: 8) {
                TextField("Leave a comment", text: $comment).textFieldStyle(.shadow)
                    .onSubmit(post)
                Button("Comment", action: post).buttonStyle(.shadowPrimarySmall)
                    .disabled(comment.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.top, 14)
        }
    }

    private func post() {
        let t = comment.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        decision.log(DecisionChange(kind: "comment", text: t))
        comment = ""
    }

    @ViewBuilder private func entry(_ e: DecisionChange) -> some View {
        if e.kind == "comment" {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    PersonAvatar(name: e.who, size: 20)
                    Text(e.who).font(.sBodySStrong)
                    Text(e.at.formatted(.dateTime.day().month(.abbreviated))).font(.sCaption).foregroundStyle(Theme.muted)
                }
                Text(e.text).font(.sBodyS).padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                Circle().fill(e.kind == "capture" ? Theme.accent : Theme.line2).frame(width: 7, height: 7).padding(.top, 6)
                Text(e.who).font(.sBodySStrong)
                Text(describe(e)).font(.sBodyS).foregroundStyle(Theme.gray).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if e.kind == "change" || e.kind == "status", canUndo(e) {
                    Button("Undo") { undo(e) }.buttonStyle(.shadowGhostSmall)
                }
                Text(e.at.formatted(.dateTime.day().month(.abbreviated))).font(.sCaption).foregroundStyle(Theme.muted)
            }
        }
    }

    private func describe(_ e: DecisionChange) -> String {
        if !e.text.isEmpty { return e.text }
        if e.oldValue.isEmpty { return "set \(e.field.lowercased()) to “\(e.newValue)”" }
        return "changed \(e.field.lowercased()) from “\(e.oldValue)” to “\(e.newValue)”"
    }

    private func canUndo(_ e: DecisionChange) -> Bool {
        ["Title", "Statement", "Why", "Background", "Status", "Owner", "Project", "Topic", "Outcome"].contains(e.field)
    }

    private func undo(_ e: DecisionChange) {
        switch e.field {
        case "Title": decision.title = e.oldValue
        case "Statement": decision.outcome = e.oldValue
        case "Why": decision.rationale = e.oldValue
        case "Background": decision.context = e.oldValue
        case "Owner": decision.decidedBy = e.oldValue
        case "Project": decision.project = e.oldValue
        case "Topic": decision.topic = e.oldValue
        case "Outcome": decision.outcomeRaw = e.oldValue
        case "Status":
            if let s = DecisionStatus.allCases.first(where: { $0.title == e.oldValue }) { decision.status = s }
        default: return
        }
        decision.log(DecisionChange(kind: "change", field: e.field, oldValue: e.newValue, newValue: e.oldValue, text: "undid a change to \(e.field.lowercased())"))
    }
}

// MARK: - Right rail

private struct DecisionProperties: View {
    @Bindable var decision: Decision
    let all: [Decision]

    var body: some View {
        Panel(padding: 18) {
            Text("Properties").font(.sBodyS).foregroundStyle(Theme.gray).padding(.bottom, 8)
            PropertyRow(label: "Status") {
                Menu {
                    ForEach(DecisionStatus.allCases) { s in
                        Button { setStatus(s) } label: { Label(s.title, systemImage: s.icon) }
                    }
                } label: { StatusLabel(status: decision.status) }
            }
            PropertyRow(label: "Impact") {
                Menu {
                    ForEach(Priority.allCases) { p in
                        Button(p.title) {
                            decision.recordEdit("Impact", from: decision.impact.title, to: p.title)
                            decision.impact = p
                        }
                    }
                } label: {
                    HStack(spacing: 6) { ImpactBars(impact: decision.impact); Text(decision.impact.title).font(.sBodyS) }
                }
            }
            PropertyRow(label: "Owner") {
                if decision.decidedBy.isEmpty {
                    Text("Not set").font(.sBodyS).foregroundStyle(Theme.muted)
                } else {
                    HStack(spacing: 6) { PersonAvatar(name: decision.decidedBy, size: 18); Text(decision.decidedBy).font(.sBodyS).lineLimit(1) }
                }
            }
            PropertyRow(label: "Review") {
                DateField(date: Binding(get: { decision.reviewDate }, set: {
                    decision.recordEdit("Review", from: decision.reviewDate?.formatted(date: .abbreviated, time: .omitted) ?? "", to: $0?.formatted(date: .abbreviated, time: .omitted) ?? "")
                    decision.reviewDate = $0
                }), placeholder: "Not set")
            }
            PropertyRow(label: "Reversibility") {
                Menu {
                    Button("Two-way door") { decision.reversibility = "two-way" }
                    Button("One-way door") { decision.reversibility = "one-way" }
                } label: {
                    Label(decision.reversibility == "one-way" ? "One-way" : "Two-way", systemImage: decision.reversibility == "one-way" ? "arrow.right" : "arrow.left.arrow.right")
                        .font(.sBodyS)
                }
            }
            PropertyRow(label: "Confidence") {
                Menu {
                    ForEach(["high", "medium", "low"], id: \.self) { c in Button(c.capitalized) { decision.confidence = c } }
                } label: { Text(decision.confidence.capitalized).font(.sBodyS) }
            }
            PropertyRow(label: "Type") { if decision.kind.isEmpty { Text("—").foregroundStyle(Theme.muted) } else { LabelChip(text: decision.kind) } }
            PropertyRow(label: "Project") { if decision.project.isEmpty { Text("—").foregroundStyle(Theme.muted) } else { LabelChip(text: decision.project) } }
            PropertyRow(label: "Labels") {
                if decision.labels.isEmpty { Text("—").foregroundStyle(Theme.muted) } else {
                    FlowLayout(spacing: 4) { ForEach(decision.labels, id: \.self) { LabelChip(text: $0) } }
                }
            }
            PropertyRow(label: "Decided") {
                Text(decision.decidedAt.formatted(.dateTime.day().month(.abbreviated).year())).font(.sBodyS)
            }
        }
    }

    private func setStatus(_ s: DecisionStatus) {
        guard s != decision.status else { return }
        decision.log(DecisionChange(kind: "status", field: "Status", oldValue: decision.status.title, newValue: s.title))
        decision.status = s
    }
}

private struct DecisionReviewCard: View {
    @Bindable var decision: Decision

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review").font(.sBodyS).foregroundStyle(Color.white.opacity(0.6))
            if let r = decision.reviewDate {
                HStack(spacing: 12) {
                    VStack(spacing: 0) {
                        Text(r.formatted(.dateTime.day())).font(.sTitleL).foregroundStyle(.white)
                        Text(r.formatted(.dateTime.month(.abbreviated)).uppercased()).font(.sMicro).foregroundStyle(Color.white.opacity(0.6))
                    }
                    .frame(width: 46, height: 46)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dueText(r)).font(.sBodyStrong).foregroundStyle(.white)
                        Text("Shadow reminds you in the Inbox").font(.sCaption).foregroundStyle(Color.white.opacity(0.6))
                    }
                }
                HStack(spacing: 6) {
                    Button("Still holds") {
                        decision.log(DecisionChange(kind: "review", text: "Reviewed: still holds"))
                        decision.reviewDate = Calendar.current.date(byAdding: .month, value: 3, to: Date())
                        decision.snoozedUntil = nil
                        if decision.outcomeRaw.isEmpty { decision.outcomeRaw = "Held up" }
                    }
                    .buttonStyle(ReviewButtonStyle(primary: true))
                    Button("Revisit") {
                        decision.log(DecisionChange(kind: "status", field: "Status", oldValue: decision.status.title, newValue: DecisionStatus.revisit.title))
                        decision.status = .revisit
                    }
                    .buttonStyle(ReviewButtonStyle(primary: false))
                    Button("Snooze 1 week") {
                        decision.snoozedUntil = Calendar.current.date(byAdding: .day, value: 7, to: Date())
                        decision.reviewDate = max(r, decision.snoozedUntil ?? r)
                        decision.log(DecisionChange(kind: "review", text: "Snoozed the review for a week"))
                    }
                    .buttonStyle(ReviewButtonStyle(primary: false))
                }
            } else {
                Text("No review date. Pick when to check this still holds.").font(.sCaption).foregroundStyle(Color.white.opacity(0.7))
                HStack(spacing: 6) {
                    ForEach([1, 3, 6], id: \.self) { m in
                        Button("In \(m) month\(m == 1 ? "" : "s")") {
                            decision.reviewDate = Calendar.current.date(byAdding: .month, value: m, to: Date())
                            decision.log(DecisionChange(kind: "change", field: "Review", newValue: "in \(m) months"))
                        }
                        .buttonStyle(ReviewButtonStyle(primary: m == 3))
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(light: 0x111827, dark: 0x0B0F16)))
    }

    private func dueText(_ r: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: r)).day ?? 0
        if days < 0 { return "Overdue by \(-days) day\(days == -1 ? "" : "s")" }
        if days == 0 { return "Due today" }
        if days < 14 { return "Due in \(days) day\(days == 1 ? "" : "s")" }
        return "Due in \(days / 7) weeks"
    }
}

private struct ReviewButtonStyle: ButtonStyle {
    var primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.sCaptionStrong)
            .foregroundStyle(primary ? Color.white : Color.white.opacity(0.9))
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8).fill(primary ? Theme.accent : Color.white.opacity(configuration.isPressed ? 0.2 : 0.1)))
    }
}

private struct DecisionConnections: View {
    @Bindable var decision: Decision
    let all: [Decision]
    var onOpen: (UUID) -> Void

    var body: some View {
        let replaces = decision.replacesID.flatMap { id in all.first { $0.id == id } }
        let replacedBy = decision.replacedBy(in: all)
        let related = decision.relatedIDs.compactMap { id in all.first { $0.id == id } }
        let depends = decision.dependsOnIDs.compactMap { id in all.first { $0.id == id } }
        Panel(padding: 18) {
            HStack {
                Text("Connected decisions").font(.sBodyS).foregroundStyle(Theme.gray)
                Spacer()
                Menu {
                    ForEach(all.filter { $0.id != decision.id }.prefix(40)) { d in
                        Button("\(d.displayID) · \(d.displayTitle)") {
                            if !decision.relatedIDs.contains(d.id) { decision.relatedIDs.append(d.id) }
                            decision.log(DecisionChange(kind: "change", field: "Related", newValue: d.displayID))
                        }
                    }
                } label: { Label("Link", systemImage: "plus").font(.sCaptionStrong).foregroundStyle(Theme.accentText) }
            }
            .padding(.bottom, 8)
            if replaces == nil && replacedBy == nil && related.isEmpty && depends.isEmpty {
                Text("Not linked to other decisions yet.").font(.sCaption).foregroundStyle(Theme.muted)
            }
            if let r = replaces { link("Replaces", r) }
            if let r = replacedBy { link("Replaced by", r) }
            ForEach(depends) { link("Depends on", $0) }
            ForEach(related) { d in
                link("Related to", d)
                    .shadowContextMenu {
                        Button(role: .destructive) { decision.relatedIDs.removeAll { $0 == d.id } } label: { Label("Unlink", systemImage: "link") }
                    }
            }
        }
    }

    private func link(_ label: String, _ d: Decision) -> some View {
        Button { onOpen(d.id) } label: {
            HStack(spacing: 8) {
                Text(label).font(.sCaption).foregroundStyle(Theme.muted).frame(width: 76, alignment: .leading)
                DecisionStatusIcon(status: d.status, size: 10)
                Text("\(d.displayID) · \(d.displayTitle)").font(.sCaption).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct DecisionPeople: View {
    let decision: Decision

    var body: some View {
        let speakers = decision.evidence.compactMap(\.speaker)
        var people: [PersonRole] = []
        if !decision.decidedBy.isEmpty { people.append(PersonRole(name: decision.decidedBy, role: "Owner")) }
        for c in decision.contributors + speakers where !people.contains(where: { $0.name == c }) && !c.isEmpty {
            people.append(PersonRole(name: c, role: "Contributor"))
        }
        return Panel(padding: 18) {
            Text("People").font(.sBodyS).foregroundStyle(Theme.gray).padding(.bottom, 8)
            if people.isEmpty { Text("No one recorded.").font(.sCaption).foregroundStyle(Theme.muted) }
            ForEach(people) { p in
                HStack(spacing: 8) {
                    PersonAvatar(name: p.name, size: 22)
                    Text(p.name).font(.sBodyS)
                    Spacer()
                    Text(p.role).font(.sCaption).foregroundStyle(Theme.muted)
                }
                .frame(height: 30)
            }
        }
    }
}

struct SourceRef: Identifiable {
    var id: UUID
    var title: String
    var kind: String
}

struct PersonRole: Identifiable {
    var name: String
    var role: String
    var id: String { name }
}
