import Foundation
import AVFoundation
import SpeakerKit

/// Works out who is speaking on the call side of a meeting (Speaker 1, 2, 3…) with SpeakerKit,
/// all on this Mac. The models download once (about 40 MB) the first time it runs.
@MainActor
enum SpeakerSeparation {
    struct Turn { var speaker: Int; var start: Double; var end: Double }

    static var enabled: Bool { UserDefaults.standard.object(forKey: "separateSpeakers") as? Bool ?? true }
    private static var kit: SpeakerKit?

    static func turns(for url: URL) async throws -> [Turn] {
        let samples = try loadSamples(url)
        guard samples.count > 16000 * 5 else { return [] }
        if kit == nil { kit = try await SpeakerKit(PyannoteConfig()) }
        guard let kit else { return [] }
        let result = try await kit.diarize(audioArray: samples)
        var out: [Turn] = []
        for seg in result.segments {
            guard let id = seg.speaker.speakerId else { continue }
            out.append(Turn(speaker: id, start: Double(seg.startTime), end: Double(seg.endTime)))
        }
        return out.sorted { $0.start < $1.start }
    }

    static func unload() async {
        await kit?.unloadModels()
        kit = nil
    }

    /// Gives each "Others" line the speaker who talks most during it. Speakers are numbered by first appearance.
    static func label(_ lines: [TranscriptLine], turns: [Turn], othersName: String = "Others") -> [TranscriptLine] {
        guard Set(turns.map(\.speaker)).count > 1 else { return lines }
        var order: [Int] = []
        return lines.map { line in
            guard line.speaker == othersName else { return line }
            var best = -1
            var bestOverlap = 0.0
            for t in turns {
                let overlap = min(line.end, t.end) - max(line.start, t.start)
                if overlap > bestOverlap { bestOverlap = overlap; best = t.speaker }
            }
            guard best >= 0 else { return line }
            if !order.contains(best) { order.append(best) }
            var copy = line
            copy.speaker = "Speaker \((order.firstIndex(of: best) ?? 0) + 1)"
            return copy
        }
    }

    static func loadSamples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let input = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames) else { return [] }
        try file.read(into: buffer)
        if input.sampleRate == 16000 && input.channelCount == 1, let d = buffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: d, count: Int(buffer.frameLength)))
        }
        guard let converter = AVAudioConverter(from: input, to: format) else { return [] }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / input.sampleRate + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return [] }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard let d = out.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: d, count: Int(out.frameLength)))
    }
}
