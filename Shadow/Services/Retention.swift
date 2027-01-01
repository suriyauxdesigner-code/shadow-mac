import Foundation
import SwiftData

/// "Delete recordings after…": removes old audio and video files. Notes, transcripts, decisions and
/// commitments stay, so you keep what was said without keeping the recording.
enum Retention {
    /// 0 = keep forever.
    static var days: Int { UserDefaults.standard.integer(forKey: "recordingRetentionDays") }

    @MainActor
    static func run(_ context: ModelContext) {
        let limit = days
        guard limit > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(limit) * 86400)
        let meetings = (try? context.fetch(FetchDescriptor<Meeting>())) ?? []
        let fm = FileManager.default
        var removed = 0
        for m in meetings where m.startedAt < cutoff && !m.isBusy && MeetingRecorder.shared.current?.id != m.id {
            var any = false
            for url in [m.micURL, m.systemURL, m.videoURL] where fm.fileExists(atPath: url.path) {
                if (try? fm.removeItem(at: url)) != nil { any = true }
            }
            if any {
                m.hasVideo = false
                removed += 1
            }
        }
        if removed > 0 {
            try? context.save()
            Audit.log(context, kind: "privacy", detail: "Deleted recordings of \(removed) meeting\(removed == 1 ? "" : "s") older than \(limit) days", space: .work)
        }
    }
}

/// Plain counts for Settings → Privacy → "What Shadow stores".
struct StorageSummary {
    var meetings = 0, recordings = 0, documents = 0, notes = 0, decisions = 0, commitments = 0, dictations = 0
    var bytes: Int64 = 0

    @MainActor
    static func load(_ context: ModelContext) -> StorageSummary {
        var s = StorageSummary()
        let meetings = (try? context.fetch(FetchDescriptor<Meeting>())) ?? []
        s.meetings = meetings.count
        s.recordings = meetings.filter { FileManager.default.fileExists(atPath: $0.micURL.path) }.count
        s.documents = (try? context.fetchCount(FetchDescriptor<StoredDocument>())) ?? 0
        s.notes = (try? context.fetchCount(FetchDescriptor<Note>())) ?? 0
        s.decisions = (try? context.fetchCount(FetchDescriptor<Decision>())) ?? 0
        s.commitments = (try? context.fetchCount(FetchDescriptor<TaskItem>())) ?? 0
        s.dictations = (try? context.fetchCount(FetchDescriptor<DictationEntry>())) ?? 0
        return s
    }

    /// Size of Shadow's data folder, without the downloaded AI models.
    static func diskUsage() async -> Int64 {
        await Task.detached(priority: .utility) {
            let root = FileStore.appSupport
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return Int64(0) }
            var total: Int64 = 0
            for case let url as URL in e {
                let p = url.path.lowercased()
                if p.contains("/models/") || p.contains("/runtime/") || p.contains("huggingface") { continue }
                if let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                    total += Int64(v.fileSize ?? 0)
                }
            }
            return total
        }.value
    }
}
