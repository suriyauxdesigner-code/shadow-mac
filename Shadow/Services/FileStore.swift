import Foundation
import CryptoKit
import AppKit

/// Keeps original files untouched (read-only) in ~/Library/Application Support/Shadow/Originals,
/// named by their SHA-256 fingerprint so any later change can be detected.
enum FileStore {
    static let appSupport: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Shadow", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// True while Shadow runs on demo data (a separate store and folders; real data is untouched).
    static let isDemo: Bool = UserDefaults.standard.bool(forKey: "demoMode")

    /// Where documents, meetings, screenshots and exports live. Demo mode uses its own folder.
    static let dataRoot: URL = {
        let dir = isDemo ? appSupport.appendingPathComponent("Demo", isDirectory: true) : appSupport
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var originals: URL {
        let dir = dataRoot.appendingPathComponent("Originals", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var backups: URL {
        let dir = dataRoot.appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    struct Imported {
        let storedFileName: String
        let sha256: String
        let size: Int64
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func importFile(_ source: URL) throws -> Imported {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let hash = try sha256(of: source)
        let ext = source.pathExtension.lowercased()
        let name = ext.isEmpty ? hash : "\(hash).\(ext)"
        let dest = originals.appendingPathComponent(name)

        if !FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.copyItem(at: source, to: dest)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: dest.path)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return Imported(storedFileName: name, sha256: hash, size: size)
    }

    static func url(for storedFileName: String) -> URL {
        originals.appendingPathComponent(storedFileName)
    }

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func formattedSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
