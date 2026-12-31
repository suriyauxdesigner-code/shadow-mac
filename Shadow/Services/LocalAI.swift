import Foundation

enum AIError: LocalizedError {
    case notRunning
    case server(String)
    case badOutput

    var errorDescription: String? {
        switch self {
        case .notRunning:
            return "The local AI is still setting up. Shadow does this by itself; check the status in the corner, then try again."
        case .server(let message):
            return "The local AI returned an error: \(message)"
        case .badOutput:
            return "The local AI gave an answer Shadow couldn't read. Try again."
        }
    }
}

/// A model Shadow can run locally. `apple` = Apple's built-in on-device model (macOS 26+).
struct AIModelInfo: Identifiable, Hashable {
    var id: String
    var name: String
    var size: String
    var speed: Int      // 1–3
    var quality: Int    // 1–3
    var note: String
    var apple: Bool = false
}

enum AISettings {
    static let defaultURL = "http://127.0.0.1:11434"
    static let defaultModel = "qwen3:8b"
    static let appleID = "apple-on-device"

    static let catalog: [AIModelInfo] = [
        AIModelInfo(id: "qwen3.5:9b", name: "Qwen 3.5 · 9B", size: "6.6 GB", speed: 2, quality: 3,
                    note: "Best all-rounder for 16 GB Macs. Fast and accurate."),
        AIModelInfo(id: "gemma4:12b", name: "Gemma 4 · 12B", size: "8.0 GB", speed: 1, quality: 3,
                    note: "Most careful answers. Slower; best for meeting notes and decisions."),
        AIModelInfo(id: "qwen3.5:4b", name: "Qwen 3.5 · 4B", size: "3.3 GB", speed: 3, quality: 2,
                    note: "Very fast. Good for grammar, tone and quick rewrites."),
        AIModelInfo(id: "gemma4:e4b", name: "Gemma 4 · E4B", size: "6.6 GB", speed: 3, quality: 2,
                    note: "Small and quick, with a different writing style."),
        AIModelInfo(id: "qwen3:8b", name: "Qwen 3 · 8B", size: "5.2 GB", speed: 2, quality: 2,
                    note: "The model Shadow started with."),
        AIModelInfo(id: appleID, name: "Apple on-device", size: "Built in", speed: 3, quality: 1,
                    note: "Instant, no download. Short edits only. Needs macOS 26 with Apple Intelligence on.", apple: true),
    ]

    static func info(_ id: String) -> AIModelInfo? { catalog.first { $0.id == id } }
    static func displayName(_ id: String) -> String { info(id)?.name ?? id }

    static var baseURL: URL {
        let raw = UserDefaults.standard.string(forKey: "ollamaURL") ?? defaultURL
        return URL(string: raw) ?? URL(string: defaultURL)!
    }

    /// "Accurate" slot: meeting notes, decisions, documents, Ask, PRD check.
    static var model: String {
        let m = UserDefaults.standard.string(forKey: "ollamaModel") ?? defaultModel
        return (m.isEmpty || m == appleID) ? defaultModel : m
    }

    /// "Fast" slot: grammar, tone, rewrites, dictation polish, task steps.
    static var fastModel: String {
        let m = UserDefaults.standard.string(forKey: "fastModel") ?? ""
        return m.isEmpty ? model : m
    }

    static var client: OllamaClient { OllamaClient(baseURL: baseURL, model: model) }

    /// Uses the fast model when it is installed (or Apple's), otherwise the accurate one.
    static var fast: OllamaClient {
        let f = fastModel
        if f == appleID { return OllamaClient(baseURL: baseURL, model: appleID) }
        let installed = AIRuntime.installedCache
        if installed.isEmpty || installed.contains(where: { $0 == f || $0 == f + ":latest" }) {
            return OllamaClient(baseURL: baseURL, model: f)
        }
        return client
    }
}

/// Talks to Ollama running on this Mac (127.0.0.1). Nothing leaves the computer.
struct OllamaClient {
    var baseURL: URL
    var model: String

    struct Message: Codable {
        var role: String
        var content: String
    }

    private struct ChatRequest: Encodable {
        struct Options: Encodable {
            var temperature: Double
            var num_ctx: Int
        }
        var model: String
        var messages: [Message]
        var stream: Bool = false
        var format: String?
        var options: Options
        /// Free memory a few minutes after the last request, so Figma and Chrome get it back.
        var keep_alive: String = "3m"
        var think: Bool = false
    }

    private struct ChatResponse: Decodable {
        var message: Message
    }

    private struct TagsResponse: Decodable {
        struct Model: Decodable { var name: String }
        var models: [Model]
    }

    func chat(system: String, user: String, json: Bool, numCtx: Int = 12288, temperature: Double = 0) async throws -> String {
        if model == AISettings.appleID {
            return Self.clean(try await AppleModel.respond(system: system, user: user, json: json))
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 900
        let body = ChatRequest(
            model: model,
            messages: [Message(role: "system", content: system), Message(role: "user", content: user)],
            format: json ? "json" : nil,
            options: .init(temperature: temperature, num_ctx: numCtx)
        )
        request.httpBody = try JSONEncoder().encode(body)

        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.data(for: request)
        } catch {
            // The engine may have stopped (sleep, crash). Start it again once and retry.
            await AIRuntime.shared.ensureReady()
            guard await AIRuntime.shared.isReady else { throw AIError.notRunning }
            do {
                result = try await URLSession.shared.data(for: request)
            } catch {
                throw AIError.notRunning
            }
        }
        let (data, response) = result
        guard let http = response as? HTTPURLResponse else { throw AIError.notRunning }
        guard http.statusCode == 200 else {
            throw AIError.server(String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)")
        }
        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        return Self.clean(decoded.message.content)
    }

    /// Streams the answer word by word; `onText` gets the text so far. Returns the final text.
    func stream(system: String, user: String, numCtx: Int = 8192, temperature: Double = 0.2,
                onText: @escaping @MainActor (String) -> Void) async throws -> String {
        if model == AISettings.appleID {
            let text = Self.clean(try await AppleModel.respond(system: system, user: user, json: false))
            await onText(text)
            return text
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 900
        var body = ChatRequest(
            model: model,
            messages: [Message(role: "system", content: system), Message(role: "user", content: user)],
            format: nil,
            options: .init(temperature: temperature, num_ctx: numCtx)
        )
        body.stream = true
        request.httpBody = try JSONEncoder().encode(body)
        let pair: (URLSession.AsyncBytes, URLResponse)
        do {
            pair = try await URLSession.shared.bytes(for: request)
        } catch {
            await AIRuntime.shared.ensureReady()
            guard await AIRuntime.shared.isReady else { throw AIError.notRunning }
            pair = try await URLSession.shared.bytes(for: request)
        }
        let bytes = pair.0
        let response = pair.1
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AIError.server("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)") }
        var text = ""
        for try await line in bytes.lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let err = obj["error"] as? String { throw AIError.server(err) }
            if let msg = obj["message"] as? [String: Any], let piece = msg["content"] as? String, !piece.isEmpty {
                text += piece
                let shown = Self.clean(text)
                await onText(shown)
            }
            if obj["done"] as? Bool == true { break }
        }
        return Self.clean(text)
    }

    func json<T: Decodable>(_ type: T.Type, system: String, user: String, numCtx: Int = 12288) async throws -> T {
        let text = try await chat(system: system, user: user, json: true, numCtx: numCtx)
        return try Self.decode(type, from: text)
    }

    static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        if let data = text.data(using: .utf8), let value = try? JSONDecoder().decode(T.self, from: data) {
            return value
        }
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
           let value = try? JSONDecoder().decode(T.self, from: Data(text[start...end].utf8)) {
            return value
        }
        throw AIError.badOutput
    }

    func installedModels() async throws -> [String] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 5
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            return try JSONDecoder().decode(TagsResponse.self, from: data).models.map(\.name).sorted()
        } catch {
            throw AIError.notRunning
        }
    }

    static func clean(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "<think>[\\s\\S]*?</think>", with: "", options: .regularExpression)
        if let open = t.range(of: "<think>"), t.range(of: "</think>") == nil { t = String(t[..<open.lowerBound]) }
        t = t.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Accepts either ["a", "b"] or "a, b" from the model.
struct FlexStrings: Decodable {
    var values: [String]
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let array = try? container.decode([String].self) {
            values = array
        } else if let single = try? container.decode(String.self) {
            values = single.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        } else {
            values = []
        }
    }
}
