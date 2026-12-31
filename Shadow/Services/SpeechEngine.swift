import Foundation
import WhisperKit

struct SpeechSegment {
    var start: Double
    var end: Double
    var text: String
}

/// On-device speech to text with WhisperKit (Whisper large-v3 turbo by default).
/// The model downloads once into Application Support/Shadow/Speech and then runs offline.
@MainActor
@Observable
final class SpeechEngine {
    static let shared = SpeechEngine()

    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case loading
        case ready
        case failed(String)
    }

    struct ModelOption: Identifiable, Hashable {
        var id: String
        var title: String
        var detail: String
    }

    static let models: [ModelOption] = [
        ModelOption(id: "large-v3-v20240930_turbo", title: "Most accurate", detail: "Whisper large-v3 turbo · about 1.6 GB"),
        ModelOption(id: "large-v3-v20240930_626MB", title: "Accurate, smaller", detail: "Whisper large-v3 turbo, compressed · about 630 MB"),
        ModelOption(id: "small.en", title: "Fast (English only)", detail: "Whisper small · about 500 MB"),
    ]

    private(set) var phase: Phase = .idle
    private var pipe: WhisperKit?
    private var loadedModel = ""
    private var preparing = false

    var isReady: Bool { phase == .ready }

    var downloadFraction: Double? {
        switch phase {
        case .downloading(let f): return f
        default: return nil
        }
    }

    static var modelName: String {
        let m = UserDefaults.standard.string(forKey: "whisperModel") ?? ""
        return m.isEmpty ? models[0].id : m
    }

    static var language: String? {
        let l = UserDefaults.standard.string(forKey: "speechLanguage") ?? "en"
        return l == "auto" ? nil : l
    }

    static var downloadBase: URL {
        let dir = FileStore.appSupport.appendingPathComponent("Speech", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var statusText: String {
        switch phase {
        case .idle: return "Speech model not loaded yet"
        case .downloading(let f): return "Downloading speech model · \(Int(f * 100))%"
        case .loading: return "Loading speech model…"
        case .ready: return "Speech ready · on this Mac"
        case .failed(let m): return m
        }
    }

    /// Downloads (first time) and loads the model. Safe to call many times.
    func prepare() async {
        let name = Self.modelName
        if pipe != nil && loadedModel == name { phase = .ready; return }
        if preparing {
            while preparing { try? await Task.sleep(nanoseconds: 300_000_000) }
            return
        }
        preparing = true
        defer { preparing = false }
        pipe = nil
        do {
            let key = "whisperFolder.\(name)"
            var folder = UserDefaults.standard.string(forKey: key).flatMap { path -> URL? in
                FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
            }
            if folder == nil {
                phase = .downloading(0)
                let url = try await WhisperKit.download(variant: name, downloadBase: Self.downloadBase) { progress in
                    let f = progress.fractionCompleted
                    Task { @MainActor in SpeechEngine.shared.phase = .downloading(f) }
                }
                UserDefaults.standard.set(url.path, forKey: key)
                folder = url
            }
            phase = .loading
            let config = WhisperKitConfig(model: name, modelFolder: folder?.path, verbose: false,
                                          prewarm: true, load: true, download: false)
            pipe = try await WhisperKit(config)
            loadedModel = name
            phase = .ready
        } catch {
            phase = .failed("Speech model couldn’t load: \(error.localizedDescription)")
        }
    }

    /// Frees memory when the model isn't needed (e.g. after a long meeting is processed).
    func unload() {
        pipe = nil
        loadedModel = ""
        phase = .idle
    }

    func transcribe(_ url: URL, vocabulary: [String] = []) async throws -> [SpeechSegment] {
        await prepare()
        guard let pipe else { throw SpeechError.notReady }
        var promptTokens: [Int]? = nil
        if !vocabulary.isEmpty, let tokenizer = pipe.tokenizer {
            let text = " " + vocabulary.prefix(60).joined(separator: ", ") + "."
            let tokens = tokenizer.encode(text: text).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            promptTokens = Array(tokens.suffix(200))
        }
        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: Self.language,
            temperature: 0,
            usePrefillPrompt: true,
            detectLanguage: Self.language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            promptTokens: promptTokens,
            chunkingStrategy: .vad
        )
        let results = try await pipe.transcribe(audioPath: url.path, decodeOptions: options)
        var out: [SpeechSegment] = []
        for result in results {
            for seg in result.segments {
                let text = Self.clean(seg.text)
                if text.isEmpty { continue }
                out.append(SpeechSegment(start: Double(seg.start), end: Double(seg.end), text: text))
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Transcribes 16 kHz mono samples (used for the live transcript during a meeting).
    func transcribe(samples: [Float], vocabulary: [String] = []) async throws -> [SpeechSegment] {
        guard let pipe else { throw SpeechError.notReady }
        let options = DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: Self.language,
            temperature: 0,
            usePrefillPrompt: true,
            detectLanguage: Self.language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: false
        )
        let results = try await pipe.transcribe(audioArray: samples, decodeOptions: options)
        var out: [SpeechSegment] = []
        for result in results {
            for seg in result.segments {
                let text = Self.clean(seg.text)
                if text.isEmpty { continue }
                out.append(SpeechSegment(start: Double(seg.start), end: Double(seg.end), text: text))
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    nonisolated static func clean(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "<\\|[^|]*\\|>", with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        // Whisper sometimes outputs these on silence.
        let junk = ["[BLANK_AUDIO]", "[Music]", "(silence)", "[ Silence ]", "Thank you.", "Thanks for watching!"]
        if junk.contains(t) { return "" }
        return t
    }
}

enum SpeechError: LocalizedError {
    case notReady
    var errorDescription: String? { "The speech model isn’t ready yet. It downloads once, then works offline." }
}
