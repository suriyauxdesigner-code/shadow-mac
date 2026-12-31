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

enum AISettings {
    static let defaultURL = "http://127.0.0.1:11434"
    static let defaultModel = "qwen3:8b"

    static var baseURL: URL {
        let raw = UserDefaults.standard.string(forKey: "ollamaURL") ?? defaultURL
        return URL(string: raw) ?? URL(string: defaultURL)!
    }

    static var model: String {
        let m = UserDefaults.standard.string(forKey: "ollamaModel") ?? defaultModel
        return m.isEmpty ? defaultModel : m
    }

    static var client: OllamaClient { OllamaClient(baseURL: baseURL, model: model) }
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

    func json<T: Decodable>(_ type: T.Type, system: String, user: String, numCtx: Int = 12288) async throws -> T {
        let text = try await chat(system: system, user: user, json: true, numCtx: numCtx)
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
