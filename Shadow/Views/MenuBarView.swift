import SwiftUI
import SwiftData
import AppKit
import AVFoundation

/// Keeps the menu bar icon honest: recording, processing, something needs you, or a problem.
@MainActor
@Observable
final class MenuBarStatus {
    static let shared = MenuBarStatus()
    private(set) var needsYou = 0
    private(set) var processing = false
    private(set) var problem = false
    /// Bumped every 30 s so the recording minutes in the menu bar icon move on.
    private(set) var clock = 0
    private var timer: Timer?
    private var clockTimer: Timer?

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
            MainActor.assumeIsolated { MenuBarStatus.shared.refresh() }
        }
        clockTimer?.invalidate()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated {
                if MeetingRecorder.shared.isRecording { MenuBarStatus.shared.clock &+= 1 }
            }
        }
    }

    func refresh() {
        let context = Persistence.container.mainContext
        let meetings = (try? context.fetch(FetchDescriptor<Meeting>())) ?? []
        let tasks = (try? context.fetch(FetchDescriptor<TaskItem>())) ?? []
        let decisions = (try? context.fetch(FetchDescriptor<Decision>())) ?? []
        needsYou = Commitments.pending(meetings).count + tasks.filter(Commitments.isDueSoon).count
            + decisions.filter(\.needsCheck).count + decisions.filter(\.isReviewDue).count
        processing = meetings.contains { $0.status == "transcribing" || $0.status == "writing" }
        problem = !TextInserter.isTrusted || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized
            || { if case .failed = AIRuntime.shared.phase { return true }; return false }()
    }
}

/// The menu bar icon. Menu bar icons are one colour, so state is shown by shape and a short label.
struct MenuBarLabel: View {
    @State private var recorder = MeetingRecorder.shared
    @State private var status = MenuBarStatus.shared

    var body: some View {
        if recorder.isRecording, let start = recorder.startedAt {
            // No live timer here: a menu bar icon is redrawn as an image, and a ticking timer made
            // macOS redraw it non-stop (89% CPU, memory growing by gigabytes) until Shadow froze.
            // Whole minutes, refreshed twice a minute, are enough at a glance.
            let _ = status.clock
            let minutes = max(0, Int(Date().timeIntervalSince(start) / 60))
            HStack(spacing: 4) {
                Image(systemName: recorder.isPaused ? "pause.circle" : "record.circle")
                Text(minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m")
            }
        } else if status.processing {
            Image(systemName: "ellipsis.circle")
        } else if status.problem {
            Image(systemName: "exclamationmark.triangle")
        } else if status.needsYou > 0 {
            HStack(spacing: 2) {
                Image(systemName: "circle.hexagongrid.fill")
                Text("\(status.needsYou)")
            }
        } else {
            Image(systemName: "circle.hexagongrid")
        }
    }
}

/// Shadow's glance view. It changes with the situation; a section with nothing to show is hidden.
struct MenuBarView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.openWindow) private var openWindow
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @Query(sort: \TaskItem.createdAt, order: .reverse) private var tasks: [TaskItem]
    @Query(sort: \Decision.createdAt, order: .reverse) private var decisions: [Decision]
    @State private var recorder = MeetingRecorder.shared
    @State private var runtime = AIRuntime.shared
    @State private var updater = Updater.shared
    @State private var text = ""
    @State private var saved: String?
    @State private var tick = 0
    @FocusState private var focused: Bool

    private var pending: [Commitments.Pending] { Commitments.pending(meetings) }
    private var due: [TaskItem] {
        tasks.filter(Commitments.isDueSoon).sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
    }
    private var captured: [Decision] { decisions.filter(\.needsCheck) }
    private var reviews: [Decision] { decisions.filter(\.isReviewDue) }
    private var justFinished: Meeting? {
        meetings.first { m in
            m.status != "recording" && (m.endedAt ?? m.startedAt) > Date().addingTimeInterval(-3 * 3600)
        }
    }

    var body: some View {
        let _ = tick
        VStack(alignment: .leading, spacing: 16) {
            header
            situation
            quickActions
            captureField
            if !due.isEmpty { dueSection }
            needsYouSection
            endOfDay
            footer
        }
        .padding(16)
        .frame(width: 360)
        .onAppear { MenuBarStatus.shared.refresh() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("shadow.").font(.sBrand).foregroundStyle(Theme.ink)
            Circle().fill(aiColor).frame(width: 7, height: 7)
            Text(aiText).font(.sCaption).foregroundStyle(Theme.gray)
            Spacer()
            if case .available(let v, _) = updater.phase {
                Button { Task { await updater.installUpdate() } } label: {
                    Text("Update to v\(v)").font(.sCaptionStrong).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(Theme.accentSoft))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var aiColor: Color {
        switch runtime.phase {
        case .ready: return Theme.accent
        case .failed: return Theme.red
        default: return Theme.orange
        }
    }

    private var aiText: String {
        if recorder.isRecording { return recorder.isPaused ? "Paused" : "Recording" }
        switch runtime.phase {
        case .ready: return "AI ready"
        case .failed: return "AI stopped"
        default: return "Starting AI…"
        }
    }

    // MARK: Situation card

    @ViewBuilder private var situation: some View {
        if recorder.isRecording {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Circle().fill(recorder.isPaused ? Theme.orange : Theme.red).frame(width: 8, height: 8)
                    Text((recorder.isPaused ? "PAUSED" : "RECORDING") + ((recorder.current?.appName ?? "").isEmpty ? "" : " · \((recorder.current?.appName ?? "").uppercased())"))
                        .font(.sLabel).foregroundStyle(Theme.gray)
                    Spacer()
                    if let start = recorder.startedAt {
                        Text(start, style: .timer).font(.sBodyStrong).monospacedDigit().foregroundStyle(Theme.ink)
                    }
                }
                LevelBars(level: max(recorder.level, recorder.othersLevel), count: 22)
                HStack(spacing: 8) {
                    Button(recorder.isPaused ? "Resume" : "Pause") { recorder.togglePause() }.buttonStyle(.shadowSecondarySmall)
                    Button(recorder.isMuted ? "Unmute" : "Mute") { recorder.toggleMute() }.buttonStyle(.shadowSecondarySmall)
                    Button("Mark") { recorder.addBookmark() }.buttonStyle(.shadowSecondarySmall)
                    Spacer()
                    Button("Stop") { Task { await recorder.stop() } }
                        .buttonStyle(ShadowButtonStyle(kind: .danger, small: true))
                }
                Button("Let people know you're taking notes") {
                    copyToClipboard(RecordingEtiquette.consentLine)
                    saved = "Consent line copied. Paste it in the meeting chat."
                }
                .buttonStyle(.shadowGhostSmall)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).stroke(Theme.red.opacity(0.5), lineWidth: 1.5))
        } else if let m = justFinished, m.notes != nil {
            let mine = (m.notes?.actions ?? []).filter { Commitments.isMine($0) && $0.taskID == nil }.count
            situationCard(label: "NOTES READY", title: m.title.isEmpty ? "Meeting" : m.title,
                          line: mine > 0 ? "\(mine) promise\(mine == 1 ? "" : "s") to confirm" : "Summary, decisions and actions are ready",
                          button: "Review") { open(.today) }
        } else if let m = justFinished, m.status == "transcribing" || m.status == "writing" {
            situationCard(label: "WRITING NOTES", title: m.title.isEmpty ? "Meeting" : m.title,
                          line: m.statusDetail.isEmpty ? "On this Mac. You'll get a notification when it's done." : m.statusDetail,
                          button: nil) {}
        } else if let next = NextMeeting.find(meetings) {
            VStack(alignment: .leading, spacing: 8) {
                Text(next.fromCalendar ? "NEXT MEETING" : "LIKELY NEXT").font(.sLabel).foregroundStyle(Theme.gray)
                Text("\(next.title) · \(next.shortWhen)")
                    .font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                if let last = next.last {
                    LastTimeBrief(meeting: last, tasks: tasks, decisions: decisions, limit: 2)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
        } else {
            situationCard(label: "TODAY", title: todayLine, line: "Meetings are picked up automatically. No bot joins.", button: nil) {}
        }
    }

    private var todayLine: String {
        let cal = Calendar.current
        let held = meetings.filter { cal.isDateInToday($0.startedAt) && !$0.isDemo }
        let minutes = held.reduce(0) { $0 + Int((($1.endedAt ?? $1.startedAt).timeIntervalSince($1.startedAt)) / 60) }
        let doneToday = tasks.filter { $0.isDone && cal.isDateInToday($0.completedAt ?? .distantPast) }.count
        return "\(held.count) meeting\(held.count == 1 ? "" : "s") · \(minutes / 60)h \(minutes % 60)m · \(doneToday) done"
    }

    private func situationCard(label: String, title: String, line: String, button: String?, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.sLabel).foregroundStyle(Theme.gray)
                Text(title).font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                Text(line).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2)
            }
            Spacer()
            if let button { Button(button, action: action).buttonStyle(.shadowSecondarySmall) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.soft))
    }

    // MARK: Quick actions

    private var quickActions: some View {
        HStack(spacing: 8) {
            if !recorder.isRecording {
                action("Record", "⌃⌥M", icon: "record.circle") { Task { await recorder.start() } }
            }
            action("Dictate", "⌥Space", icon: "mic") {
                // Give the keyboard back to the app you were in, then listen.
                NSApp.keyWindow?.orderOut(nil)
                NSApp.deactivate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { DictationController.shared.toggle() }
            }
            action("Capture", "⌃⌥N", icon: "bolt") {
                NSApp.keyWindow?.orderOut(nil)
                FloatingPanels.shared.toggleQuickCapture()
            }
            action("Ask", "⌘K", icon: "sparkle.magnifyingglass") {
                open(nil)
                AppNav.shared.showPalette = true
            }
        }
    }

    private func action(_ title: String, _ key: String, icon: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 14)).foregroundStyle(Theme.ink)
                Text(title).font(.sCaptionStrong).foregroundStyle(Theme.ink)
                Text(key).font(.sMicro).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity).frame(height: 64)
            .background(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    // MARK: Capture

    private var captureField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField("Capture a promise, decision or note…", text: $text)
                    .textFieldStyle(.plain).font(.sBodyS)
                    .focused($focused)
                    .onSubmit(save)
                if !text.isEmpty {
                    Text(CaptureKind.guess(text).rawValue).font(.sCaptionStrong).foregroundStyle(Theme.gray)
                        .padding(.horizontal, 8).frame(height: 20).background(Capsule().fill(Theme.soft))
                }
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
            if let saved { Text(saved).font(.sCaption).foregroundStyle(Theme.accentText) }
        }
    }

    private func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let kind = CaptureKind.guess(t)
        switch kind {
        case .note: context.insert(Note(title: "", body: t, space: .work))
        case .decision:
            let d = Decision(title: t, space: .work)
            d.origin = "capture"; d.needsCheck = true
            context.insert(d)
        case .commitment:
            _ = TaskService.makeTask(from: t, space: .work, origin: "quick", context: context)
        }
        try? context.save()
        text = ""
        saved = "Saved as a \(kind.rawValue.lowercased())."
        MenuBarStatus.shared.refresh()
    }

    // MARK: Due and needs you

    private var dueSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("DUE · \(due.count)").font(.sLabel).foregroundStyle(Theme.gray)
            ForEach(due.prefix(5)) { t in CommitmentRow(task: t, compact: true) }
        }
    }

    @ViewBuilder private var needsYouSection: some View {
        let confirm = pending.count + captured.count
        let permissionOff = !TextInserter.isTrusted || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized
        if confirm > 0 || !reviews.isEmpty || permissionOff {
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(Theme.line).frame(height: 1)
                Text("NEEDS YOU").font(.sLabel).foregroundStyle(Theme.gray)
                if confirm > 0 {
                    needRow("\(confirm) item\(confirm == 1 ? "" : "s") to confirm from meetings", button: "Review") { open(.today) }
                }
                if !reviews.isEmpty {
                    needRow("\(reviews.count) decision\(reviews.count == 1 ? "" : "s") due for review", button: "Open") { open(.decisions) }
                }
                if permissionOff {
                    needRow(!TextInserter.isTrusted ? "Accessibility is off: dictation can't type" : "Microphone is off: meetings can't be recorded",
                            button: "Fix", warn: true) {
                        UserDefaults.standard.set(SettingsView.Section.permissions.rawValue, forKey: "settingsSection")
                        open(.settings)
                    }
                }
            }
        }
    }

    private func needRow(_ text: String, button: String, warn: Bool = false, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            if warn { Circle().fill(Theme.amber).frame(width: 7, height: 7) }
            Text(text).font(.sBodyS).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer()
            Button(button, action: action).buttonStyle(.shadowGhostSmall)
        }
    }

    // MARK: End of day

    @ViewBuilder private var endOfDay: some View {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: .now)
        let friday = cal.component(.weekday, from: .now) == 6
        if (friday && hour >= 15) || hour >= 17 {
            HStack {
                Text(friday ? "Your weekly update is ready" : "Draft today's update").font(.sBodySStrong).foregroundStyle(Theme.ink)
                Spacer()
                Button("Open") { open(.updates) }.buttonStyle(.shadowSecondarySmall)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.soft))
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Open Shadow") { open(nil) }.buttonStyle(.shadowGhostSmall)
            Menu {
                if let until = MeetingRecorder.detectionPausedUntil {
                    Button("Resume detection (paused until \(until.formatted(date: .omitted, time: .shortened)))") {
                        MeetingRecorder.pauseDetection(until: nil); tick += 1
                    }
                } else {
                    Button("Pause for 1 hour") { MeetingRecorder.pauseDetection(until: Date().addingTimeInterval(3600)); tick += 1 }
                    Button("Pause until tomorrow") {
                        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))
                        MeetingRecorder.pauseDetection(until: tomorrow); tick += 1
                    }
                }
            } label: {
                Text(MeetingRecorder.detectionPausedUntil == nil ? "Pause detection" : "Detection paused")
                    .font(.sCaptionStrong).foregroundStyle(Theme.gray)
            }
            Spacer()
            Button { open(.settings) } label: { Image(systemName: "gearshape") }.buttonStyle(.plain).foregroundStyle(Theme.gray)
                .help("Settings")
            Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.shadowGhostSmall)
        }
        .padding(.top, 4)
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1).offset(y: -8) }
    }

    private func open(_ page: SidebarItem?) {
        if let page { AppNav.shared.go(page) }
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// A short, polite line to paste in the meeting chat before recording.
enum RecordingEtiquette {
    static var consentLine: String {
        UserDefaults.standard.string(forKey: "consentLine")
            ?? "Heads up: I'm taking notes with a local app on my Mac (no bot joins, nothing is uploaded). Tell me if you'd rather I didn't."
    }
}
