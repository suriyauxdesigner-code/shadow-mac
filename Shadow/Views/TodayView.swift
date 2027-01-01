import SwiftUI
import SwiftData

/// Today: a one-screen dashboard of what needs you. Stat tiles, then a bento grid of fixed-height
/// cards: next meeting, today's timeline, due, to confirm, this week, reviews, recent decisions and
/// meetings. Long lists scroll inside their card, so the page itself stays about one screen.
struct TodayView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @Query(sort: \TaskItem.createdAt, order: .reverse) private var tasks: [TaskItem]
    @Query(sort: \Decision.createdAt, order: .reverse) private var decisions: [Decision]
    @State private var nav = AppNav.shared

    private var pending: [Commitments.Pending] { Commitments.pending(meetings) }
    private var due: [TaskItem] {
        tasks.filter(Commitments.isDueSoon).sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }
    private var overdueCount: Int { tasks.filter(Commitments.isOverdue).count }
    private var captured: [Decision] { decisions.filter(\.needsCheck) }
    private var reviews: [Decision] {
        decisions.filter(\.isReviewDue).sorted { ($0.reviewDate ?? .distantFuture) < ($1.reviewDate ?? .distantFuture) }
    }
    private var needsYou: Int { pending.count + due.count + captured.count + reviews.count }
    private var upcoming: UpcomingMeeting? { NextMeeting.find(meetings) }
    private var recent: [Meeting] { Array(meetings.filter { $0.status != "recording" }.prefix(6)) }
    private var recentDecisions: [Decision] { Array(decisions.sorted { $0.decidedAt > $1.decidedAt }.prefix(6)) }
    private var weekStart: Date { Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start ?? Calendar.current.startOfDay(for: .now) }
    private var decidedThisWeek: Int { decisions.filter { $0.decidedAt >= weekStart }.count }

    private let rowA: CGFloat = 320
    private let rowB: CGFloat = 300
    private let rowC: CGFloat = 280

    var body: some View {
        let _ = refreshTick
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeaderBar(title: greeting, subtitle: subtitle) {
                    Button { FloatingPanels.shared.toggleQuickCapture() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.fill").font(.system(size: 12, weight: .semibold))
                            Text("Capture").font(.sBodyStrong)
                        }
                        .foregroundStyle(Theme.bg)
                        .padding(.horizontal, 16).frame(height: 36)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.ink))
                    }
                    .buttonStyle(.plain)
                    .help("Capture a promise, decision or note (⌘N)")
                }

                SetupChecklist()

                statTiles

                HStack(alignment: .top, spacing: 16) {
                    nextMeetingCard
                    timelineCard
                    dueCard
                }
                .frame(height: rowA)

                HStack(alignment: .top, spacing: 16) {
                    toConfirmCard
                        .frame(maxWidth: .infinity)
                        .layoutPriority(1)
                    weekCard
                        .frame(width: thirdWidth)
                }
                .frame(height: rowB)

                HStack(alignment: .top, spacing: 16) {
                    reviewsCard
                    recentDecisionsCard
                    recentMeetingsCard
                }
                .frame(height: rowC)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
            .pageFrame(PageWidth.wide)
        }
    }

    /// Width of one column in the 3-column grid, so the week card lines up with the rows above and below.
    @State private var pageWidth: CGFloat = 1000
    private var thirdWidth: CGFloat { max(240, (pageWidth - 32) / 3) }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: .now)
        let part = h < 12 ? "Good morning" : (h < 17 ? "Good afternoon" : "Good evening")
        let first = Commitments.myName.split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? part : "\(part), \(first)"
    }

    private var subtitle: String {
        let date = Date().formatted(.dateTime.weekday(.wide).day().month(.wide))
        switch needsYou {
        case 0: return "\(date) · Nothing needs you right now"
        case 1: return "\(date) · 1 thing needs you"
        default: return "\(date) · \(needsYou) things need you"
        }
    }

    // MARK: Stat tiles

    private var statTiles: some View {
        HStack(spacing: 16) {
            DashStat(icon: "checkmark.circle", label: "Due today", value: due.count,
                     detail: overdueCount > 0 ? "\(overdueCount) overdue" : "Commitments",
                     tint: overdueCount > 0 ? Theme.redText : Theme.ink, alert: overdueCount > 0) { nav.go(.tasks) }
            DashStat(icon: "tray", label: "To confirm", value: pending.count + captured.count,
                     detail: "Promises and decisions heard", tint: Theme.ink, alert: pending.count + captured.count > 0) {
                nav.go(.meetings)
            }
            DashStat(icon: "waveform", label: "Meetings today", value: timeline.count,
                     detail: timelineDetail, tint: Theme.ink, alert: false) { nav.go(.meetings) }
            DashStat(icon: "signpost.right", label: "Decided this week", value: decidedThisWeek,
                     detail: reviews.isEmpty ? "No reviews due" : "\(reviews.count) review\(reviews.count == 1 ? "" : "s") due",
                     tint: Theme.ink, alert: !reviews.isEmpty) { nav.go(.decisions) }
        }
    }

    private var timelineDetail: String {
        let done = timeline.filter { $0.meeting != nil }.count
        let left = timeline.count - done
        if timeline.isEmpty { return "None yet" }
        return [done > 0 ? "\(done) recorded" : nil, left > 0 ? "\(left) to come" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Row A

    private var nextMeetingCard: some View {
        DashCard(title: MeetingRecorder.shared.isRecording ? "In a meeting" : (upcoming?.fromCalendar == true ? "Next meeting" : "Likely next meeting"),
                 icon: "waveform") {
            if MeetingRecorder.shared.isRecording {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Circle().fill(Theme.red).frame(width: 8, height: 8)
                        Text(MeetingRecorder.shared.current?.title ?? "Recording").font(.sTitleM).foregroundStyle(Theme.ink).lineLimit(1)
                    }
                    Text("Notes, your promises and decisions appear here when it ends.")
                        .font(.sBodyS).foregroundStyle(Theme.gray)
                    Button("Open Meetings") { nav.go(.meetings) }.buttonStyle(.shadowSecondarySmall)
                }
            } else if let upcoming {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(upcoming.title).font(.sTitleM).foregroundStyle(Theme.ink).lineLimit(2)
                        Text(upcoming.whenText).font(.sCaption).foregroundStyle(Theme.gray)
                    }
                    if let last = upcoming.last {
                        LastTimeBrief(meeting: last, tasks: tasks, decisions: decisions, limit: 3)
                    } else {
                        Text("No earlier recording of this meeting yet.").font(.sCaption).foregroundStyle(Theme.muted)
                    }
                }
            } else {
                DashEmpty(icon: "calendar", text: "Record the same meeting twice and Shadow learns when it happens. Or turn on the read-only Calendar in Settings → Meetings.")
            }
        }
    }

    /// Today's meetings by time: recordings plus calendar events (when the Calendar link is on).
    private struct Slot: Identifiable {
        var id: String
        var title: String
        var start: Date
        var end: Date
        var meeting: Meeting?
    }

    private var timeline: [Slot] {
        let cal = Calendar.current
        let recorded = meetings.filter { cal.isDateInToday($0.startedAt) }
        var slots = recorded.map { m in
            Slot(id: "m" + m.id.uuidString, title: m.title.isEmpty ? "Meeting" : m.title, start: m.startedAt,
                 end: m.endedAt ?? max(Date(), m.startedAt.addingTimeInterval(60)), meeting: m)
        }
        for e in CalendarLink.shared.events() where cal.isDateInToday(e.start) {
            // Skip an event that was recorded (same name, or a recording that started during it).
            let key = MeetingPatterns.key(e.title)
            let covered = recorded.contains { MeetingPatterns.key($0.title) == key || ($0.startedAt >= e.start.addingTimeInterval(-600) && $0.startedAt < e.end) }
            if !covered { slots.append(Slot(id: "e" + e.id, title: e.title, start: e.start, end: e.end, meeting: nil)) }
        }
        return slots.sorted { $0.start < $1.start }
    }

    private var timelineCard: some View {
        DashCard(title: "Today's timeline", icon: "clock", action: ("Meetings", { nav.go(.meetings) })) {
            let slots = timeline
            if slots.isEmpty {
                DashEmpty(icon: "sun.max", text: CalendarLink.shared.isOn
                          ? "No meetings on your calendar today. Calls you take are picked up automatically."
                          : "No meetings yet today. Calls are picked up automatically when Zoom, Meet, Teams or Slack use your mic.")
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(slots.enumerated()), id: \.element.id) { i, s in
                            if nowMarkerIndex(slots) == i { nowMarker }
                            slotRow(s)
                        }
                        if nowMarkerIndex(slots) == slots.count { nowMarker }
                    }
                }
            }
        }
    }

    private func nowMarkerIndex(_ slots: [Slot]) -> Int {
        slots.firstIndex { $0.start > .now } ?? slots.count
    }

    private var nowMarker: some View {
        HStack(spacing: 8) {
            Text(Date().formatted(date: .omitted, time: .shortened)).font(.sMicro).foregroundStyle(Theme.redText).frame(width: 52, alignment: .leading)
            Circle().fill(Theme.red).frame(width: 6, height: 6)
            Rectangle().fill(Theme.red.opacity(0.5)).frame(height: 1)
        }
        .padding(.vertical, 4)
    }

    private func slotRow(_ s: Slot) -> some View {
        let live = s.start <= .now && s.end > .now
        let past = s.end <= .now
        return Button {
            if let m = s.meeting { nav.openMeeting(m.id) } else { nav.go(.meetings) }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Text(s.start.formatted(date: .omitted, time: .shortened)).font(.sCaption).foregroundStyle(Theme.gray)
                    .monospacedDigit().frame(width: 52, alignment: .leading).padding(.top, 2)
                RoundedRectangle(cornerRadius: 2)
                    .fill(live ? Theme.red : (s.meeting != nil ? Theme.accent : Theme.line2))
                    .frame(width: 3, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.title).font(.sBodySStrong).foregroundStyle(past && s.meeting == nil ? Theme.gray : Theme.ink).lineLimit(1)
                    Text(slotStatus(s, live: live, past: past)).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func slotStatus(_ s: Slot, live: Bool, past: Bool) -> String {
        let mins = max(1, Int(s.end.timeIntervalSince(s.start) / 60))
        if let m = s.meeting {
            if m.id == MeetingRecorder.shared.current?.id { return "Recording now" }
            return "\(mins) min · " + statusText(m)
        }
        if live { return "Now · not recording" }
        if past { return "\(mins) min · not recorded" }
        return "\(mins) min · from your calendar"
    }

    private var dueCard: some View {
        DashCard(title: "Due", icon: "checkmark.circle", count: due.count, action: ("All", { nav.go(.tasks) })) {
            if due.isEmpty {
                DashEmpty(icon: "checkmark.seal", text: "Nothing due today. Promises you make in meetings land here with their due date.")
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(due) { t in CommitmentRow(task: t) }
                    }
                }
            }
        }
    }

    // MARK: Row B

    private var toConfirmCard: some View {
        DashCard(title: "To confirm", icon: "tray", count: pending.count + captured.count,
                 subtitle: pending.isEmpty && captured.isEmpty ? nil : "Heard in your meetings. Keep what's right; the rest disappears.") {
            if pending.isEmpty && captured.isEmpty {
                DashEmpty(icon: "tray", text: "All clear. After a meeting, promises you made and decisions taken show up here to check.")
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(pending) { p in pendingRow(p) }
                        ForEach(captured) { d in capturedRow(d) }
                    }
                }
            }
        }
    }

    private func pendingRow(_ p: Commitments.Pending) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark.circle").font(.system(size: 14)).foregroundStyle(Theme.muted).frame(width: 16).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.action.title).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(2)
                Text(["Promise", p.meeting.title, p.action.due.map { "due \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1)
                if let q = p.action.quote, !q.isEmpty {
                    Text("“\(q)”").font(.sCaption).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            Spacer()
            Button("Dismiss") { Commitments.dismiss(p); refresh() }.buttonStyle(.shadowGhostSmall)
            Button("Keep") {
                Commitments.confirm(p, context: context)
                overlay?.showToast("Added to Commitments")
            }
            .buttonStyle(.shadowSecondarySmall)
        }
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func capturedRow(_ d: Decision) -> some View {
        Button { nav.openDecision(d.id) } label: {
            HStack(spacing: 12) {
                Image(systemName: "signpost.right").font(.system(size: 13)).foregroundStyle(Theme.muted).frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.displayTitle).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(1)
                    Text("Decision · \(d.capturedFrom.isEmpty ? "from a meeting" : d.capturedFrom) · check it reads right")
                        .font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    /// Monday to Friday: meetings recorded and commitments done per day.
    private var weekCard: some View {
        let cal = Calendar.current
        let days: [Date] = (0..<5).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
        let meetingsPerDay = days.map { d in meetings.filter { cal.isDate($0.startedAt, inSameDayAs: d) }.count }
        let donePerDay = days.map { d in tasks.filter { $0.completedAt.map { cal.isDate($0, inSameDayAs: d) } ?? false }.count }
        let top = max(1, (meetingsPerDay + donePerDay).max() ?? 1)
        return DashCard(title: "This week", icon: "chart.bar", action: ("Updates", { nav.go(.updates) })) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 16) {
                    legend(Theme.blue, "\(meetingsPerDay.reduce(0, +)) meetings")
                    legend(Theme.accent, "\(donePerDay.reduce(0, +)) done")
                }
                HStack(alignment: .bottom, spacing: 12) {
                    ForEach(0..<days.count, id: \.self) { i in
                        let today = cal.isDateInToday(days[i])
                        VStack(spacing: 8) {
                            HStack(alignment: .bottom, spacing: 3) {
                                bar(meetingsPerDay[i], top: top, color: Theme.blue)
                                bar(donePerDay[i], top: top, color: Theme.accent)
                            }
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            Text(days[i].formatted(.dateTime.weekday(.abbreviated)))
                                .font(today ? .sCaptionStrong : .sCaption)
                                .foregroundStyle(today ? Theme.ink : Theme.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(days[i].formatted(.dateTime.weekday(.wide))): \(meetingsPerDay[i]) meetings, \(donePerDay[i]) done")
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func bar(_ value: Int, top: Int, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(value == 0 ? Theme.line : color)
            .frame(width: 12, height: max(4, CGFloat(value) / CGFloat(top) * 150))
            .help("\(value)")
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(text).font(.sCaption).foregroundStyle(Theme.gray)
        }
    }

    // MARK: Row C

    private var reviewsCard: some View {
        DashCard(title: "Reviews due", icon: "arrow.clockwise", count: reviews.count, action: ("Decisions", { nav.go(.decisions) })) {
            if reviews.isEmpty {
                DashEmpty(icon: "checkmark.seal", text: "No decisions are due for review. Give a decision a review date to check it still holds.")
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(reviews) { d in
                            decisionRow(d, trailing: d.reviewDate.map { $0 < .now ? "Overdue" : $0.formatted(.dateTime.day().month(.abbreviated)) } ?? "",
                                        alert: (d.reviewDate ?? .distantFuture) < .now)
                        }
                    }
                }
            }
        }
    }

    private var recentDecisionsCard: some View {
        DashCard(title: "Recent decisions", icon: "signpost.right", action: ("All", { nav.go(.decisions) })) {
            if recentDecisions.isEmpty {
                DashEmpty(icon: "signpost.right", text: "Decisions from your meetings appear here, each with the quote that proves it.")
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(recentDecisions) { d in
                            decisionRow(d, trailing: d.decidedAt.formatted(.dateTime.day().month(.abbreviated)), alert: false,
                                        source: decisionSource(d))
                        }
                    }
                }
            }
        }
    }

    private func decisionSource(_ d: Decision) -> String? {
        if let id = d.meetingID, let m = meetings.first(where: { $0.id == id }) { return m.title.isEmpty ? "Meeting" : m.title }
        return d.capturedFrom.isEmpty ? nil : d.capturedFrom
    }

    private func decisionRow(_ d: Decision, trailing: String, alert: Bool, source: String? = nil) -> some View {
        Button { nav.openDecision(d.id) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(d.displayTitle).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(1)
                    Text([d.displayID, source].compactMap { $0 }.joined(separator: " · ")).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(trailing).font(.sCaption).foregroundStyle(alert ? Theme.redText : Theme.gray)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private var recentMeetingsCard: some View {
        DashCard(title: "Recent meetings", icon: "waveform", action: ("All", { nav.go(.meetings) })) {
            if recent.isEmpty {
                DashEmpty(icon: "waveform", text: "Your recorded meetings appear here with their notes.")
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(recent) { m in
                            Button { nav.openMeeting(m.id) } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(m.title.isEmpty ? "Meeting" : m.title).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(1)
                                        Text(statusText(m)).font(.sCaption).foregroundStyle(m.notes == nil ? Theme.orange : Theme.gray).lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Text(m.startedAt.formatted(.relative(presentation: .named))).font(.sCaption).foregroundStyle(Theme.muted)
                                }
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                        }
                    }
                }
            }
        }
    }

    private func statusText(_ m: Meeting) -> String {
        switch m.status {
        case "transcribing": return "Transcribing…"
        case "writing": return "Writing notes…"
        default:
            guard let n = m.notes else { return "No notes yet" }
            let mine = n.actions.filter(Commitments.isMine).count
            return "Notes ready" + (mine > 0 ? " · \(mine) promise\(mine == 1 ? "" : "s")" : "")
        }
    }

    /// Dismissing changes UserDefaults, not the store, so nudge the view.
    @State private var refreshTick = 0
    private func refresh() { refreshTick += 1 }
}

// MARK: - Dashboard pieces

/// A clickable number at the top of Today.
struct DashStat: View {
    var icon: String
    var label: String
    var value: Int
    var detail: String
    var tint: Color
    var alert: Bool
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(alert ? Theme.accentText : Theme.gray)
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(alert ? Theme.accentSoft : Theme.soft))
                    Text(label).font(.sBodySStrong).foregroundStyle(Theme.gray)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                        .opacity(hover ? 1 : 0)
                }
                Text("\(value)").font(.system(size: 30, weight: .semibold)).foregroundStyle(tint).monospacedDigit()
                Text(detail).font(.sCaption).foregroundStyle(alert && tint != Theme.ink ? tint : Theme.gray).lineLimit(1)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover ? Theme.soft : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("\(label): \(value). \(detail)")
    }
}

/// Fixed-height dashboard card: label row with an optional count badge and link, then content that
/// fills the rest (lists scroll inside).
struct DashCard<Content: View>: View {
    var title: String
    var icon: String
    var count: Int? = nil
    var subtitle: String? = nil
    var action: (String, () -> Void)? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Theme.gray)
                Text(title.uppercased()).font(.sLabel).foregroundStyle(Theme.gray)
                if let count, count > 0 {
                    Text("\(count)").font(.sCaptionStrong).foregroundStyle(Theme.bg)
                        .padding(.horizontal, 6).frame(minWidth: 18, minHeight: 18)
                        .background(Capsule().fill(Theme.ink))
                }
                Spacer()
                if let action {
                    Button(action: action.1) {
                        HStack(spacing: 4) {
                            Text(action.0).font(.sCaption)
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(Theme.gray)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if let subtitle { Text(subtitle).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2) }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

/// Empty state inside a dashboard card: a soft icon and one line, centred.
struct DashEmpty: View {
    var icon: String
    var text: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Theme.muted)
                .frame(width: 40, height: 40).background(Circle().fill(Theme.soft))
            Text(text).font(.sCaption).foregroundStyle(Theme.gray).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 260)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Shared pieces

/// Card used on Today: label row, optional one-line explanation, content.
struct TodayCard<Content: View>: View {
    var title: String
    var icon: String
    var subtitle: String? = nil
    var action: (String, () -> Void)? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 12)).foregroundStyle(Theme.gray)
                Text(title.uppercased()).font(.sLabel).foregroundStyle(Theme.gray)
                Spacer()
                if let action { Button(action.0, action: action.1).buttonStyle(.shadowGhostSmall) }
            }
            if let subtitle { Text(subtitle).font(.sCaption).foregroundStyle(Theme.gray) }
            content
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

struct TodayEmpty: View {
    var text: String
    var body: some View {
        Text(text).font(.sBodyS).foregroundStyle(Theme.gray).fixedSize(horizontal: false, vertical: true)
    }
}

/// One commitment: tick it off, see where it came from, copy it out.
struct CommitmentRow: View {
    @Bindable var task: TaskItem
    var compact = false
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { TaskService.toggleDone(task, context: context) } label: {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15)).foregroundStyle(task.isDone ? Theme.accent : Theme.muted)
            }
            .buttonStyle(.plain)
            .help(task.isDone ? "Mark as not done" : "Mark as done")
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).font(compact ? .sBodyS : .sBodyS).foregroundStyle(task.isDone ? Theme.gray : Theme.ink)
                    .strikethrough(task.isDone).lineLimit(2)
                let meta = [task.sourceTitle.map { s in task.sourceUnit == "Meeting" ? s : s }, dueText].compactMap { $0 }.filter { !$0.isEmpty }
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · ")).font(.sCaption)
                        .foregroundStyle(Commitments.isOverdue(task) ? Theme.redText : Theme.gray).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if hover && !compact {
                Menu {
                    Button("Copy for Jira") { copy(Commitments.jiraText(task), "Copied for Jira") }
                    Button("Copy as Slack message") { copy(Commitments.slackText(task), "Copied for Slack") }
                    Button("Copy as email") { copy(Commitments.emailText(task), "Copied as an email") }
                    MenuDivider()
                    Button("Snooze to tomorrow") { Commitments.snooze(task, days: 1) }
                    Button("Snooze a week") { Commitments.snooze(task, days: 7) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12)).foregroundStyle(Theme.gray)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .help("Copy or snooze")
            }
        }
        .padding(.vertical, compact ? 8 : 12)
        .overlay(alignment: .bottom) { if !compact { Rectangle().fill(Theme.line).frame(height: 1) } }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var dueText: String? {
        guard let d = task.dueDate else { return nil }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "due today" }
        if cal.isDateInTomorrow(d) { return "due tomorrow" }
        if d < cal.startOfDay(for: .now) { return "overdue since \(d.formatted(.dateTime.weekday(.abbreviated)))" }
        return "due \(d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))"
    }

    private func copy(_ text: String, _ toast: String) {
        copyToClipboard(text)
        overlay?.showToast(toast)
    }
}

/// What happened last time in this meeting: decisions, your open promises, open questions.
struct LastTimeBrief: View {
    var meeting: Meeting
    var tasks: [TaskItem]
    var decisions: [Decision]
    var limit = 4
    @State private var nav = AppNav.shared

    private var decided: [Decision] { decisions.filter { $0.meetingID == meeting.id } }
    private var openMine: [TaskItem] { tasks.filter { !$0.isDone && $0.sourceTitle == meeting.title && $0.sourceUnit == "Meeting" } }
    private var questions: [String] { (meeting.notes?.questions ?? []).map(\.text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("LAST TIME · \(meeting.startedAt.formatted(.dateTime.day().month(.abbreviated)).uppercased())")
                .font(.sLabel).foregroundStyle(Theme.gray)
            if decided.isEmpty && openMine.isEmpty && questions.isEmpty {
                Text("No decisions or open promises from last time.").font(.sCaption).foregroundStyle(Theme.gray)
            }
            ForEach(decided.prefix(limit)) { d in
                line(icon: "signpost.right.fill", text: "Decided: \(d.displayTitle)", tint: Theme.ink) { nav.openDecision(d.id) }
            }
            ForEach(openMine.prefix(limit)) { t in
                line(icon: "circle", text: "Your promise: \(t.title)", tint: Commitments.isOverdue(t) ? Theme.redText : Theme.gray) { nav.go(.tasks) }
            }
            ForEach(questions.prefix(2), id: \.self) { q in
                line(icon: "questionmark.circle", text: "Open question: \(q)", tint: Theme.gray) { nav.openMeeting(meeting.id) }
            }
        }
    }

    private func line(icon: String, text: String, tint: Color, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon).font(.system(size: 11)).foregroundStyle(tint).frame(width: 14)
                Text(text).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Shared sheet (used by Notes)

struct TextSheetItem: Identifiable {
    let id = UUID()
    let text: String
}

struct TextResultSheet: View {
    var title: String
    var text: String
    @Environment(\.closeModal) private var dismiss
    @State private var edited = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.sTitleL)
            Text("Built only from your own items. Edit before sharing.").font(.sCaption).foregroundStyle(Theme.gray)
            TextEditor(text: $edited)
                .editorBox(minHeight: 320)
            HStack {
                Spacer()
                Button("Copy") { copyToClipboard(edited) }.buttonStyle(.shadowSecondary)
                Button("Done") { dismiss() }.buttonStyle(.shadowPrimary).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .onAppear { edited = text }
    }
}
