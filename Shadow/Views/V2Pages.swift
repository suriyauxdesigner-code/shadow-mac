import SwiftUI
import SwiftData

// MARK: - Page layout (v2 templates)

/// The four v2 page widths. Content is always centred in the window.
enum PageWidth {
    static let reading: CGFloat = 720
    static let standard: CGFloat = 960
    static let wide: CGFloat = 1200
}

extension View {
    /// Centres page content at one of the template widths with the standard page padding.
    func pageFrame(_ width: CGFloat = PageWidth.standard) -> some View {
        self
            .padding(.horizontal, 32)
            .padding(.top, 24)
            .padding(.bottom, 48)
            .frame(maxWidth: width + 64, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}

/// Page header with an optional single main action on the right.
struct PageHeaderBar<Trailing: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            PageHeader(title: title, subtitle: subtitle)
            trailing
        }
    }
}

// MARK: - Ask (with Sources)

struct AskContainer: View {
    let space: Space
    var startOnSources: Bool
    @State private var tab = "Ask"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PillTabs(options: ["Ask", "Sources"], selection: $tab, title: { $0 })
                Spacer()
                if tab == "Sources" {
                    Text("Documents you add here are used in answers and as evidence for decisions.")
                        .font(.sCaption).foregroundStyle(Theme.gray)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 8)
            .padding(.bottom, 8)
            Group {
                if tab == "Ask" { AskView(space: space) } else { LibraryView(space: space) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { tab = startOnSources ? "Sources" : "Ask" }
    }
}

// MARK: - Updates

struct UpdatesView: View {
    let space: Space
    @State private var tab = "This week"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PillTabs(options: ["This week", "Achievements"], selection: $tab, title: { $0 })
                Spacer()
            }
            .padding(.horizontal, 32)
            .padding(.top, 8)
            .padding(.bottom, 8)
            Group {
                if tab == "This week" { WeeklyUpdateView(space: space) } else { AchievementsView(space: space) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// What you did this week, built from commitments, decisions and meetings. Edit it, then copy.
struct WeeklyUpdateView: View {
    let space: Space
    @Environment(\.overlay) private var overlay
    @Query(sort: \TaskItem.completedAt, order: .reverse) private var tasks: [TaskItem]
    @Query(sort: \Decision.decidedAt, order: .reverse) private var decisions: [Decision]
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @AppStorage("weeklyDraft") private var draft = ""
    @AppStorage("weeklyDraftWeek") private var draftWeek = ""
    @State private var weekOffset = 0
    @State private var busy = false
    @State private var error: String?

    private var cal: Calendar { Calendar.current }
    private var weekStart: Date {
        let start = cal.dateInterval(of: .weekOfYear, for: .now)?.start ?? cal.startOfDay(for: .now)
        return cal.date(byAdding: .weekOfYear, value: weekOffset, to: start) ?? start
    }
    private var weekEnd: Date { cal.date(byAdding: .day, value: 7, to: weekStart) ?? weekStart }
    private var weekKey: String { weekStart.formatted(.iso8601.year().month().day()) }
    private func inWeek(_ d: Date?) -> Bool { guard let d else { return false }; return d >= weekStart && d < weekEnd }

    private var done: [TaskItem] { tasks.filter { $0.isDone && inWeek($0.completedAt) } }
    private var decided: [Decision] { decisions.filter { inWeek($0.decidedAt) && $0.status != .superseded } }
    private var held: [Meeting] { meetings.filter { inWeek($0.startedAt) && !$0.isDemo } }
    private var meetingMinutes: Int {
        held.reduce(0) { $0 + Int((($1.endedAt ?? $1.startedAt).timeIntervalSince($1.startedAt)) / 60) }
    }
    private var onTime: Int {
        done.filter { t in
            guard let due = t.dueDate, let c = t.completedAt else { return true }
            return c <= cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: due)) ?? due
        }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeaderBar(title: "Updates", subtitle: weekTitle) {
                    HStack(spacing: 8) {
                        Button { weekOffset -= 1 } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(IconButtonStyle()).help("Previous week")
                        Button { weekOffset = min(0, weekOffset + 1) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(IconButtonStyle()).disabled(weekOffset == 0).help("Next week")
                        Menu {
                            Button("Copy as Slack message") { copy(slack: true) }
                            Button("Copy as email") { copy(slack: false) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.on.doc").font(.system(size: 12, weight: .semibold))
                                Text("Copy").font(.sBodyStrong)
                            }
                            .foregroundStyle(Theme.bg)
                            .padding(.horizontal, 16).frame(height: 36)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.ink))
                        }
                        .fixedSize()
                    }
                }

                yourWeek

                Card("Draft", subtitle: "Edit freely. Built from what you finished, decided and discussed this week.", trailing: {
                    HStack(spacing: 8) {
                        Button("Start from facts") { draft = factsDraft; draftWeek = weekKey }
                            .buttonStyle(.shadowGhostSmall)
                        Button { Task { await writeWithAI() } } label: {
                            if busy { Spinner(size: 12) } else { Label("Write it for me", systemImage: "sparkles") }
                        }
                        .buttonStyle(.shadowSecondarySmall)
                        .disabled(busy)
                    }
                }) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextEditor(text: $draft)
                            .font(.sBody)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 240)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.soft))
                        if let error { Text(error).font(.sCaption).foregroundStyle(Theme.redText) }
                    }
                }

                section("Done", count: done.count) {
                    ForEach(done.prefix(30)) { t in
                        factRow(icon: "checkmark.circle.fill", tint: Theme.accent, title: t.title,
                                detail: [t.project, t.completedAt?.formatted(.dateTime.weekday(.wide))].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                }
                section("Decided", count: decided.count) {
                    ForEach(decided.prefix(30)) { d in
                        factRow(icon: "signpost.right.fill", tint: Theme.ink, title: d.title,
                                detail: [d.project, d.decidedAt.formatted(.dateTime.weekday(.wide))].filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                }
                section("Meetings", count: held.count) {
                    ForEach(held.prefix(30)) { m in
                        factRow(icon: "waveform", tint: Theme.gray, title: m.title.isEmpty ? "Meeting" : m.title,
                                detail: m.startedAt.formatted(.dateTime.weekday(.wide).hour().minute()))
                    }
                }
            }
            .pageFrame(PageWidth.reading)
        }
        .onAppear {
            if draftWeek != weekKey { draft = ""; draftWeek = weekKey }
        }
        .onChange(of: weekOffset) { _, _ in draft = ""; draftWeek = weekKey }
    }

    private var weekTitle: String {
        let end = cal.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let range = "\(weekStart.formatted(.dateTime.day().month(.abbreviated))) – \(end.formatted(.dateTime.day().month(.abbreviated)))"
        return weekOffset == 0 ? "This week · \(range)" : range
    }

    /// Private weekly numbers. Nothing leaves the Mac.
    private var yourWeek: some View {
        HStack(spacing: 16) {
            statTile("\(held.count)", "meetings", detail: meetingMinutes > 0 ? "\(meetingMinutes / 60)h \(meetingMinutes % 60)m" : nil)
            statTile("\(done.count)", "commitments done", detail: done.isEmpty ? nil : "\(onTime) on time")
            statTile("\(decided.count)", "decisions")
        }
    }

    private func statTile(_ value: String, _ label: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.sDisplay).foregroundStyle(Theme.ink)
            Text(label).font(.sCaption).foregroundStyle(Theme.gray)
            if let detail { Text(detail).font(.sCaption).foregroundStyle(Theme.muted) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
    }

    @ViewBuilder
    private func section<C: View>(_ title: String, count: Int, @ViewBuilder content: () -> C) -> some View {
        if count > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(title.uppercased()) · \(count)").font(.sLabel).foregroundStyle(Theme.gray)
                VStack(spacing: 0) { content() }
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
            }
        }
    }

    private func factRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(tint).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sBodyS).foregroundStyle(Theme.ink)
                if !detail.isEmpty { Text(detail).font(.sCaption).foregroundStyle(Theme.gray) }
            }
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 44) }
    }

    private var factsDraft: String {
        var out: [String] = ["What I did this week (\(weekTitle.replacingOccurrences(of: "This week · ", with: "")))"]
        let byProject = Dictionary(grouping: done) { $0.project.isEmpty ? "Other" : $0.project }
        if !done.isEmpty {
            out.append("")
            out.append("Done")
            for (project, items) in byProject.sorted(by: { $0.key < $1.key }) {
                if byProject.count > 1 { out.append("\(project):") }
                out.append(contentsOf: items.map { "• \($0.title)" })
            }
        }
        if !decided.isEmpty {
            out.append("")
            out.append("Decided")
            out.append(contentsOf: decided.map { "• \($0.title)" })
        }
        if !held.isEmpty {
            out.append("")
            out.append("Meetings: \(held.count) (\(meetingMinutes / 60)h \(meetingMinutes % 60)m)")
        }
        let open = tasks.filter { !$0.isDone }.prefix(5)
        if !open.isEmpty {
            out.append("")
            out.append("Next")
            out.append(contentsOf: open.map { "• \($0.title)" })
        }
        return out.joined(separator: "\n")
    }

    private func writeWithAI() async {
        busy = true
        error = nil
        defer { busy = false }
        var byDay: [(Date, [TaskItem])] = []
        for offset in 0..<7 {
            guard let day = cal.date(byAdding: .day, value: offset, to: weekStart) else { continue }
            byDay.append((day, done.filter { cal.isDate($0.completedAt ?? .distantPast, inSameDayAs: day) }))
        }
        do {
            var text = try await Assistant.weeklyUpdate(byDay: byDay, open: tasks.filter { !$0.isDone })
            if !decided.isEmpty {
                text += "\n\nDecided\n" + decided.map { "• \($0.title)" }.joined(separator: "\n")
            }
            draft = text
            draftWeek = weekKey
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func copy(slack: Bool) {
        let body = draft.isEmpty ? factsDraft : draft
        let text = slack ? body : "Hi,\n\n" + body.replacingOccurrences(of: "• ", with: "- ") + "\n\nThanks"
        copyToClipboard(text)
        overlay?.showToast(slack ? "Copied for Slack" : "Copied as an email")
    }
}
