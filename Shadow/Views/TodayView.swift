import SwiftUI
import SwiftData

/// Today: what needs you now. Likely next meeting with last time's brief, promises due,
/// things to confirm from meetings, and reviews due. Everything else lives on its own page.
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
    private var captured: [Decision] { decisions.filter(\.needsCheck) }
    private var reviews: [Decision] {
        decisions.filter(\.isReviewDue).sorted { ($0.reviewDate ?? .distantFuture) < ($1.reviewDate ?? .distantFuture) }
    }
    private var needsYou: Int { pending.count + due.count + captured.count + reviews.count }
    private var upcoming: UpcomingMeeting? { NextMeeting.find(meetings) }
    private var recent: [Meeting] { Array(meetings.filter { $0.status != "recording" }.prefix(3)) }

    var body: some View {
        let _ = refreshTick
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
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

                HStack(alignment: .top, spacing: 16) {
                    nextMeetingCard
                    dueCard
                }
                .fixedSize(horizontal: false, vertical: true)

                if !pending.isEmpty || !captured.isEmpty { toConfirmCard }
                if !reviews.isEmpty { reviewsCard }
                if !recent.isEmpty { recentCard }
            }
            .pageFrame(PageWidth.standard)
        }
    }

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

    // MARK: Cards

    private var nextMeetingCard: some View {
        TodayCard(title: MeetingRecorder.shared.isRecording ? "In a meeting" : (upcoming?.fromCalendar == true ? "Next meeting" : "Likely next meeting"),
                  icon: "waveform") {
            if MeetingRecorder.shared.isRecording {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Recording now. Notes, your promises and decisions appear here when it ends.")
                        .font(.sBodyS).foregroundStyle(Theme.gray)
                    Button("Open Meetings") { nav.go(.meetings) }.buttonStyle(.shadowSecondarySmall)
                }
            } else if let upcoming {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(upcoming.title).font(.sTitleM).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(upcoming.whenText).font(.sCaption).foregroundStyle(Theme.gray)
                    }
                    if let last = upcoming.last {
                        LastTimeBrief(meeting: last, tasks: tasks, decisions: decisions, limit: 3)
                    } else {
                        Text("No earlier recording of this meeting yet.").font(.sCaption).foregroundStyle(Theme.muted)
                    }
                }
            } else {
                TodayEmpty(text: "After a couple of recordings of the same meeting, Shadow learns when it usually happens and shows last time's decisions and open promises here. You can also turn on the read-only Calendar link in Settings → Meetings.")
            }
        }
    }

    private var dueCard: some View {
        TodayCard(title: due.isEmpty ? "Due" : "Due · \(due.count)", icon: "checkmark.circle", action: ("All commitments", { nav.go(.tasks) })) {
            if due.isEmpty {
                TodayEmpty(text: "Nothing due today. Promises you make in meetings land here with their due date.")
            } else {
                VStack(spacing: 0) {
                    ForEach(due.prefix(6)) { t in CommitmentRow(task: t) }
                }
            }
        }
    }

    private var toConfirmCard: some View {
        TodayCard(title: "To confirm · \(pending.count + captured.count)", icon: "tray",
                  subtitle: "Shadow heard these in your meetings. Keep what's right; the rest disappears.") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(pending.prefix(8)) { p in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "checkmark.circle").font(.system(size: 14)).foregroundStyle(Theme.muted).frame(width: 16).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.action.title).font(.sBodyS).foregroundStyle(Theme.ink)
                            Text(["Promise", p.meeting.title, p.action.due.map { "due \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.sCaption).foregroundStyle(Theme.gray)
                            if let q = p.action.quote, !q.isEmpty {
                                Text("“\(q)”").font(.sCaption).foregroundStyle(Theme.muted).lineLimit(2)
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
                ForEach(captured.prefix(6)) { d in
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
            }
        }
    }

    private var reviewsCard: some View {
        TodayCard(title: "Reviews due · \(reviews.count)", icon: "clock", action: ("All decisions", { nav.go(.decisions) })) {
            VStack(spacing: 0) {
                ForEach(reviews.prefix(5)) { d in
                    Button { nav.openDecision(d.id) } label: {
                        HStack(spacing: 12) {
                            Text(d.displayID).font(.sMono).foregroundStyle(Theme.gray).frame(width: 64, alignment: .leading)
                            Text(d.displayTitle).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(1)
                            Spacer()
                            if let r = d.reviewDate {
                                Text(r < .now ? "Overdue" : r.formatted(.dateTime.day().month(.abbreviated)))
                                    .font(.sCaption).foregroundStyle(r < .now ? Theme.redText : Theme.gray)
                            }
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
                }
            }
        }
    }

    private var recentCard: some View {
        TodayCard(title: "Recent meetings", icon: "waveform", action: ("All meetings", { nav.go(.meetings) })) {
            VStack(spacing: 0) {
                ForEach(recent) { m in
                    Button { nav.openMeeting(m.id) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.title.isEmpty ? "Meeting" : m.title).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(1)
                                Text(m.startedAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                                    .font(.sCaption).foregroundStyle(Theme.gray)
                            }
                            Spacer()
                            Text(statusText(m)).font(.sCaption).foregroundStyle(m.notes == nil ? Theme.orange : Theme.accentText)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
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
