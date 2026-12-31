import Foundation
import AppKit
import Observation

/// Sets up the local AI by itself on first launch:
/// 1. uses Ollama if it is already running or installed on this Mac;
/// 2. otherwise downloads Ollama's official Mac build into Application Support and starts it in the background;
/// 3. downloads the model (qwen3:8b) once.
/// After that everything runs offline on 127.0.0.1.
@MainActor
@Observable
final class AIRuntime {
    static let shared = AIRuntime()

    enum Phase: Equatable {
        case idle
        case checking
        case downloadingRuntime(Double)
        case starting
        case downloadingModel(Double, String)
        case ready
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    var isReady: Bool { phase == .ready }
    var isBusy: Bool {
        switch phase {
        case .checking, .downloadingRuntime, .starting, .downloadingModel: return true
        default: return false
        }
    }

    private var server: Process?
    private var running = false

    static let runtimeURL = URL(string: "https://github.com/ollama/ollama/releases/latest/download/ollama-darwin.tgz")!
    static var runtimeDir: URL { FileStore.appSupport.appendingPathComponent("Runtime", isDirectory: true) }

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AIRuntime.shared.server?.terminate() }
        }
    }

    // MARK: - Public

    func ensureReady() async {
        if running || phase == .ready { return }
        running = true
        defer { running = false }
        phase = .checking
        do {
            let base = AISettings.baseURL
            if !(await Self.isServing(base)) {
                guard Self.isLocal(base) else {
                    throw RuntimeError("Shadow can't reach the AI at \(base.absoluteString). Check the address in Settings.")
                }
                let binary = try await locateOrDownloadBinary()
                try await startServer(binary: binary, base: base)
            }
            try await ensureModel(base: base, model: AISettings.model)
            phase = .ready
            await refreshInstalled()
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: - Models (download / remove / list)

    /// Installed model names, refreshed in the background. Read from anywhere.
    nonisolated(unsafe) static var installedCache: [String] = []
    private(set) var installed: [String] = []
    private(set) var downloads: [String: Double] = [:]
    private(set) var downloadErrors: [String: String] = [:]

    func refreshInstalled() async {
        let list = (try? await OllamaClient(baseURL: AISettings.baseURL, model: AISettings.model).installedModels()) ?? []
        installed = list
        Self.installedCache = list
    }

    func isInstalled(_ model: String) -> Bool {
        if model == AISettings.appleID { return AppleModel.isAvailable }
        return installed.contains { $0 == model || $0 == model + ":latest" }
    }

    func download(_ model: String) async {
        guard downloads[model] == nil, model != AISettings.appleID else { return }
        downloads[model] = 0
        downloadErrors[model] = nil
        defer { downloads[model] = nil }
        do {
            if !(await Self.isServing(AISettings.baseURL)) { await ensureReady() }
            var request = URLRequest(url: AISettings.baseURL.appendingPathComponent("api/pull"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 60 * 60 * 3
            request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true])
            let (bytes, _) = try await URLSession.shared.bytes(for: request)
            for try await line in bytes.lines {
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if let error = obj["error"] as? String {
                    let lower = error.lowercased()
                    downloadErrors[model] = lower.contains("newer version") || lower.contains("upgrade")
                        ? "This model needs a newer Ollama. Quit Ollama, update it from ollama.com, then try again."
                        : "Download failed: \(error)"
                    break
                }
                let total = (obj["total"] as? NSNumber)?.doubleValue ?? 0
                let done = (obj["completed"] as? NSNumber)?.doubleValue ?? 0
                if total > 0 { downloads[model] = min(1, done / total) }
                if obj["status"] as? String == "success" { break }
            }
        } catch {
            downloadErrors[model] = "Download failed. Check your internet and try again."
        }
        await refreshInstalled()
    }

    func remove(_ model: String) async {
        var request = URLRequest(url: AISettings.baseURL.appendingPathComponent("api/delete"))
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model])
        _ = try? await URLSession.shared.data(for: request)
        await refreshInstalled()
    }

    func retry() {
        phase = .idle
        Task { await ensureReady() }
    }

    // MARK: - Steps

    private func locateOrDownloadBinary() async throws -> URL {
        let fm = FileManager.default
        let own = Self.runtimeDir.appendingPathComponent("ollama")
        let candidates = [
            own.path,
            "/Applications/Ollama.app/Contents/Resources/ollama",
            "/opt/homebrew/bin/ollama",
            "/usr/local/bin/ollama",
        ]
        if let found = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: found)
        }

        phase = .downloadingRuntime(0)
        try fm.createDirectory(at: Self.runtimeDir, withIntermediateDirectories: true)
        let archive = try await Downloader.download(Self.runtimeURL) { fraction in
            Task { @MainActor in AIRuntime.shared.phase = .downloadingRuntime(fraction) }
        }
        defer { try? fm.removeItem(at: archive) }

        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", Self.runtimeDir.path]
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw RuntimeError("Couldn't unpack the AI engine. Try again.") }

        if fm.isExecutableFile(atPath: own.path) { return own }
        // Some builds nest the binary in a folder.
        if let nested = fm.enumerator(at: Self.runtimeDir, includingPropertiesForKeys: nil)?
            .compactMap({ $0 as? URL })
            .first(where: { $0.lastPathComponent == "ollama" && fm.isExecutableFile(atPath: $0.path) }) {
            return nested
        }
        throw RuntimeError("The AI engine download looked incomplete. Try again.")
    }

    private func startServer(binary: URL, base: URL) async throws {
        phase = .starting
        let process = Process()
        process.executableURL = binary
        process.arguments = ["serve"]
        var env = ProcessInfo.processInfo.environment
        let host = base.host ?? "127.0.0.1"
        let port = base.port ?? 11434
        env["OLLAMA_HOST"] = "\(host):\(port)"
        env["OLLAMA_KEEP_ALIVE"] = "3m"
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        server = process

        for _ in 0..<60 {
            if await Self.isServing(base) { return }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw RuntimeError("The AI engine didn't start. Try again, or restart your Mac.")
    }

    private func ensureModel(base: URL, model: String) async throws {
        let installed = (try? await OllamaClient(baseURL: base, model: model).installedModels()) ?? []
        if installed.contains(where: { $0 == model || $0 == model + ":latest" }) { return }

        phase = .downloadingModel(0, "Preparing")
        var request = URLRequest(url: base.appendingPathComponent("api/pull"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60 * 60 * 3
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true])

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw RuntimeError("Couldn't start downloading the AI model. Check your internet and try again.")
        }
        for try await line in bytes.lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let error = obj["error"] as? String { throw RuntimeError("Model download failed: \(error)") }
            let status = obj["status"] as? String ?? ""
            if status == "success" { return }
            let total = (obj["total"] as? NSNumber)?.doubleValue ?? 0
            let done = (obj["completed"] as? NSNumber)?.doubleValue ?? 0
            let fraction = total > 0 ? min(1, done / total) : 0
            phase = .downloadingModel(fraction, Self.friendly(status))
        }
        // Stream ended without "success": confirm by listing models.
        let after = (try? await OllamaClient(baseURL: base, model: model).installedModels()) ?? []
        if !after.contains(where: { $0 == model || $0 == model + ":latest" }) {
            throw RuntimeError("The model download stopped early. Try again.")
        }
    }

    // MARK: - Helpers

    nonisolated static func isServing(_ base: URL) async -> Bool {
        var request = URLRequest(url: base.appendingPathComponent("api/tags"))
        request.timeoutInterval = 2
        guard let result = try? await URLSession.shared.data(for: request) else { return false }
        return (result.1 as? HTTPURLResponse)?.statusCode == 200
    }

    nonisolated static func isLocal(_ url: URL) -> Bool {
        ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "")
    }

    private static func friendly(_ status: String) -> String {
        if status.hasPrefix("pulling") { return "Downloading" }
        if status.contains("verifying") { return "Checking download" }
        if status.contains("writing") { return "Finishing" }
        return status.isEmpty ? "Downloading" : status.capitalized
    }
}

struct RuntimeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// File download with progress.
final class Downloader: NSObject, URLSessionDownloadDelegate {
    private var continuation: CheckedContinuation<URL, Error>?
    private let progress: (Double) -> Void

    private init(progress: @escaping (Double) -> Void) {
        self.progress = progress
    }

    static func download(_ url: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        let delegate = Downloader(progress: progress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            continuation?.resume(throwing: RuntimeError("Download failed (HTTP \(status)). Check your internet and try again."))
            continuation = nil
            return
        }
        // The temp file is deleted when this method returns, so move it first.
        let ext = downloadTask.originalRequest?.url?.pathExtension ?? ""
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : ".\(ext)"))
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            continuation?.resume(returning: dest)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            continuation?.resume(throwing: RuntimeError("Download failed: \(error.localizedDescription)"))
            continuation = nil
        }
    }
}
