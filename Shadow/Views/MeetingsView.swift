import SwiftUI
import SwiftData
import AVFoundation
import AppKit

struct MeetingsView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \Meeting.startedAt, order: .reverse) private var all: [Meeting]
    @State private var recorder = MeetingRecorder.shared
    @State private var speech = SpeechEngine.shared
    @State private var selectedID: UUID?
    @State private var search = ""

    private var meetings: [Meeting] {
        all.filter { m in
            m.spaceRaw == space.rawValue && m.id != recorder.current?.id &&
            (search.isEmpty || m.title.localizedCaseInsensitiveContains(search) || m.project.localizedCaseInsensitiveContains(search)
             || (m.notes?.summary.localizedCaseInsensitiveContains(search) ?? false))
        }
    }

    private var selected: Meeting? { meetings.first { $0.id == selectedID } ?? meetings.first }

    /// Today · This week · Earlier, newest first.
    private struct MeetingGroup: Identifiable { var id: String; var items: [Meeting] }

    private var groups: [MeetingGroup] {
        let cal = Calendar.current
        let weekStart = cal.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now
        var today: [Meeting] = [], week: [Meeting] = [], earlier: [Meeting] = []
        for m in meetings {
            if cal.isDateInToday(m.startedAt) { today.append(m) }
            else if m.startedAt >= weekStart { week.append(m) }
            else { earlier.append(m) }
        }
        return [MeetingGroup(id: "Today", items: today), MeetingGroup(id: "This week", items: week),
                MeetingGroup(id: "Earlier", items: earlier)].filter { !$0.items.isEmpty }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 330)
            Rectangle().fill(Theme.line).frame(width: 1)
            Group {
                if let current = recorder.current {
                    LiveMeetingView(meeting: current)
                } else if let m = selected {
                    MeetingDetailView(meeting: m)
                        .id(m.id)
                } else {
                    EmptyState(icon: "waveform", title: "No meetings yet",
                               message: "Start a recording, or join a call: Shadow notices when Zoom, Meet, Teams or Slack use your mic and asks if you want notes. No bot joins.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navActions(seed: { search = $0 })
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Meetings").font(.sTitleL)
                        Text("\(meetings.count) recorded").font(.sCaption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if recorder.isRecording {
                        Button { Task { await recorder.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
                            .buttonStyle(ShadowButtonStyle(kind: .danger, small: true))
                    } else {
                        Button { Task { await recorder.start(space: space) } } label: { Label("Record", systemImage: "record.circle") }
                            .buttonStyle(.shadowPrimarySmall)
                    }
                }
                if let err = recorder.lastError {
                    Text(err).font(.sCaption).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                }
                speechStatus
                searchField($search, "Search meetings", width: nil)
            }
            .padding(16)
            Hairline()
            ScrollView {
                LazyVStack(spacing: 8) {
                    if let current = recorder.current {
                        MeetingCard(meeting: current, selected: true, live: true)
                    }
                    if recorder.current == nil && search.isEmpty, let next = NextMeeting.find(all) {
                        UpNextCard(next: next)
                    }
                    ForEach(groups) { group in
                        Text(group.id.uppercased()).font(.sLabel).foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8).padding(.horizontal, 4)
                        ForEach(group.items) { m in
                            MeetingCard(meeting: m, selected: recorder.current == nil && selected?.id == m.id, live: false)
                                .onTapGesture { selectedID = m.id }
                                .shadowContextMenu {
                                    Button(role: .destructive) { delete(m) } label: { Label("Delete meeting", systemImage: "trash") }
                                }
                        }
                    }
                }
                .padding(12)
            }
        }
        .background(Theme.bg)
        .onAppear(perform: takeFocus)
        .onChange(of: AppNav.shared.focusMeetingID) { takeFocus() }
    }

    private func takeFocus() {
        if let id = AppNav.shared.focusMeetingID, all.contains(where: { $0.id == id }) {
            selectedID = id
        }
    }

    @ViewBuilder private var speechStatus: some View {
        switch speech.phase {
        case .downloading(let f):
            ProgressView(value: f) { Text("Downloading the speech model (one time) · \(Int(f * 100))%") }
        case .loading:
            HStack(spacing: 8) { Spinner(size: 12); Text("Loading speech model…").font(.sCaption).foregroundStyle(Theme.gray) }
        case .failed(let m):
            VStack(alignment: .leading, spacing: 8) {
                Text(m).font(.sCaption).foregroundStyle(Theme.amber)
                Button("Try again") { Task { await speech.prepare() } }.buttonStyle(.shadowSecondarySmall)
            }
        default:
            EmptyView()
        }
    }

    private func delete(_ m: Meeting) {
        try? FileManager.default.removeItem(at: m.folder)
        Audit.log(context, kind: "meeting", detail: "Deleted meeting “\(m.title)”", space: m.space)
        context.delete(m)
        try? context.save()
    }
}

/// What's coming up, with last time's decisions and your open promises.
private struct UpNextCard: View {
    var next: UpcomingMeeting
    @Query private var tasks: [TaskItem]
    @Query private var decisions: [Decision]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(next.fromCalendar ? "UP NEXT" : "LIKELY NEXT").font(.sLabel).foregroundStyle(Theme.accentText)
            Text(next.title).font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(2)
            Text(next.whenText).font(.sCaption).foregroundStyle(Theme.gray)
            if let last = next.last {
                Hairline().padding(.vertical, 4)
                LastTimeBrief(meeting: last, tasks: tasks, decisions: decisions, limit: 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accentSoft.opacity(0.5)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

private struct MeetingCard: View {
    let meeting: Meeting
    var selected: Bool
    var live: Bool
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if live {
                    Circle().fill(Theme.red).frame(width: 7, height: 7)
                    Text("Recording").font(.sMicro).foregroundStyle(Theme.redText)
                } else {
                    statusChip
                }
                Spacer()
                Text(meeting.startedAt.formatted(.relative(presentation: .named))).font(.sCaption).foregroundStyle(Theme.muted)
            }
            Text(meeting.title).font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(2)
            if let s = meeting.notes?.summary, !s.isEmpty {
                Text(s).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2)
            }
            HStack(spacing: 8) {
                Label(formatDuration(meeting.duration), systemImage: "clock").font(.sCaption).foregroundStyle(Theme.muted)
                if let n = meeting.notes {
                    if !n.actions.isEmpty { Label("\(n.actions.count)", systemImage: "checklist").font(.sCaption).foregroundStyle(Theme.muted) }
                    if !n.decisions.isEmpty { Label("\(n.decisions.count)", systemImage: "signpost.right").font(.sCaption).foregroundStyle(Theme.muted) }
                }
                if !meeting.project.isEmpty { ProjectChip(name: meeting.project) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Theme.soft2 : (hover ? Theme.soft : Theme.card)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? Theme.line2 : Theme.line, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    @ViewBuilder private var statusChip: some View {
        switch meeting.status {
        case "ready": Pill(text: "Notes ready", color: Theme.accentText)
        case "failed": Pill(text: "Needs attention", color: Theme.redText)
        case "transcribing": Pill(text: "Transcribing", color: Theme.blue)
        case "writing": Pill(text: "Writing notes", color: Theme.purple)
        default: Pill(text: meeting.status.capitalized, color: Theme.gray)
        }
    }
}

// MARK: - Live recording

private struct LiveMeetingView: View {
    @Bindable var meeting: Meeting
    @State private var recorder = MeetingRecorder.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 16) {
                    ZStack {
                        Circle().fill(Theme.redSoft).frame(width: 64, height: 64)
                        Circle().fill(Theme.red).frame(width: 18, height: 18)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Meeting title", text: $meeting.title).textFieldStyle(.plain).font(.sDisplay)
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text("Recording · \(formatClock(Date().timeIntervalSince(recorder.startedAt ?? Date())))\(meeting.appName.isEmpty ? "" : " · \(meeting.appName)")")
                                .font(.sBodyS).foregroundStyle(Theme.gray).monospacedDigit()
                        }
                    }
                    Spacer()
                    Button("Discard") {
                        recorder.discard()
                    }
                    .buttonStyle(.shadowSecondary)
                    Button { Task { await recorder.stop() } } label: { Label("Stop & write notes", systemImage: "stop.fill") }
                        .buttonStyle(.shadowPrimary)
                }
                HStack(spacing: 16) {
                    levelCard(title: recorder.isMuted ? "You (muted)" : "You", level: recorder.level, color: Theme.accent)
                    levelCard(title: meeting.hasSystemAudio ? "Others in the call" : "Others (needs Screen Recording permission)",
                              level: recorder.othersLevel, color: Theme.blue)
                }
                RecordingControls(compact: false)
                HStack(alignment: .top, spacing: 16) {
                    Card("Live transcript", subtitle: "A quick draft while you talk. A more accurate pass runs when the meeting ends.") {
                        LiveTranscriptList(maxHeight: 360)
                    }
                    Card("Your notes", subtitle: "Shadow uses them as context for the notes.") {
                        TextEditor(text: $meeting.userNotes).editorBox(minHeight: 340)
                    }
                    .frame(width: 320)
                }
                HStack(spacing: 12) {
                    Image(systemName: "lock.shield").foregroundStyle(Theme.accentText)
                    Text("Audio is saved only on this Mac and transcribed by Whisper locally. Stops by itself when the call ends.")
                        .font(.sCaption).foregroundStyle(Theme.gray)
                }
            }
            .padding(32)
            .frame(maxWidth: 960, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func levelCard(title: String, level: Float, color: Color) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.sBodySStrong).foregroundStyle(Theme.ink)
            Spacer()
            LevelBars(level: level, color: color, count: 22)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

// MARK: - Detail

@MainActor
@Observable
final class MeetingPlayer {
    private var players: [AVAudioPlayer] = []
    private var timer: Timer?
    var isPlaying = false
    var time: Double = 0
    var duration: Double = 0
    private(set) var video: AVPlayer?
    private var videoOffset: Double = 0

    func load(_ meeting: Meeting) {
        stop()
        players = [meeting.micURL, meeting.systemURL]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .compactMap { try? AVAudioPlayer(contentsOf: $0) }
        players.forEach { $0.prepareToPlay() }
        duration = players.map(\.duration).max() ?? 0
        time = 0
        if meeting.hasVideo, FileManager.default.fileExists(atPath: meeting.videoURL.path) {
            let v = AVPlayer(url: meeting.videoURL)
            v.isMuted = true
            video = v
            videoOffset = meeting.videoOffset
        } else {
            video = nil
        }
    }

    func seek(_ t: Double) {
        time = max(0, min(t, duration))
        if isPlaying { play(from: time) } else { syncVideo(play: false) }
    }

    private func syncVideo(play: Bool) {
        guard let video else { return }
        let vt = max(0, time - videoOffset)
        video.seek(to: CMTime(seconds: vt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if play && time >= videoOffset { video.play() } else { video.pause() }
    }

    func toggle() { isPlaying ? pause() : play(from: time) }

    func play(from t: Double) {
        guard !players.isEmpty else { return }
        let now = players[0].deviceCurrentTime + 0.05
        for p in players {
            p.currentTime = min(t, p.duration)
            p.play(atTime: now)
        }
        time = t
        isPlaying = true
        syncVideo(play: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = self.players.map(\.currentTime).max() ?? 0
                if !self.players.contains(where: \.isPlaying) { self.isPlaying = false; self.timer?.invalidate() }
            }
        }
    }

    func pause() {
        players.forEach { $0.pause() }
        video?.pause()
        isPlaying = false
        timer?.invalidate()
    }

    func stop() {
        players.forEach { $0.stop() }
        video?.pause()
        isPlaying = false
        timer?.invalidate()
    }
}

struct MeetingDetailView: View {
    @Bindable var meeting: Meeting
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query private var tasks: [TaskItem]
    @State private var tab = "Notes"
    @State private var player = MeetingPlayer()
    @State private var transcriptSearch = ""
    @State private var refresh = 0
    @State private var showShare = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    statusBanner
                    switch tab {
                    case "Transcript": transcriptTab
                    case "Slides": slidesTab
                    case "Video": videoTab
                    case "Your notes":
                        Card("Your notes", subtitle: "What you typed during the meeting.") {
                            TextEditor(text: $meeting.userNotes).editorBox(minHeight: 300)
                        }
                    default: notesTab
                    }
                }
                .padding(32)
                .frame(maxWidth: 960, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            if player.duration > 0 {
                Hairline()
                playerBar
            }
        }
        .onAppear {
            player.load(meeting)
            if AppNav.shared.focusMeetingID == meeting.id {
                if let t = AppNav.shared.focusMeetingTime {
                    tab = "Transcript"
                    player.seek(t)
                }
                AppNav.shared.focusMeetingID = nil
                AppNav.shared.focusMeetingTime = nil
            }
        }
        .onDisappear { player.stop() }
        .onChange(of: meeting.status) { player.load(meeting) }
        .shadowSheet(isPresented: $showShare, width: 520) {
            MeetingShareSheet(meeting: meeting) { showShare = false }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Meeting title", text: $meeting.title).textFieldStyle(.plain).font(.sDisplay)
                    HStack(spacing: 12) {
                        Text(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                        Text("·")
                        Text(formatDuration(meeting.duration))
                        if !meeting.appName.isEmpty { Text("·"); Text(meeting.appName) }
                    }
                    .font(.sBodyS).foregroundStyle(Theme.gray)
                }
                Spacer()
                HStack(spacing: 8) {
                    Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    TextField("Project", text: $meeting.project).textFieldStyle(.plain).font(.sBodyS).frame(width: 120)
                }
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bg))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
                Button { showShare = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up").font(.system(size: 11, weight: .semibold))
                        Text("Share").font(.sBodySStrong)
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Share or download notes, transcript, video and slides")
                if meeting.notes != nil { followUpMenu }
                moreMenu
            }
            PillTabs(options: tabs, selection: $tab, title: { $0 }, count: { t in
                switch t {
                case "Transcript": return meeting.transcript.count
                case "Slides": return meeting.slideFiles.count
                default: return nil
                }
            })
        }
        .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 16)
    }

    private var tabs: [String] {
        var t = ["Notes", "Transcript"]
        if meeting.hasVideo && FileManager.default.fileExists(atPath: meeting.videoURL.path) { t.append("Video") }
        if !meeting.slideFiles.isEmpty { t.append("Slides") }
        t.append("Your notes")
        return t
    }

    /// Copies a ready recap (summary, decisions, next steps, open questions) to paste in Slack or email.
    private var followUpMenu: some View {
        Menu {
            Button { copyToClipboard(MeetingFollowUp.text(meeting, style: .slack)) } label: { Label("Recap for Slack", systemImage: "number") }
            Button { copyToClipboard(MeetingFollowUp.text(meeting, style: .email)) } label: { Label("Recap for email", systemImage: "envelope") }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "paperplane").font(.system(size: 11, weight: .semibold))
                Text("Follow up").font(.sBodySStrong)
            }
            .foregroundStyle(Theme.bg)
            .padding(.horizontal, 12).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.ink))
        }
        .help("Copy a recap to send after the meeting")
    }

    private var moreMenu: some View {
        Menu {
            Button { Task { await MeetingProcessor.rewriteNotes(meeting, context: context) } } label: { Label("Write notes again", systemImage: "sparkles") }
                .disabled(meeting.transcript.isEmpty || meeting.isBusy)
            Button { Task { await MeetingProcessor.process(meeting, context: context) } } label: { Label("Transcribe again", systemImage: "waveform") }
                .disabled(meeting.isBusy)
            MenuDivider()
            Button { copyToClipboard(notesMarkdown) } label: { Label("Copy notes", systemImage: "doc.on.doc") }
            Button { copyToClipboard(meeting.transcriptText) } label: { Label("Copy transcript", systemImage: "text.quote") }
            Button { exportPDF() } label: { Label("Evidence pack (PDF)", systemImage: "doc.richtext") }
            Button { showShare = true } label: { Label("Share or download…", systemImage: "square.and.arrow.up") }
            Button { revealRecording() } label: { Label("Show recording in Finder", systemImage: "folder") }
            MenuDivider()
            Button(role: .destructive) {
                overlay?.confirm("Delete this meeting?", message: "The recording, transcript and notes are removed from this Mac.", confirmTitle: "Delete", destructive: true) {
                    try? FileManager.default.removeItem(at: meeting.folder)
                    context.delete(meeting)
                    try? context.save()
                }
            } label: { Label("Delete meeting", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
        }
    }

    @ViewBuilder private var statusBanner: some View {
        if meeting.isBusy {
            HStack(spacing: 12) {
                Spinner(size: 16, color: Theme.accentText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(meeting.status == "writing" ? "Writing notes" : "Transcribing").font(.sBodyStrong)
                    Text(meeting.statusDetail.isEmpty ? "This runs on your Mac and can take a few minutes for long calls." : meeting.statusDetail)
                        .font(.sCaption).foregroundStyle(Theme.gray)
                }
                Spacer()
                if let f = SpeechEngine.shared.downloadFraction {
                    Text("Speech model \(Int(f * 100))%").font(.sCaption).foregroundStyle(Theme.gray)
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.accentSoft))
        } else if meeting.status == "failed" {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
                Text(meeting.statusDetail).font(.sBodyS).foregroundStyle(Theme.ink)
                Spacer()
                Button("Try again") { Task { await MeetingProcessor.process(meeting, context: context) } }.buttonStyle(.shadowSecondarySmall)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.amberSoft))
        } else if !meeting.statusDetail.isEmpty {
            Text(meeting.statusDetail).font(.sBodyS).foregroundStyle(Theme.gray)
        }
    }

    // MARK: Notes tab

    @ViewBuilder private var notesTab: some View {
        let _ = refresh
        if let n = meeting.notes {
            if !n.summary.isEmpty {
                Card("Summary") {
                    Text(n.summary).font(.sBody).foregroundStyle(Theme.ink).textSelection(.enabled).lineSpacing(3)
                }
            }
            let mine = n.actions.filter { Commitments.isMine($0) }
            let others = n.actions.filter { !Commitments.isMine($0) }
            if !mine.isEmpty {
                Card("Your commitments", subtitle: "Promises Shadow heard you make. Keep the real ones; they land in Commitments with their due date.") {
                    VStack(spacing: 12) {
                        ForEach(mine) { a in actionRow(a, mine: true) }
                    }
                }
            }
            if !others.isEmpty {
                Card("Other people’s actions", subtitle: "For the recap. Add one to Commitments if you’re following it up.") {
                    VStack(spacing: 12) {
                        ForEach(others) { a in actionRow(a, mine: false) }
                    }
                }
            }
            if !n.decisions.isEmpty {
                Card("Decisions", subtitle: "Save a decision to keep it with its evidence.") {
                    VStack(spacing: 12) {
                        ForEach(n.decisions) { d in
                            itemRow(d) {
                                if d.savedID != nil {
                                    Pill(text: "Saved", color: Theme.accentText)
                                } else {
                                    Button("Save as decision") { saveDecision(d) }.buttonStyle(.shadowSecondarySmall)
                                }
                            }
                        }
                    }
                }
            }
            if !n.points.isEmpty {
                Card("Key points") {
                    VStack(spacing: 12) { ForEach(n.points) { p in itemRow(p) { EmptyView() } } }
                }
            }
            if !n.questions.isEmpty {
                Card("Open questions") {
                    VStack(spacing: 12) { ForEach(n.questions) { q in itemRow(q) { EmptyView() } } }
                }
            }
            Text("Written by \(n.model) on this Mac · \(n.createdAt.formatted(date: .abbreviated, time: .shortened)). Quotes are checked word for word against the transcript.")
                .font(.sCaption).foregroundStyle(Theme.muted)
        } else if !meeting.isBusy {
            EmptyState(icon: "text.badge.star", title: "No notes yet",
                       message: meeting.transcript.isEmpty ? "There’s no transcript for this meeting." : "Write notes from the transcript.")
                .frame(height: 260)
            if !meeting.transcript.isEmpty {
                Button { Task { await MeetingProcessor.rewriteNotes(meeting, context: context) } } label: { Label("Write notes", systemImage: "sparkles") }
                    .buttonStyle(.shadowPrimary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func itemRow<Trailing: View>(_ item: MeetingItem, @ViewBuilder trailing: () -> Trailing) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Circle().fill(Theme.line2).frame(width: 6, height: 6).padding(.top, 8)
                Text(item.text).font(.sBody).foregroundStyle(Theme.ink).textSelection(.enabled)
                Spacer(minLength: 8)
                trailing()
            }
            if let q = item.quote { quoteLine(q, time: item.time, verified: item.verified) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actionRow(_ a: MeetingAction, mine: Bool) -> some View {
        let added = a.taskID.flatMap { id in tasks.first { $0.id == id } }
        let dismissed = Commitments.dismissed.contains(a.id.uuidString)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: added?.isDone == true ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(added?.isDone == true ? Theme.accent : Theme.line2).padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(a.title).font(.sBodyStrong).foregroundStyle(Theme.ink)
                    HStack(spacing: 8) {
                        if let o = a.owner { Label(o, systemImage: "person").font(.sCaption).foregroundStyle(Theme.gray) }
                        if let d = a.due { Label(d, systemImage: "calendar").font(.sCaption).foregroundStyle(Theme.gray) }
                    }
                }
                Spacer(minLength: 8)
                if added != nil {
                    Pill(text: "In Commitments", color: Theme.accentText)
                } else if mine && dismissed {
                    Button("Not mine · undo") { Commitments.dismissed.remove(a.id.uuidString); refresh += 1 }.buttonStyle(.shadowGhostSmall)
                } else if mine {
                    HStack(spacing: 8) {
                        Button("Not mine") { Commitments.dismissed.insert(a.id.uuidString); refresh += 1 }.buttonStyle(.shadowGhostSmall)
                        Button { keep(a) } label: { Label("Keep", systemImage: "checkmark") }.buttonStyle(.shadowPrimarySmall)
                    }
                } else {
                    Button { keep(a) } label: { Label("Add", systemImage: "plus") }.buttonStyle(.shadowSecondarySmall)
                }
            }
            if let q = a.quote { quoteLine(q, time: a.time, verified: a.verified) }
        }
    }

    private func quoteLine(_ q: String, time: Double?, verified: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2).fill(verified ? Theme.accent : Theme.orange).frame(width: 3)
            VStack(alignment: .leading, spacing: 8) {
                Text("“\(q)”").font(.sBodyS).foregroundStyle(Theme.gray).textSelection(.enabled)
                HStack(spacing: 8) {
                    if let time {
                        Button { player.play(from: max(0, time - 1)) } label: {
                            Label(formatClock(time), systemImage: "play.fill").font(.sCaptionStrong).foregroundStyle(Theme.blue)
                        }
                        .buttonStyle(.plain)
                        .help("Play from here")
                    }
                    VerifiedBadge(verified: verified)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.soft))
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Transcript tab

    private var speakers: [String] { Array(Set(meeting.transcript.map(\.speaker))).sorted() }

    private var transcriptTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                searchField($transcriptSearch, "Search transcript")
                Spacer()
                ForEach(speakers, id: \.self) { s in
                    Menu {
                        Button { rename(s) } label: { Label("Rename “\(s)”…", systemImage: "pencil") }
                    } label: {
                        DotLabel(text: s, color: speakerColor(s))
                    }
                }
            }
            if meeting.transcript.isEmpty {
                Text(meeting.isBusy ? "The transcript appears here when it’s ready." : "No speech was found.")
                    .font(.sBodyS).foregroundStyle(Theme.gray)
            }
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(meeting.transcript.filter { transcriptSearch.isEmpty || $0.text.localizedCaseInsensitiveContains(transcriptSearch) }) { line in
                    HStack(alignment: .top, spacing: 12) {
                        Button { player.play(from: line.start) } label: {
                            Text(formatClock(line.start)).font(.sMono).foregroundStyle(Theme.blue).frame(width: 52, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        Text(line.speaker).font(.sCaptionStrong).foregroundStyle(speakerColor(line.speaker)).frame(width: 74, alignment: .leading)
                        Text(line.text).font(.sBody).foregroundStyle(Theme.ink).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 6).padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(isCurrent(line) ? Theme.accentSoft : .clear))
                }
            }
        }
    }

    private func isCurrent(_ line: TranscriptLine) -> Bool {
        player.isPlaying && player.time >= line.start && player.time < max(line.end, line.start + 1)
    }

    private func speakerColor(_ s: String) -> Color { s == (meeting.speakerNames.first ?? "You") || s == "You" ? Theme.accentText : (s == "Others" ? Theme.blue : projectColor(s)) }

    private func rename(_ old: String) {
        let id = UUID()
        overlay?.present(id: id, width: 420) {
            RenameSpeakerDialog(initial: old) { name in
                var lines = meeting.transcript
                for i in lines.indices where lines[i].speaker == old { lines[i].speaker = name }
                meeting.transcript = lines
                if old == "You" || meeting.speakerNames.first == old { meeting.speakerNames = [name] }
                try? context.save()
                overlay?.dismissModal(id)
            }
        }
    }

    // MARK: Video tab

    private var videoTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let v = player.video {
                VideoSurface(player: v)
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.black))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(alignment: .center) {
                        if !player.isPlaying {
                            Button { player.toggle() } label: {
                                Image(systemName: "play.fill").font(.system(size: 22)).foregroundStyle(.white)
                                    .frame(width: 64, height: 64).background(Circle().fill(Color.black.opacity(0.45)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                HStack {
                    Text("Plays in sync with the audio and transcript. Use the bar below to move around.").font(.sCaption).foregroundStyle(Theme.muted)
                    Spacer()
                    Button { NSWorkspace.shared.activateFileViewerSelecting([meeting.videoURL]) } label: { Label("Show file", systemImage: "folder") }
                        .buttonStyle(.shadowGhostSmall)
                }
            } else {
                Text("No video for this meeting.").font(.sBodyS).foregroundStyle(Theme.gray)
            }
        }
    }

    // MARK: Slides tab

    private var slidesTab: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16)], spacing: 16) {
            ForEach(Array(meeting.slideFiles.enumerated()), id: \.offset) { index, name in
                let url = meeting.folder.appendingPathComponent("slides").appendingPathComponent(name)
                VStack(alignment: .leading, spacing: 8) {
                    if let image = NSImage(contentsOf: url) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    Text("Slide \(index + 1)").font(.sCaptionStrong).foregroundStyle(Theme.gray)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
                .onTapGesture {
                    let text = index < meeting.slideText.count ? meeting.slideText[index] : ""
                    overlay?.present(width: 980) {
                        DialogFrame(title: "Slide \(index + 1)") {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 16) {
                                    if let image = NSImage(contentsOf: url) {
                                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 12))
                                    }
                                    if !text.isEmpty {
                                        Text(text).font(.sBodyS).foregroundStyle(Theme.gray).textSelection(.enabled)
                                    }
                                }
                                .padding(.horizontal, 24).padding(.bottom, 24)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Player

    private var playerBar: some View {
        HStack(spacing: 16) {
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 12))
                    .foregroundStyle(Theme.bg).frame(width: 32, height: 32).background(Circle().fill(Theme.ink))
            }
            .buttonStyle(.plain)
            Text(formatClock(player.time)).font(.sMono).foregroundStyle(Theme.gray).frame(width: 52)
            ScrubBar(value: player.duration > 0 ? player.time / player.duration : 0) { f in
                player.play(from: f * player.duration)
            }
            Text(formatClock(player.duration)).font(.sMono).foregroundStyle(Theme.gray).frame(width: 52)
        }
        .padding(.horizontal, 24)
        .frame(height: 60)
        .background(Theme.bg)
    }

    // MARK: Actions

    private func keep(_ a: MeetingAction) {
        Commitments.confirm(Commitments.Pending(action: a, meeting: meeting), context: context)
        refresh += 1
    }

    private func addAction(_ a: MeetingAction) {
        guard var notes = meeting.notes, let i = notes.actions.firstIndex(where: { $0.id == a.id }) else { return }
        let task = MeetingProcessor.addAction(a, from: meeting, context: context)
        notes.actions[i].taskID = task.id
        meeting.notes = notes
        try? context.save()
        overlay?.showToast("Added to Tasks")
    }

    private func saveDecision(_ item: MeetingItem) {
        guard var notes = meeting.notes, let i = notes.decisions.firstIndex(where: { $0.id == item.id }) else { return }
        let d = Decision(title: item.text, space: meeting.space)
        d.number = Decision.nextNumber(in: context)
        d.outcome = item.text
        d.decidedAt = meeting.startedAt.addingTimeInterval(item.time ?? 0)
        d.project = meeting.project
        d.origin = "meeting"
        d.meetingID = meeting.id
        d.capturedFrom = meeting.title
        let speaker = item.time.flatMap { t in meeting.transcript.min { abs($0.start - t) < abs($1.start - t) }?.speaker }
        if let q = item.quote {
            d.evidence = [EvidenceLink(kind: "meeting", sourceID: meeting.id, sourceTitle: meeting.title, quote: q,
                                       location: item.time.map { formatClock($0) } ?? "", verified: item.verified,
                                       speaker: speaker, time: item.time, field: "statement")]
        }
        d.log(DecisionChange(kind: "capture", text: "Saved from “\(meeting.title)”"))
        context.insert(d)
        notes.decisions[i].savedID = d.id
        meeting.notes = notes
        Audit.log(context, kind: "decision", detail: "Saved decision “\(d.title)” from meeting “\(meeting.title)”", space: meeting.space)
        try? context.save()
        overlay?.showToast("Saved to Decisions")
    }

    /// Selects the one playable file (video + audio together), making it first if needed.
    private func revealRecording() {
        if let file = MeetingExport.recordingFile(meeting.folder) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
            return
        }
        overlay?.showToast("Putting the video and audio together…")
        let folder = meeting.folder, video = meeting.hasVideo, offset = meeting.videoOffset
        Task {
            if let file = try? await MeetingExport.makeCombined(folder: folder, hasVideo: video, videoOffset: offset) {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            } else {
                FileStore.revealInFinder(folder)
            }
        }
    }

    private func exportPDF() {
        do {
            let url = try EvidencePack.meeting(meeting)
            NSWorkspace.shared.open(url)
        } catch {
            overlay?.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private var notesMarkdown: String { MeetingExport.notesMarkdown(meeting) }

}

private struct RenameSpeakerDialog: View {
    var initial: String
    var onSave: (String) -> Void
    @State private var name = ""

    var body: some View {
        DialogFrame(title: "Rename speaker", subtitle: "Changes every line by “\(initial)” in this meeting.") {
            VStack(alignment: .leading, spacing: 16) {
                TextField("Name", text: $name).textFieldStyle(.shadow).onSubmit(save)
                HStack {
                    Spacer()
                    Button("Save", action: save).buttonStyle(.shadowPrimary).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .onAppear { name = initial }
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { onSave(n) }
    }
}

/// Click-or-drag progress bar for audio.
struct ScrubBar: View {
    var value: Double
    var onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.soft2).frame(height: 6)
                Capsule().fill(Theme.accent).frame(width: max(6, geo.size.width * min(max(value, 0), 1)), height: 6)
                Circle().fill(Theme.ink).frame(width: 12, height: 12)
                    .offset(x: max(0, geo.size.width * min(max(value, 0), 1) - 6))
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { g in
                onSeek(min(max(0, g.location.x / max(geo.size.width, 1)), 1))
            })
        }
        .frame(height: 20)
    }
}


/// Shows an AVPlayer without the system controls (Shadow draws its own).
struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView.layer as? AVPlayerLayer)?.player = player
    }
}

// MARK: - Share & download

/// Pick what to send (notes, transcript, video with audio, slides, evidence pack), then share it
/// through macOS (AirDrop, Mail, Messages, Slack…) or save it to a folder.
struct MeetingShareSheet: View {
    let meeting: Meeting
    var close: () -> Void
    @Environment(\.overlay) private var overlay
    @State private var parts: Set<MeetingExport.Part> = [.notes, .transcript, .recording]
    @State private var busy: String?

    private var available: [MeetingExport.Part] {
        MeetingExport.Part.allCases.filter { p in
            switch p {
            case .notes: return true
            case .transcript: return !meeting.transcript.isEmpty
            case .recording: return hasRecording
            case .slides: return !meeting.slideFiles.isEmpty
            case .evidence: return meeting.notes != nil
            }
        }
    }

    private var hasRecording: Bool {
        let fm = FileManager.default
        return MeetingExport.recordingFile(meeting.folder) != nil
            || fm.fileExists(atPath: meeting.micURL.path) || fm.fileExists(atPath: meeting.systemURL.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Share or download").font(.sTitleL).foregroundStyle(Theme.ink)
                Text(meeting.title.isEmpty ? "Meeting" : meeting.title).font(.sBodyS).foregroundStyle(Theme.gray).lineLimit(1)
            }
            VStack(spacing: 0) {
                ForEach(available) { p in
                    Button { toggle(p) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: parts.contains(p) ? "checkmark.square.fill" : "square")
                                .font(.system(size: 15)).foregroundStyle(parts.contains(p) ? Theme.accentText : Theme.muted)
                            Image(systemName: icon(p)).font(.system(size: 13)).foregroundStyle(Theme.gray).frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title(p)).font(.sBodySStrong).foregroundStyle(Theme.ink)
                                Text(detail(p)).font(.sCaption).foregroundStyle(Theme.gray)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if p != available.last { Hairline() }
                }
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))

            Text("Meetings often hold confidential work. Share only with people who were there or should see it.")
                .font(.sCaption).foregroundStyle(Theme.muted)

            HStack(spacing: 8) {
                if let busy {
                    Spinner(size: 12)
                    Text(busy).font(.sCaption).foregroundStyle(Theme.gray)
                }
                Spacer()
                Button("Cancel", action: close).buttonStyle(.shadowGhostSmall)
                Button { Task { await download() } } label: { Label("Download…", systemImage: "arrow.down.to.line") }
                    .buttonStyle(.shadowSecondarySmall)
                    .disabled(parts.isEmpty || busy != nil)
                Button { Task { await share() } } label: { Label("Share…", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.shadowPrimarySmall)
                    .disabled(parts.isEmpty || busy != nil)
            }
        }
        .padding(24)
    }

    private func toggle(_ p: MeetingExport.Part) {
        if parts.contains(p) { parts.remove(p) } else { parts.insert(p) }
    }

    private func icon(_ p: MeetingExport.Part) -> String {
        switch p {
        case .notes: return "text.badge.star"
        case .transcript: return "text.quote"
        case .recording: return meeting.hasVideo ? "video" : "waveform"
        case .slides: return "rectangle.on.rectangle"
        case .evidence: return "doc.richtext"
        }
    }

    private func title(_ p: MeetingExport.Part) -> String {
        switch p {
        case .notes: return "Notes"
        case .transcript: return "Transcript"
        case .recording: return meeting.hasVideo ? "Video with audio" : "Audio"
        case .slides: return "Slides"
        case .evidence: return "Evidence pack"
        }
    }

    private func detail(_ p: MeetingExport.Part) -> String {
        switch p {
        case .notes: return "Summary, decisions, action items and open questions (Markdown)"
        case .transcript: return "Who said what, with times (text)"
        case .recording: return meeting.hasVideo ? "One MP4 with the screen and everyone's voices" : "One M4A with everyone's voices"
        case .slides: return "\(meeting.slideFiles.count) slide\(meeting.slideFiles.count == 1 ? "" : "s") captured during the call (PNG)"
        case .evidence: return "PDF with notes and the quotes that back them"
        }
    }

    private func share() async {
        busy = "Preparing files…"
        defer { busy = nil }
        do {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Shadow-share-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            let result = try await MeetingExport.write(meeting, parts: parts, into: temp) { busy = $0 }
            close()
            SharePicker.show(result.files)
        } catch {
            overlay?.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }

    private func download() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save here"
        panel.message = "Shadow puts the files in a new folder named after the meeting."
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        busy = "Saving…"
        defer { busy = nil }
        do {
            let result = try await MeetingExport.write(meeting, parts: parts, into: dir) { busy = $0 }
            close()
            NSWorkspace.shared.activateFileViewerSelecting([result.folder])
            overlay?.showToast("Saved to \(dir.lastPathComponent)")
        } catch {
            overlay?.showToast(error.localizedDescription, icon: "exclamationmark.triangle.fill")
        }
    }
}
