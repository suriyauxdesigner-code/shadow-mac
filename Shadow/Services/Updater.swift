import Foundation
import AppKit
import Observation
import CryptoKit

/// Checks GitHub Releases for a newer Shadow and installs it in place.
/// Only code comes from GitHub; your data stays in ~/Library/Application Support/Shadow.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    static let repo = "suriyauxdesigner-code/shadow-mac"

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String, notes: String)
        case downloading(Double)
        case installing
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var lastChecked: Date?
    private var downloadURL: URL?
    /// GitHub's SHA-256 for the release file ("sha256:…"), used to check the download before installing.
    private var expectedDigest: String?

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    var updateAvailable: Bool {
        if case .available = phase { return true }
        return false
    }

    var availableVersion: String? {
        if case .available(let v, _) = phase { return v }
        return nil
    }

    // MARK: Check

    /// Quiet check at launch, at most every 6 hours.
    func checkInBackground() {
        let last = UserDefaults.standard.double(forKey: "updaterLastCheck")
        guard Date().timeIntervalSince1970 - last > 6 * 3600 else { return }
        Task { await check(silent: true) }
    }

    func check(silent: Bool = false) async {
        if !silent { phase = .checking }
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 20
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw RuntimeError("No answer from GitHub.") }
            if http.statusCode == 404 { throw RuntimeError("No releases found. The repo needs to be public for updates.") }
            guard http.statusCode == 200 else { throw RuntimeError("GitHub answered \(http.statusCode).") }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else { throw RuntimeError("Couldn’t read the release.") }
            let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            let notes = json["body"] as? String ?? ""
            let assets = json["assets"] as? [[String: Any]] ?? []
            let dmg = assets.first { ($0["name"] as? String)?.hasSuffix(".dmg") == true }
            downloadURL = (dmg?["browser_download_url"] as? String).flatMap(URL.init(string:))
                .flatMap { $0.host == "github.com" && $0.path.hasPrefix("/\(Self.repo)/releases/") ? $0 : nil }
            expectedDigest = (dmg?["digest"] as? String).flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)).lowercased() : nil }
            lastChecked = Date()
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "updaterLastCheck")
            if Self.isNewer(latest, than: currentVersion), downloadURL != nil {
                phase = .available(version: latest, notes: notes)
            } else {
                phase = silent ? .idle : .upToDate
            }
        } catch {
            phase = silent ? .idle : .failed(error.localizedDescription)
        }
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").compactMap { Int($0) }
        let pb = b.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: Install

    func installUpdate() async {
        guard let downloadURL else { return }
        phase = .downloading(0)
        do {
            let dmg = try await Downloader.download(downloadURL) { fraction in
                Task { @MainActor in Updater.shared.phase = .downloading(fraction) }
            }
            phase = .installing
            if let expected = expectedDigest {
                let actual = try await Task.detached { try Self.sha256(of: dmg) }.value
                guard actual == expected else {
                    try? FileManager.default.removeItem(at: dmg)
                    throw RuntimeError("The download didn’t match GitHub’s checksum, so it wasn’t installed. Try again later.")
                }
            }
            let newApp = try await Task.detached { try Self.extractApp(from: dmg) }.value
            try? FileManager.default.removeItem(at: dmg)
            try relaunch(replacingWith: newApp)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// SHA-256 of a file, read in 1 MB pieces.
    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Mounts the DMG, copies Shadow.app out of it, unmounts.
    nonisolated private static func extractApp(from dmg: URL) throws -> URL {
        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("shadow-mount-\(UUID().uuidString)")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
        guard let app = try fm.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) else {
            throw RuntimeError("The download didn’t contain the app.")
        }
        // Only install Shadow itself.
        let ours = Bundle.main.bundleIdentifier
        let theirs = Bundle(url: app)?.bundleIdentifier
        guard ours != nil, theirs == ours else { throw RuntimeError("The download wasn’t Shadow, so it wasn’t installed.") }
        let staged = fm.temporaryDirectory.appendingPathComponent("Shadow-update-\(UUID().uuidString).app")
        try run("/usr/bin/ditto", [app.path, staged.path])
        // Sign with this Mac's own key so macOS keeps Shadow's permissions after the update.
        if LocalSigner.enabled {
            do { try LocalSigner.sign(staged) } catch { LocalSigner.lastError = error.localizedDescription }
        }
        return staged
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw RuntimeError("\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus)).") }
        return p.terminationStatus
    }

    /// Writes a tiny script that waits for Shadow to quit, swaps the app, and opens the new one.
    func relaunch(replacingWith newApp: URL) throws {
        let dest = Bundle.main.bundleURL.path
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        #!/bin/sh
        while kill -0 \(pid) 2>/dev/null; do sleep 0.3; done
        DEST="\(dest)"
        NEW="\(newApp.path)"
        rm -rf "$DEST.previous"
        if mv "$DEST" "$DEST.previous" && /usr/bin/ditto "$NEW" "$DEST"; then
          rm -rf "$DEST.previous" "$NEW"
        else
          rm -rf "$DEST"; mv "$DEST.previous" "$DEST"
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
        /usr/bin/open "$DEST"
        """
        let scriptURL = FileManager.default.temporaryDirectory.appendingPathComponent("shadow-update-\(UUID().uuidString).sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "nohup /bin/sh '\(scriptURL.path)' >/dev/null 2>&1 &"]
        try p.run()
        p.waitUntilExit()
        NSApp.terminate(nil)
    }
}
