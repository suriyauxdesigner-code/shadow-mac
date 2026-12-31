import SwiftUI
import SwiftData

/// Home extras: today's meetings and Figma time (suggestions you can add to the log).
struct TodayExtras: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query(sort: \Meeting.startedAt, order: .reverse) private var meetings: [Meeting]
    @Query private var sessions: [WorkSession]
    @Query private var days: [DayEntry]
    @AppStorage("figmaHelper") private var figmaOn = false
    @State private var recorder = MeetingRecorder.shared

    private var todays: [Meeting] {
        meetings.filter { $0.spaceRaw == space.rawValue && Calendar.current.isDateInToday($0.startedAt) }
    }

    var body: some View {
        VStack(spacing: 20) {
            Card("Meetings today", trailing: {
                if !recorder.isRecording {
                    Button { Task { await recorder.start(space: space) } } label: { Label("Record", systemImage: "record.circle") }
                        .buttonStyle(.shadowSecondarySmall)
                }
            }) {
                if todays.isEmpty && !recorder.isRecording {
                    Text("No meetings yet. Shadow asks when a call starts.").font(.sBodyS).foregroundStyle(Theme.gray)
                }
                if recorder.isRecording {
                    HStack(spacing: 8) {
                        Circle().fill(Theme.red).frame(width: 7, height: 7)
                        Text("Recording now").font(.sBodySStrong).foregroundStyle(Theme.redText)
                        Spacer()
                        Button("Open") { AppNav.shared.go(.meetings) }.buttonStyle(.shadowGhostSmall)
                    }
                }
                ForEach(todays) { m in
                    HoverRow(height: 40) {
                        HStack(spacing: 8) {
                            Image(systemName: "waveform").font(.system(size: 11)).foregroundStyle(Theme.gray)
                            Text(m.title).font(.sBodyS).lineLimit(1)
                            Spacer()
                            if let n = m.notes, !n.actions.isEmpty {
                                Text("\(n.actions.count) actions").font(.sCaption).foregroundStyle(Theme.muted)
                            } else if m.isBusy {
                                Spinner(size: 10)
                            }
                        }
                    } action: { AppNav.shared.go(.meetings, search: m.title) }
                }
            }
            if figmaOn {
                let rows = FigmaHelper.summary(sessions: sessions, day: Date(), space: space)
                Card("Figma time today", subtitle: "Suggestions only. Add what you want in today’s log.") {
                    if rows.isEmpty {
                        Text("Nothing tracked yet today.").font(.sBodyS).foregroundStyle(Theme.gray)
                    }
                    ForEach(rows, id: \.file) { row in
                        HStack(spacing: 8) {
                            Image(systemName: "paintbrush.pointed").font(.system(size: 11)).foregroundStyle(Theme.purple)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.file).font(.sBodyS).lineLimit(1)
                                Text(formatDuration(row.seconds)).font(.sCaption).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            if row.logged {
                                Pill(text: "In log", color: Theme.accentText)
                            } else {
                                Button("Add") { addToLog(row.file, seconds: row.seconds, ids: row.ids) }.buttonStyle(.shadowSecondarySmall)
                            }
                        }
                    }
                }
            }
        }
    }

    private func addToLog(_ file: String, seconds: Double, ids: [UUID]) {
        let today = Calendar.current.startOfDay(for: Date())
        let entry: DayEntry
        if let e = days.first(where: { $0.spaceRaw == space.rawValue && Calendar.current.isDate($0.day, inSameDayAs: today) }) {
            entry = e
        } else {
            entry = DayEntry(day: today, space: space)
            context.insert(entry)
        }
        entry.logLines.append("Worked on \(file) in Figma (\(formatDuration(seconds)))")
        for s in sessions where ids.contains(s.id) { s.logged = true }
        try? context.save()
        overlay?.showToast("Added to today’s log")
    }
}
