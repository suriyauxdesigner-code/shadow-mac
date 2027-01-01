import Foundation
import AVFoundation
import AppKit

/// Turns a meeting into files people can open anywhere: one video with both sides' audio, the notes,
/// the transcript, the slides and the evidence pack. Used by Share and Download.
enum MeetingExport {
    enum Part: String, CaseIterable, Identifiable {
        case notes, transcript, recording, slides, evidence
        var id: String { rawValue }
    }

    static func combinedVideoURL(_ folder: URL) -> URL { folder.appendingPathComponent("meeting.mp4") }
    static func combinedAudioURL(_ folder: URL) -> URL { folder.appendingPathComponent("meeting.m4a") }

    /// The single playable file for a meeting, if it has been made.
    static func recordingFile(_ folder: URL) -> URL? {
        [combinedVideoURL(folder), combinedAudioURL(folder)].first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Builds one file from the separate recordings: the screen video (if any) plus your mic and the
    /// other people's audio mixed together. Audio-only meetings get an .m4a. Runs off the main thread.
    @discardableResult
    nonisolated static func makeCombined(folder: URL, hasVideo: Bool, videoOffset: Double) async throws -> URL {
        let fm = FileManager.default
        let mic = folder.appendingPathComponent("you.wav")
        let others = folder.appendingPathComponent("others.wav")
        let video = folder.appendingPathComponent("screen.mp4")

        let composition = AVMutableComposition()
        var mixInputs: [AVMutableAudioMixInputParameters] = []
        for url in [mic, others] {
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            guard size > 4096 else { continue }
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first,
                  let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let duration = try await asset.load(.duration)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: .zero)
            let params = AVMutableAudioMixInputParameters(track: track)
            params.setVolume(1, at: .zero)
            mixInputs.append(params)
        }

        var withVideo = false
        let videoSize = (try? fm.attributesOfItem(atPath: video.path)[.size] as? Int) ?? 0
        if hasVideo, videoSize > 10_000 {
            let asset = AVURLAsset(url: video)
            if let source = try await asset.loadTracks(withMediaType: .video).first,
               let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let duration = try await asset.load(.duration)
                // The video file starts a little after the audio; line them up.
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source,
                                          at: CMTime(seconds: max(0, videoOffset), preferredTimescale: 600))
                track.preferredTransform = try await source.load(.preferredTransform)
                withVideo = true
            }
        }
        guard !mixInputs.isEmpty || withVideo else { throw ExportError.nothingRecorded }

        let out = withVideo ? combinedVideoURL(folder) : combinedAudioURL(folder)
        let temp = folder.appendingPathComponent(".export-\(UUID().uuidString).\(withVideo ? "mp4" : "m4a")")
        let preset = withVideo ? AVAssetExportPresetHighestQuality : AVAssetExportPresetAppleM4A
        guard let session = AVAssetExportSession(asset: composition, presetName: preset) else { throw ExportError.cantExport }
        if !mixInputs.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = mixInputs
            session.audioMix = mix
        }
        try await session.export(to: temp, as: withVideo ? .mp4 : .m4a)
        try? fm.removeItem(at: out)
        try fm.moveItem(at: temp, to: out)
        return out
    }

    enum ExportError: Error, LocalizedError {
        case nothingRecorded, cantExport
        var errorDescription: String? {
            switch self {
            case .nothingRecorded: return "This meeting has no recording left on this Mac."
            case .cantExport: return "macOS couldn’t prepare the video."
            }
        }
    }

    // MARK: Text versions

    @MainActor
    static func notesMarkdown(_ meeting: Meeting) -> String {
        let title = meeting.title.isEmpty ? "Meeting" : meeting.title
        var out = "# \(title)\n\(meeting.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(formatDuration(meeting.duration))\n\n"
        guard let n = meeting.notes else { return out + "No notes were written for this meeting.\n" }
        if !n.summary.isEmpty { out += "## Summary\n\(n.summary)\n\n" }
        if !n.decisions.isEmpty { out += "## Decisions\n" + n.decisions.map { "- \($0.text)" }.joined(separator: "\n") + "\n\n" }
        if !n.actions.isEmpty {
            out += "## Action items\n" + n.actions.map { a in
                var s = "- [ ] \(a.title)"
                if let o = a.owner, !o.isEmpty { s += " (\(o))" }
                if let d = a.due, !d.isEmpty { s += " · due \(d)" }
                return s
            }.joined(separator: "\n") + "\n\n"
        }
        if !n.points.isEmpty { out += "## Key points\n" + n.points.map { "- \($0.text)" }.joined(separator: "\n") + "\n\n" }
        if !n.questions.isEmpty { out += "## Open questions\n" + n.questions.map { "- \($0.text)" }.joined(separator: "\n") + "\n" }
        return out
    }

    @MainActor
    static func transcriptText(_ meeting: Meeting) -> String {
        let title = meeting.title.isEmpty ? "Meeting" : meeting.title
        return "\(title)\n\(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))\n\n" + meeting.transcriptText + "\n"
    }

    // MARK: Packaging

    /// Writes the chosen parts into `directory` and returns the files written (in a folder named
    /// after the meeting). Makes the combined recording first if it doesn't exist yet.
    @MainActor
    static func write(_ meeting: Meeting, parts: Set<Part>, into directory: URL, progress: (String) -> Void = { _ in }) async throws -> (folder: URL, files: [URL]) {
        let fm = FileManager.default
        let name = safeName("\(meeting.title.isEmpty ? "Meeting" : meeting.title) – \(meeting.startedAt.formatted(.dateTime.year().month(.abbreviated).day()))")
        var folder = directory.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = directory.appendingPathComponent("\(name) (\(n))", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var files: [URL] = []

        if parts.contains(.notes) {
            let url = folder.appendingPathComponent("Notes.md")
            try notesMarkdown(meeting).write(to: url, atomically: true, encoding: .utf8)
            files.append(url)
        }
        if parts.contains(.transcript), !meeting.transcript.isEmpty {
            let url = folder.appendingPathComponent("Transcript.txt")
            try transcriptText(meeting).write(to: url, atomically: true, encoding: .utf8)
            files.append(url)
        }
        if parts.contains(.recording) {
            var source = recordingFile(meeting.folder)
            if source == nil {
                progress(meeting.hasVideo ? "Putting the video and audio together…" : "Preparing the audio…")
                source = try await makeCombined(folder: meeting.folder, hasVideo: meeting.hasVideo, videoOffset: meeting.videoOffset)
            }
            if let source {
                let url = folder.appendingPathComponent((source.pathExtension == "mp4" ? "Recording." : "Audio.") + source.pathExtension)
                try fm.copyItem(at: source, to: url)
                files.append(url)
            }
        }
        if parts.contains(.slides), !meeting.slideFiles.isEmpty {
            let dir = folder.appendingPathComponent("Slides", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for (i, s) in meeting.slideFiles.enumerated() {
                let src = meeting.folder.appendingPathComponent("slides").appendingPathComponent(s)
                guard fm.fileExists(atPath: src.path) else { continue }
                try? fm.copyItem(at: src, to: dir.appendingPathComponent(String(format: "Slide %02d.png", i + 1)))
            }
            files.append(dir)
        }
        if parts.contains(.evidence), let pdf = try? EvidencePack.meeting(meeting) {
            let url = folder.appendingPathComponent("Evidence pack.pdf")
            try? fm.copyItem(at: pdf, to: url)
            if fm.fileExists(atPath: url.path) { files.append(url) }
        }
        return (folder, files)
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        return s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
    }
}

/// macOS share menu (AirDrop, Mail, Messages, Slack…) for a list of files, shown at the mouse.
@MainActor
enum SharePicker {
    static func show(_ items: [URL]) {
        guard !items.isEmpty, let window = NSApp.keyWindow ?? NSApp.mainWindow, let view = window.contentView else { return }
        let p = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let picker = NSSharingServicePicker(items: items)
        picker.show(relativeTo: NSRect(x: p.x, y: p.y, width: 1, height: 1), of: view, preferredEdge: .minY)
    }
}
