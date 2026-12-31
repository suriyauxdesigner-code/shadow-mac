import SwiftUI

/// Controls shown while a meeting records: audio only / audio + video, pause, mute, mark a moment.
struct RecordingControls: View {
    var compact: Bool
    @State private var recorder = MeetingRecorder.shared
    @State private var marked = false

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            HStack(spacing: 2) {
                segment("Audio only", icon: "waveform", on: !recorder.videoOn) { recorder.setVideo(false) }
                segment("Audio + video", icon: "video", on: recorder.videoOn) { recorder.setVideo(true) }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.soft))
            Spacer(minLength: 4)
            control(recorder.isPaused ? "Resume" : "Pause", icon: recorder.isPaused ? "play.fill" : "pause.fill", on: recorder.isPaused) {
                recorder.togglePause()
            }
            control(recorder.isMuted ? "Unmute" : "Mute", icon: recorder.isMuted ? "mic.slash.fill" : "mic.fill", on: recorder.isMuted) {
                recorder.toggleMute()
            }
            control(marked ? "Marked" : "Mark", icon: "bookmark.fill", on: marked) {
                recorder.addBookmark()
                marked = true
                Task { try? await Task.sleep(for: .seconds(1.5)); marked = false }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let p = recorder.videoProblem {
                Text(p).font(.sMicro).foregroundStyle(Theme.amber).offset(y: 16)
            }
        }
    }

    private func segment(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                if !compact || on { Text(title).font(.sCaptionStrong) }
            }
            .foregroundStyle(on ? Theme.ink : Theme.gray)
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(on ? Theme.card : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private func control(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold))
                if !compact { Text(title).font(.sCaptionStrong) }
            }
            .foregroundStyle(on ? Theme.orange : Theme.ink)
            .padding(.horizontal, compact ? 0 : 10).frame(width: compact ? 30 : nil, height: 30)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Theme.amberSoft : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }
}

/// The live transcript, newest at the bottom, with who said what.
struct LiveTranscriptList: View {
    var maxHeight: CGFloat
    @State private var recorder = MeetingRecorder.shared

    var body: some View {
        let lines = recorder.liveLines
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if lines.isEmpty {
                        HStack(spacing: 8) {
                            Spinner(size: 11)
                            Text(recorder.liveNote.isEmpty ? "Listening… lines appear a few seconds after people speak." : recorder.liveNote)
                                .font(.sCaption).foregroundStyle(Theme.gray)
                        }
                        .padding(.vertical, 6)
                    }
                    ForEach(lines) { line in
                        HStack(alignment: .top, spacing: 8) {
                            Text(formatClock(line.start)).font(.sMono).foregroundStyle(Theme.muted).frame(width: 40, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.speaker).font(.sCaptionStrong).foregroundStyle(line.speaker == "Others" ? Theme.blue : Theme.accentText)
                                Text(line.text).font(.sBodyS).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .id(line.id)
                    }
                    if recorder.isPaused {
                        Label("Paused", systemImage: "pause.fill").font(.sCaption).foregroundStyle(Theme.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: maxHeight)
            .onChange(of: lines.count) {
                if let last = lines.last { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }
}
