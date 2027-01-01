import SwiftUI
import SwiftData
import AppKit

enum DecisionLayout: String, CaseIterable, Identifiable {
    case list, cards, board, timeline
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    static let shown: [DecisionLayout] = [.list, .timeline]
    var icon: String {
        switch self {
        case .list: return "list.bullet"
        case .cards: return "square.grid.2x2"
        case .board: return "rectangle.split.3x1"
        case .timeline: return "chart.bar.xaxis"
        }
    }
}

enum DecisionTab: String, CaseIterable, Identifiable {
    case all, active, reviews, attention, implemented, superseded
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "All"
        case .active: return "Active"
        case .reviews: return "Reviews due"
        case .attention: return "Needs attention"
        case .implemented: return "Implemented"
        case .superseded: return "Superseded"
        }
    }
    func matches(_ d: Decision) -> Bool {
        switch self {
        case .all: return true
        case .active: return d.status.isActive && d.status != .implemented
        case .reviews: return d.isReviewDue
        case .attention: return d.needsAttention || d.needsCheck
        case .implemented: return d.status == .implemented
        case .superseded: return d.status == .superseded || d.status == .reversed
        }
    }
}

struct DecisionsView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query(sort: \Decision.decidedAt, order: .reverse) private var all: [Decision]
    @AppStorage("decisionLayout") private var layoutRaw = DecisionLayout.list.rawValue
    @State private var nav = AppNav.shared
    @State private var openID: UUID?
    @State private var tab: DecisionTab = .all
    @State private var search = ""
    @State private var projectFilter: String?
    @State private var labelFilter: String?
    @State private var ownerFilter: String?
    @State private var statusFilter: DecisionStatus?
    @State private var savedViews = SavedDecisionView.load()
    @State private var activeView: UUID?
    @State private var collapsed: Set<String> = []

    /// v2 keeps List and Timeline (Cards and Board repeated the list).
    private var layout: DecisionLayout {
        let l = DecisionLayout(rawValue: layoutRaw) ?? .list
        return DecisionLayout.shown.contains(l) ? l : .list
    }
    private var spaceItems: [Decision] { all.filter { $0.spaceRaw == space.rawValue } }
    private var projects: [String] { Array(Set(spaceItems.map(\.project).filter { !$0.isEmpty })).sorted() }
    private var labels: [String] { Array(Set(spaceItems.flatMap(\.labels))).sorted() }
    private var owners: [String] { Array(Set(spaceItems.map(\.decidedBy).filter { !$0.isEmpty })).sorted() }

    private var items: [Decision] {
        spaceItems.filter { d in
            guard tab.matches(d) else { return false }
            if let projectFilter, d.project != projectFilter { return false }
            if let labelFilter, !d.labels.contains(labelFilter) { return false }
            if let ownerFilter, d.decidedBy != ownerFilter { return false }
            if let statusFilter, d.status != statusFilter { return false }
            if !search.isEmpty { return d.searchText.localizedCaseInsensitiveContains(search) }
            return true
        }
    }

    var body: some View {
        Group {
            if let id = openID, let d = all.first(where: { $0.id == id }) {
                DecisionPage(decision: d, all: spaceItems, onBack: { openID = nil }, onOpen: { openID = $0 })
                    .id(d.id)
            } else {
                browser
            }
        }
        .onAppear {
            if let id = nav.openDecisionID { openID = id; nav.openDecisionID = nil }
        }
        .onChange(of: nav.openDecisionID) {
            if let id = nav.openDecisionID { openID = id; nav.openDecisionID = nil }
        }
        .navActions(.newDecision, perform: newDecision, seed: { search = $0 })
    }

    // MARK: Browser

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                header
                tabsRow
                filterRow
            }
            .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 16)
            Hairline()
            if spaceItems.isEmpty {
                EmptyState(icon: "signpost.right.and.left", title: "No decisions yet",
                           message: "Record a meeting and Shadow captures the decisions for you, or add one yourself. Every decision keeps the exact words it came from.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                EmptyState(icon: "line.3.horizontal.decrease.circle", title: "Nothing matches",
                           message: "Try another tab or clear the filters.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch layout {
                case .list: listLayout
                case .cards: cardsLayout
                case .board: DecisionBoard(items: items, open: { openID = $0 })
                case .timeline: DecisionTimeline(items: items, open: { openID = $0 })
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Decisions").font(.sDisplay)
            CountBadge(value: spaceItems.count)
            Spacer()
            HStack(spacing: 2) {
                ForEach(DecisionLayout.shown) { l in
                    Button { layoutRaw = l.rawValue } label: {
                        Label(l.title, systemImage: l.icon)
                            .font(layout == l ? .sBodySStrong : .sBodyS)
                            .foregroundStyle(layout == l ? Theme.ink : Theme.gray)
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 8).fill(layout == l ? Theme.card : .clear))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(layout == l ? Theme.line : .clear, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.soft))
            Menu {
                Button { export(items, title: "Decisions – \(space.title)") } label: { Label("Evidence pack of shown (\(items.count))", systemImage: "doc.richtext") }
                if let p = projectFilter {
                    Button { export(items, title: "Decisions – \(p)") } label: { Label("Evidence pack for \(p)", systemImage: "folder") }
                }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up").font(.sBodyS).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
            }
            Button { newDecision() } label: { Label("New", systemImage: "plus") }.buttonStyle(.shadowPrimarySmall)
        }
    }

    private var tabsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(DecisionTab.allCases) { t in
                    tabButton(title: t.title, count: spaceItems.filter { t.matches($0) }.count, on: activeView == nil && tab == t) {
                        activeView = nil; tab = t
                    }
                }
                if !savedViews.isEmpty {
                    Rectangle().fill(Theme.line).frame(width: 1, height: 18).padding(.horizontal, 8)
                }
                ForEach(savedViews) { v in
                    tabButton(title: v.name, icon: "bookmark", count: nil, on: activeView == v.id) { apply(v) }
                        .shadowContextMenu {
                            Button(role: .destructive) {
                                savedViews.removeAll { $0.id == v.id }
                                SavedDecisionView.save(savedViews)
                                if activeView == v.id { activeView = nil }
                            } label: { Label("Delete view", systemImage: "trash") }
                        }
                }
                Button { saveView() } label: {
                    Label("Save view", systemImage: "plus").font(.sBodySStrong).foregroundStyle(Theme.ink).padding(.horizontal, 10).frame(height: 28)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func tabButton(title: String, icon: String? = nil, count: Int?, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 10)) }
                Text(title).font(on ? .sBodySStrong : .sBodyS)
                if let count { Text("\(count)").font(.sCaption).foregroundStyle(Theme.muted) }
            }
            .foregroundStyle(on ? Theme.ink : Theme.gray)
            .padding(.horizontal, 10).frame(height: 28)
            .background(Capsule().fill(on ? Theme.card : .clear))
            .overlay(Capsule().stroke(on ? Theme.line : .clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var filterRow: some View {
        HStack(spacing: 8) {
            if !projects.isEmpty {
                FilterMenu(title: "Project", icon: "folder", options: projects, selection: $projectFilter, label: { $0 })
            }
            FilterMenu(title: "Status", icon: "circle.dashed", options: DecisionStatus.allCases, selection: $statusFilter, label: { $0.title })
            if !owners.isEmpty {
                FilterMenu(title: "Owner", icon: "person", options: owners, selection: $ownerFilter, label: { $0 })
            }
            if !labels.isEmpty {
                FilterMenu(title: "Label", icon: "tag", options: labels, selection: $labelFilter, label: { $0 })
            }
            if projectFilter != nil || statusFilter != nil || ownerFilter != nil || labelFilter != nil {
                Button("Clear") { projectFilter = nil; statusFilter = nil; ownerFilter = nil; labelFilter = nil }
                    .buttonStyle(.shadowGhostSmall)
            }
            Spacer()
            searchField($search, "Search decisions")
        }
    }

    // MARK: List

    private var groups: [DecisionGroup] {
        DecisionStatus.allCases.compactMap { s in
            let list = items.filter { $0.status == s }
            return list.isEmpty ? nil : DecisionGroup(status: s, items: list)
        }
    }

    private var listLayout: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(groups) { group in
                    let key = group.status.rawValue
                    Button {
                        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: collapsed.contains(key) ? "chevron.right" : "chevron.down")
                                .font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted).frame(width: 12)
                            DecisionStatusIcon(status: group.status)
                            Text(group.status.title).font(.sBodyStrong)
                            CountBadge(value: group.items.count)
                            Spacer()
                        }
                        .padding(.top, 12).padding(.bottom, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if !collapsed.contains(key) {
                        ForEach(group.items) { d in
                            DecisionRow(decision: d)
                                .onTapGesture { openID = d.id }
                                .shadowContextMenu { rowMenu(d) }
                        }
                    }
                }
            }
            .padding(.horizontal, 28).padding(.bottom, 32)
        }
    }

    @ViewBuilder private func rowMenu(_ d: Decision) -> some View {
        Button { openID = d.id } label: { Label("Open", systemImage: "arrow.up.right") }
        Button { export([d], title: d.displayTitle) } label: { Label("Evidence pack (PDF)", systemImage: "doc.richtext") }
        MenuDivider()
        Button(role: .destructive) { delete(d) } label: { Label("Delete", systemImage: "trash") }
    }

    // MARK: Cards

    private var cardsLayout: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 420), spacing: 16)], spacing: 16) {
                ForEach(items) { d in
                    DecisionCardView(decision: d)
                        .onTapGesture { openID = d.id }
                        .shadowContextMenu { rowMenu(d) }
                }
            }
            .padding(32)
        }
    }

    // MARK: Actions

    private func apply(_ v: SavedDecisionView) {
        activeView = v.id
        tab = DecisionTab(rawValue: v.tab) ?? .all
        projectFilter = v.project
        labelFilter = v.label
        ownerFilter = v.owner
        search = v.search
    }

    private func saveView() {
        let suggested = projectFilter ?? labelFilter ?? ownerFilter ?? (search.isEmpty ? tab.title : search)
        overlay?.prompt("Save this view", message: "Saves the tab, filters and search so you can come back in one click.",
                        placeholder: "View name", initial: suggested, confirmTitle: "Save view") { name in
            let v = SavedDecisionView(name: name, tab: tab.rawValue, project: projectFilter, label: labelFilter, owner: ownerFilter, search: search)
            savedViews.append(v)
            SavedDecisionView.save(savedViews)
            activeView = v.id
        }
    }

    private func newDecision() {
        let d = Decision(title: "", space: space)
        d.number = Decision.nextNumber(in: context)
        d.project = projectFilter ?? ""
        d.log(DecisionChange(kind: "capture", text: "Added by you"))
        context.insert(d)
        try? context.save()
        openID = d.id
        let id = UUID()
        overlay?.present(id: id, width: 720) {
            DecisionEditor(decision: d, isNew: true, onDone: { overlay?.dismissModal(id) })
        }
    }

    private func delete(_ d: Decision) {
        overlay?.confirm("Delete “\(d.displayTitle)”?", message: "The decision and its evidence links are removed. Source documents and meetings stay.",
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

// MARK: - Row (Figma "Decisions – List")

struct DecisionRow: View {
    let decision: Decision
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            if decision.needsAttention {
                Image(systemName: "exclamationmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: 14, height: 14).background(RoundedRectangle(cornerRadius: 6).fill(Theme.orange))
            } else {
                ImpactBars(impact: decision.impact)
            }
            MonoID(text: decision.displayID).frame(width: 64, alignment: .leading)
            DecisionStatusIcon(status: decision.status)
            Text(decision.displayTitle).font(.sBody).foregroundStyle(decision.title.isEmpty ? Theme.muted : Theme.ink).lineLimit(1)
            if decision.needsCheck { Pill(text: "Captured", color: Theme.accentText) }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                ForEach(decision.labels.prefix(2), id: \.self) { LabelChip(text: $0) }
                if !decision.kind.isEmpty { LabelChip(text: decision.kind) }
            }
            if !decision.project.isEmpty {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(projectColor(decision.project)).frame(width: 7, height: 7)
                    Text(decision.project).font(.sMicro).lineLimit(1)
                }
                .padding(.horizontal, 8).frame(height: 22)
                .background(Capsule().fill(Theme.card))
                .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
            }
            Text(dateText).font(.sCaption).foregroundStyle(decision.isReviewOverdue ? Theme.redText : Theme.muted)
                .frame(width: 74, alignment: .trailing)
            if !decision.decidedBy.isEmpty { PersonAvatar(name: decision.decidedBy, size: 20) } else { Color.clear.frame(width: 20, height: 20) }
        }
        .padding(.horizontal, 14).frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover ? Theme.soft : Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var dateText: String {
        if decision.isReviewOverdue, let r = decision.reviewDate { return r.formatted(.dateTime.day().month(.abbreviated)) }
        return decision.decidedAt.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits))
    }
}

// MARK: - Card

struct DecisionCardView: View {
    let decision: Decision
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                MonoID(text: decision.displayID)
                Spacer()
                StatusLabel(status: decision.status)
            }
            Text(decision.displayTitle).font(.sTitleM).foregroundStyle(Theme.ink).lineLimit(3)
            if !decision.outcome.isEmpty {
                Text(decision.outcome).font(.sBodyS).foregroundStyle(Theme.gray).lineLimit(3)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                let ev = decision.evidence
                Label("\(ev.count)", systemImage: ev.isEmpty ? "exclamationmark.circle" : "quote.opening")
                    .font(.sCaption).foregroundStyle(ev.isEmpty ? Theme.amber : Theme.gray)
                ProjectChip(name: decision.project)
                Spacer()
                Text(decision.decidedAt.formatted(.dateTime.day().month(.abbreviated))).font(.sCaption).foregroundStyle(Theme.muted)
                if !decision.decidedBy.isEmpty { PersonAvatar(name: decision.decidedBy, size: 20) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(hover ? Theme.soft : Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(decision.needsAttention ? Theme.orange.opacity(0.6) : Theme.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

// MARK: - Board

struct DecisionBoard: View {
    let items: [Decision]
    var open: (UUID) -> Void
    @Environment(\.modelContext) private var context
    private let columns: [DecisionStatus] = [.proposed, .decided, .implementing, .implemented, .revisit, .superseded]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(columns) { status in
                    column(status)
                }
            }
            .padding(32)
        }
    }

    private func column(_ status: DecisionStatus) -> some View {
        let list = items.filter { $0.status == status || (status == .superseded && $0.status == .reversed) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DecisionStatusIcon(status: status)
                Text(status.title).font(.sBodyStrong)
                CountBadge(value: list.count)
                Spacer()
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(list) { d in
                        DecisionBoardCard(decision: d)
                            .onTapGesture { open(d.id) }
                            .draggable("decision:\(d.id.uuidString)")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 40)
            }
        }
        .padding(12)
        .frame(width: 270)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.soft))
        .dropDestination(for: String.self) { values, _ in
            guard let v = values.first, v.hasPrefix("decision:"), let id = UUID(uuidString: String(v.dropFirst(9))),
                  let d = items.first(where: { $0.id == id }), d.status != status else { return false }
            d.log(DecisionChange(kind: "status", field: "Status", oldValue: d.status.title, newValue: status.title))
            d.status = status
            try? context.save()
            return true
        }
    }
}

private struct DecisionBoardCard: View {
    let decision: Decision
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                MonoID(text: decision.displayID)
                Spacer()
                ImpactBars(impact: decision.impact)
            }
            Text(decision.displayTitle).font(.sBodySStrong).foregroundStyle(Theme.ink).lineLimit(3)
            HStack(spacing: 8) {
                ProjectChip(name: decision.project)
                Spacer()
                if !decision.decidedBy.isEmpty { PersonAvatar(name: decision.decidedBy, size: 18) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

// MARK: - Timeline (Figma "Decisions – Timeline")

struct DecisionTimeline: View {
    let items: [Decision]
    var open: (UUID) -> Void
    private let monthWidth: CGFloat = 92
    private let labelWidth: CGFloat = 250

    private var months: [Date] {
        let cal = Calendar.current
        let dates = items.map(\.decidedAt) + [Date()]
        guard let minD = dates.min(), let maxD = dates.max() else { return [] }
        var m = cal.date(from: cal.dateComponents([.year, .month], from: minD))!
        let end = cal.date(byAdding: .month, value: 1, to: maxD)!
        var out: [Date] = []
        while m <= end && out.count < 36 { out.append(m); m = cal.date(byAdding: .month, value: 1, to: m)! }
        return out
    }

    private func groupKey(_ d: Decision) -> String {
        if !d.topic.isEmpty { return d.topic }
        return d.project.isEmpty ? "No topic" : d.project
    }

    private var groups: [TopicGroup] {
        let keys = Array(Set(items.map(groupKey))).sorted()
        return keys.map { k in
            TopicGroup(name: k, items: items.filter { groupKey($0) == k }.sorted { $0.decidedAt < $1.decidedAt })
        }
    }

    private func x(_ date: Date) -> CGFloat {
        guard let first = months.first else { return 0 }
        let days = date.timeIntervalSince(first) / 86400
        return CGFloat(days / 30.44) * monthWidth
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    Text("Decision").font(.sCaption).foregroundStyle(Theme.muted).frame(width: labelWidth, alignment: .leading).padding(.leading, 16)
                    ForEach(months, id: \.self) { m in
                        Text(m.formatted(.dateTime.month(.abbreviated)) + (Calendar.current.component(.month, from: m) == 1 ? " \(Calendar.current.component(.year, from: m) % 100)" : ""))
                            .font(.sCaption).foregroundStyle(Theme.muted)
                            .frame(width: monthWidth, alignment: .leading)
                    }
                }
                .frame(height: 34)
                Hairline()
                ForEach(groups) { g in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(projectColor(g.name)).frame(width: 8, height: 8)
                        Text(g.name).font(.sBodySStrong)
                        Text("\(g.items.count)").font(.sCaption).foregroundStyle(Theme.muted)
                        Spacer()
                    }
                    .padding(.leading, 16)
                    .frame(width: labelWidth + monthWidth * CGFloat(months.count), height: 30, alignment: .leading)
                    .background(Theme.soft)
                    ForEach(g.items) { d in row(d) }
                }
            }
            .overlay(alignment: .topLeading) { todayLine }
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(32)
        }
    }

    private var todayLine: some View {
        let px = labelWidth + x(Date())
        return ZStack(alignment: .top) {
            Rectangle().fill(Theme.ink.opacity(0.7)).frame(width: 1.5)
            Text("Today").font(.sMicro).foregroundStyle(.white).padding(.horizontal, 6).frame(height: 18)
                .background(Capsule().fill(Theme.orange)).offset(y: 34)
        }
        .frame(maxHeight: .infinity)
        .offset(x: px)
        .allowsHitTesting(false)
    }

    private func row(_ d: Decision) -> some View {
        let end = d.replacedBy(in: items)?.decidedAt ?? Date()
        let start = x(d.decidedAt)
        let width = max(14, x(end) - start)
        let color = decisionColor(d.status)
        return HStack(spacing: 0) {
            HStack(spacing: 8) {
                MonoID(text: d.displayID).frame(width: 60, alignment: .leading)
                DecisionStatusIcon(status: d.status, size: 11)
                Text(d.displayTitle).font(.sBodyS).lineLimit(1)
            }
            .padding(.leading, 16)
            .frame(width: labelWidth, alignment: .leading)
            ZStack(alignment: .leading) {
                Color.clear
                RoundedRectangle(cornerRadius: 6)
                    .fill(color.opacity(0.18))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(color.opacity(0.5), lineWidth: 1))
                    .frame(width: width, height: 16)
                    .offset(x: start)
                if let r = d.reviewDate {
                    Image(systemName: "diamond").font(.system(size: 9)).foregroundStyle(Theme.gray).offset(x: x(r) - 4)
                }
            }
            .frame(width: monthWidth * CGFloat(months.count), alignment: .leading)
        }
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture { open(d.id) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line.opacity(0.6)).frame(height: 1) }
    }
}

struct DecisionGroup: Identifiable {
    var status: DecisionStatus
    var items: [Decision]
    var id: String { status.rawValue }
}

struct TopicGroup: Identifiable {
    var name: String
    var items: [Decision]
    var id: String { name }
}
