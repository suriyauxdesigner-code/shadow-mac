import SwiftUI
import SwiftData

/// Things that need you (Figma "Inbox"): captured decisions to check, reviews due,
/// assumptions that changed and possible conflicts.
struct InboxItem: Identifiable {
    enum Kind: String { case captured, review, overdue, assumption, conflict }
    var id: String
    var kind: Kind
    var title: String
    var detail: String
    var date: Date
    var decisions: [Decision]
}

@MainActor
enum Inbox {
    static func items(_ all: [Decision], space: Space) -> [InboxItem] {
        let list = all.filter { $0.spaceRaw == space.rawValue }
        var out: [InboxItem] = []
        let captured = list.filter(\.needsCheck)
        let sources = Array(Set(captured.map { $0.meetingID?.uuidString ?? $0.capturedFrom }))
        for key in sources {
            let group = captured.filter { ($0.meetingID?.uuidString ?? $0.capturedFrom) == key }.sorted { $0.number < $1.number }
            guard let first = group.first else { continue }
            out.append(InboxItem(id: "cap:\(key):\(group.count)", kind: .captured,
                                 title: "Captured \(group.count) decision\(group.count == 1 ? "" : "s")",
                                 detail: "From \(first.capturedFrom.isEmpty ? "a meeting" : first.capturedFrom). Check they read right.",
                                 date: first.createdAt, decisions: group))
        }
        for d in list where d.isReviewDue {
            let overdue = d.isReviewOverdue
            out.append(InboxItem(id: "rev:\(d.id):\(d.reviewDate?.timeIntervalSince1970 ?? 0)", kind: overdue ? .overdue : .review,
                                 title: overdue ? "Review overdue" : "Review due soon",
                                 detail: "\(d.displayTitle) · \(d.displayID)", date: d.reviewDate ?? Date(), decisions: [d]))
        }
        for d in list where d.status.isActive && d.hasChangedAssumption {
            let a = d.assumptions.first { $0.status == "changed" }
            out.append(InboxItem(id: "asm:\(d.id):\(a?.id.uuidString ?? "")", kind: .assumption, title: "Assumption changed",
                                 detail: "“\(a?.text ?? "")” · \(d.displayID) may need another look", date: d.updatedAt, decisions: [d]))
        }
        for d in list where d.conflictID != nil {
            out.append(InboxItem(id: "con:\(d.id):\(d.conflictID?.uuidString ?? "")", kind: .conflict, title: "Possible conflict",
                                 detail: "\(d.displayID) “\(d.displayTitle)”", date: d.createdAt, decisions: [d]))
        }
        return out.sorted { $0.date > $1.date }
    }

    static var read: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "inboxRead") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "inboxRead") }
    }
}

struct InboxView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \Decision.decidedAt, order: .reverse) private var all: [Decision]
    @State private var selectedID: String?
    @State private var filter = "All"
    @State private var read = Inbox.read
    @State private var nav = AppNav.shared

    private var items: [InboxItem] { Inbox.items(all, space: space) }
    private var shown: [InboxItem] {
        items.filter { i in
            switch filter {
            case "Unread": return !read.contains(i.id)
            case "Captures": return i.kind == .captured
            case "Reviews": return i.kind == .review || i.kind == .overdue
            case "Conflicts": return i.kind == .conflict
            case "Assumptions": return i.kind == .assumption
            default: return true
            }
        }
    }
    private var selected: InboxItem? { shown.first { $0.id == selectedID } ?? shown.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Inbox").font(.sDisplay)
                let unread = items.filter { !read.contains($0.id) }.count
                Text("\(unread) unread").font(.sCaption).foregroundStyle(Theme.muted)
                Spacer()
                Button { markAll() } label: { Label("Mark all read", systemImage: "checkmark") }.buttonStyle(.shadowSecondarySmall)
            }
            .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 16)
            if items.isEmpty {
                EmptyState(icon: "tray", title: "All caught up",
                           message: "Captured decisions, reviews that are due, changed assumptions and possible conflicts show up here.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    list.frame(width: 340)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 28).padding(.bottom, 24)
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlowLayout(spacing: 4) {
                ForEach(["All", "Unread", "Captures", "Reviews", "Conflicts", "Assumptions"], id: \.self) { f in
                    let count = f == "All" ? items.count : nil
                    Button { filter = f } label: {
                        HStack(spacing: 4) {
                            Text(f).font(filter == f ? .sBodySStrong : .sBodyS)
                            if let count { Text("\(count)").font(.sCaption).foregroundStyle(Theme.muted) }
                        }
                        .foregroundStyle(filter == f ? Theme.ink : Theme.gray)
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(Capsule().fill(filter == f ? Theme.soft2 : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            Hairline()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(shown) { item in
                        row(item)
                            .onTapGesture {
                                selectedID = item.id
                                read.insert(item.id)
                                Inbox.read = read
                            }
                        Hairline()
                    }
                }
            }
        }
    }

    private func row(_ item: InboxItem) -> some View {
        let isSel = selected?.id == item.id
        return HStack(alignment: .top, spacing: 12) {
            icon(item.kind)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.title).font(read.contains(item.id) ? .sBodyS : .sBodySStrong).foregroundStyle(Theme.ink)
                    Spacer()
                    Text(item.date.formatted(.dateTime.day().month(.abbreviated))).font(.sCaption).foregroundStyle(Theme.muted)
                }
                Text(item.detail).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2)
            }
        }
        .padding(14)
        .background(isSel ? Theme.soft : Color.clear)
        .contentShape(Rectangle())
    }

    private func icon(_ kind: InboxItem.Kind) -> some View {
        let (name, color): (String, Color) = {
            switch kind {
            case .captured: return ("sparkles", Theme.accentText)
            case .review: return ("clock", Theme.orange)
            case .overdue: return ("clock.badge.exclamationmark", Theme.redText)
            case .assumption: return ("exclamationmark", Theme.orange)
            case .conflict: return ("bolt.fill", Theme.amber)
            }
        }()
        return Image(systemName: name).font(.system(size: 11, weight: .bold)).foregroundStyle(color)
            .frame(width: 28, height: 28).background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.1)))
    }

    @ViewBuilder private var detail: some View {
        if let item = selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        Pill(text: kindTitle(item.kind), color: Theme.accentText)
                        Text(item.date.formatted(.dateTime.day().month(.abbreviated))).font(.sCaption).foregroundStyle(Theme.muted)
                        Spacer()
                    }
                    Text(item.title).font(.sDisplay)
                    Text(explainer(item)).font(.sBodyS).foregroundStyle(Theme.gray).fixedSize(horizontal: false, vertical: true)
                    decisionsTable(item)
                    actions(item)
                }
                .padding(28)
            }
        } else {
            EmptyState(icon: "tray", title: "Nothing selected", message: "Pick an item on the left.")
        }
    }

    private func kindTitle(_ k: InboxItem.Kind) -> String {
        switch k {
        case .captured: return "Captured"
        case .review, .overdue: return "Review"
        case .assumption: return "Assumption"
        case .conflict: return "Conflict"
        }
    }

    private func explainer(_ item: InboxItem) -> String {
        switch item.kind {
        case .captured: return "Shadow saved these on its own from the meeting, with the exact words as evidence. Open one to check it, mark them right, or undo any that aren’t really decisions."
        case .review, .overdue: return "You asked to check this decision around now. Does it still hold?"
        case .assumption: return "Something this decision depends on has changed. Open it to decide whether it still stands."
        case .conflict:
            let d = item.decisions.first
            return d?.conflictNote.isEmpty == false ? d!.conflictNote : "This decision may say the opposite of an earlier one."
        }
    }

    private func decisionsTable(_ item: InboxItem) -> some View {
        VStack(spacing: 0) {
            if let first = item.decisions.first, item.kind == .captured {
                HStack(spacing: 10) {
                    Text("Me").font(.sMicro).foregroundStyle(.white).frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 6).fill(Theme.inv))
                    Text(first.capturedFrom).font(.sBodySStrong)
                    Spacer()
                    Text("\(item.decisions.count) decisions").font(.sCaption).foregroundStyle(Theme.muted)
                }
                .padding(12).background(Theme.soft)
            }
            ForEach(item.decisions) { d in
                HStack(spacing: 10) {
                    DecisionStatusIcon(status: d.status)
                    MonoID(text: d.displayID)
                    Text(d.displayTitle).font(.sBodyS).lineLimit(1)
                    Spacer()
                    if !d.decidedBy.isEmpty { PersonAvatar(name: d.decidedBy, size: 20) }
                    if item.kind == .captured {
                        Button { undo(d) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.buttonStyle(.shadowGhostSmall)
                    }
                    Button("Open") { nav.openDecision(d.id) }.buttonStyle(.shadowGhostSmall)
                }
                .padding(.horizontal, 12).frame(height: 44)
                .overlay(alignment: .top) { Hairline() }
            }
        }
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private func actions(_ item: InboxItem) -> some View {
        HStack(spacing: 8) {
            switch item.kind {
            case .captured:
                Button("All look right") {
                    for d in item.decisions { d.needsCheck = false; d.log(DecisionChange(kind: "review", text: "Checked the captured decision")) }
                    try? context.save()
                }
                .buttonStyle(.shadowPrimarySmall)
            case .review, .overdue:
                if let d = item.decisions.first {
                    Button("Still holds") {
                        d.log(DecisionChange(kind: "review", text: "Reviewed: still holds"))
                        d.reviewDate = Calendar.current.date(byAdding: .month, value: 3, to: Date())
                        try? context.save()
                    }
                    .buttonStyle(.shadowPrimarySmall)
                    Button("Revisit") {
                        d.log(DecisionChange(kind: "status", field: "Status", oldValue: d.status.title, newValue: DecisionStatus.revisit.title))
                        d.status = .revisit
                        try? context.save()
                    }
                    Button("Snooze 1 week") {
                        d.snoozedUntil = Calendar.current.date(byAdding: .day, value: 7, to: Date())
                        try? context.save()
                    }
                }
            case .assumption:
                if let d = item.decisions.first {
                    Button("Still stands") {
                        d.assumptions = d.assumptions.map { var a = $0; if a.status == "changed" { a.status = "holding" }; return a }
                        d.log(DecisionChange(kind: "review", text: "Assumption changed, decision still stands"))
                        try? context.save()
                    }
                    .buttonStyle(.shadowPrimarySmall)
                    Button("Revisit") { d.status = .revisit; try? context.save() }
                }
            case .conflict:
                if let d = item.decisions.first {
                    Button("Open both") { nav.openDecision(d.id) }.buttonStyle(.shadowPrimarySmall)
                    Button("Not a conflict") { d.conflictID = nil; d.conflictNote = ""; try? context.save() }
                }
            }
            Spacer()
        }
    }

    private func undo(_ d: Decision) {
        context.delete(d)
        try? context.save()
    }

    private func markAll() {
        read.formUnion(items.map(\.id))
        Inbox.read = read
    }
}
