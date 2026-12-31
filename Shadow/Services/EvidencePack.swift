import Foundation
import AppKit
import SwiftData

/// Builds paginated PDF evidence packs (A4) from decisions and meetings, with source fingerprints.
enum EvidencePack {
    private static let ink = NSColor(hex: 0x111827)
    private static let gray = NSColor(hex: 0x6B7280)
    private static let green = NSColor(hex: 0x15803D)
    private static let amber = NSColor(hex: 0xC2410C)

    private static func font(_ weight: String, _ size: CGFloat) -> NSFont {
        NSFont(name: "InstrumentSans-\(weight)", size: size) ?? NSFont.systemFont(ofSize: size, weight: weight == "Regular" ? .regular : .semibold)
    }

    private final class Builder {
        let out = NSMutableAttributedString()

        func add(_ text: String, font: NSFont, color: NSColor = EvidencePack.ink, spacingAfter: CGFloat = 6, indent: CGFloat = 0) {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = spacingAfter
            style.lineSpacing = 2
            style.firstLineHeadIndent = indent
            style.headIndent = indent
            out.append(NSAttributedString(string: text + "\n", attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style]))
        }

        func title(_ t: String) { add(t, font: EvidencePack.font("SemiBold", 22), spacingAfter: 4) }
        func heading(_ t: String) { add(t, font: EvidencePack.font("SemiBold", 15), spacingAfter: 6) }
        func sub(_ t: String) { add(t, font: EvidencePack.font("Medium", 12), spacingAfter: 4) }
        func body(_ t: String) { add(t, font: EvidencePack.font("Regular", 11)) }
        func meta(_ t: String) { add(t, font: EvidencePack.font("Regular", 9.5), color: EvidencePack.gray) }
        func quote(_ t: String, verified: Bool, source: String) {
            add("“\(t)”", font: EvidencePack.font("Regular", 10.5), spacingAfter: 2, indent: 14)
            add("\(verified ? "✓ Verified word for word" : "⚠ Not found word for word") · \(source)",
                font: EvidencePack.font("Medium", 9), color: verified ? EvidencePack.green : EvidencePack.amber, spacingAfter: 10, indent: 14)
        }
        func gap() { add(" ", font: EvidencePack.font("Regular", 6), spacingAfter: 0) }
    }

    @MainActor
    static func decisions(_ items: [Decision], title: String, context: ModelContext) throws -> URL {
        let b = Builder()
        let docs = (try? context.fetch(FetchDescriptor<StoredDocument>())) ?? []
        let audit = (try? context.fetch(FetchDescriptor<AuditEvent>(sortBy: [SortDescriptor(\.at)]))) ?? []
        b.title(title)
        b.meta("Evidence pack · generated \(Date().formatted(date: .long, time: .shortened)) by Shadow on this Mac")
        b.meta("\(items.count) decision\(items.count == 1 ? "" : "s"). Quotes are checked word for word against the original sources.")
        b.gap()
        var usedDocs: [UUID: StoredDocument] = [:]
        for (i, d) in items.enumerated() {
            b.heading("\(i + 1). \(d.title)")
            b.meta("\(d.status.title) · \(d.decidedAt.formatted(date: .long, time: .omitted))\(d.decidedBy.isEmpty ? "" : " · by \(d.decidedBy)")\(d.project.isEmpty ? "" : " · \(d.project)") · impact \(d.impact.title)")
            if !d.context.isEmpty { b.sub("Context"); b.body(d.context) }
            if !d.outcome.isEmpty { b.sub("Decision"); b.body(d.outcome) }
            if !d.rationale.isEmpty { b.sub("Why"); b.body(d.rationale) }
            if !d.alternatives.isEmpty { b.sub("Options considered"); b.body(d.alternatives.map { "• \($0)" }.joined(separator: "\n")) }
            let ev = d.evidence
            if !ev.isEmpty {
                b.sub("Evidence")
                for e in ev {
                    b.quote(e.quote, verified: e.verified, source: "\(e.sourceTitle)\(e.location.isEmpty ? "" : " · \(e.location)")")
                    if e.kind == "document", let id = e.sourceID, let doc = docs.first(where: { $0.id == id }) { usedDocs[id] = doc }
                }
            }
            let history = audit.filter { $0.detail.contains(d.title) }
            if !history.isEmpty {
                b.sub("History")
                for h in history.prefix(12) { b.meta("\(h.at.formatted(date: .abbreviated, time: .shortened)) — \(h.detail)") }
            }
            b.gap()
        }
        if !usedDocs.isEmpty {
            b.heading("Source files")
            b.meta("Each original is stored read-only. The fingerprint (SHA-256) is checked again now; a match proves the file is unchanged since import.")
            for doc in usedDocs.values.sorted(by: { $0.title < $1.title }) {
                let current = (try? FileStore.sha256(of: doc.fileURL)) ?? ""
                let ok = current == doc.sha256
                b.sub(doc.title)
                b.meta("Imported \(doc.importedAt.formatted(date: .abbreviated, time: .shortened)) · \(doc.originalFileName)")
                b.meta("SHA-256 \(doc.sha256)")
                b.add(ok ? "✓ Unchanged since import" : "⚠ Fingerprint does not match", font: font("Medium", 9),
                      color: ok ? green : amber, spacingAfter: 8)
            }
        }
        return try render(b.out, name: title)
    }

    @MainActor
    static func meeting(_ m: Meeting) throws -> URL {
        let b = Builder()
        b.title(m.title)
        b.meta("\(m.startedAt.formatted(date: .long, time: .shortened)) · \(formatDuration(m.duration))\(m.appName.isEmpty ? "" : " · \(m.appName)")")
        b.meta("Meeting evidence pack · generated \(Date().formatted(date: .long, time: .shortened)) by Shadow. Times refer to the recording.")
        b.gap()
        if let n = m.notes {
            if !n.summary.isEmpty { b.heading("Summary"); b.body(n.summary); b.gap() }
            func items(_ title: String, _ list: [MeetingItem]) {
                guard !list.isEmpty else { return }
                b.heading(title)
                for item in list {
                    b.body("• \(item.text)")
                    if let q = item.quote { b.quote(q, verified: item.verified, source: item.time.map { "at \(formatClock($0))" } ?? "transcript") }
                }
                b.gap()
            }
            items("Decisions", n.decisions)
            if !n.actions.isEmpty {
                b.heading("Action items")
                for a in n.actions {
                    b.body("• \(a.title)\(a.owner.map { " — \($0)" } ?? "")\(a.due.map { " (due \($0))" } ?? "")")
                    if let q = a.quote { b.quote(q, verified: a.verified, source: a.time.map { "at \(formatClock($0))" } ?? "transcript") }
                }
                b.gap()
            }
            items("Key points", n.points)
            items("Open questions", n.questions)
        }
        b.heading("Transcript")
        for line in m.transcript {
            b.add("[\(formatClock(line.start))] \(line.speaker): \(line.text)", font: font("Regular", 9.5), spacingAfter: 3)
        }
        return try render(b.out, name: m.title)
    }

    /// Paginates the text onto A4 pages and saves a PDF in Exports.
    @MainActor
    private static func render(_ text: NSAttributedString, name: String) throws -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let url = FileStore.backups.appendingPathComponent("\(safe) – evidence \(Date().formatted(.iso8601.year().month().day())).pdf")
        try? FileManager.default.removeItem(at: url)

        let paper = NSSize(width: 595, height: 842)
        let margin: CGFloat = 54
        let info = NSPrintInfo()
        info.paperSize = paper
        info.topMargin = margin
        info.bottomMargin = margin
        info.leftMargin = margin
        info.rightMargin = margin
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL.rawValue] = url

        let width = paper.width - margin * 2
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.textStorage?.setAttributedString(text)
        view.isEditable = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        let used = view.layoutManager?.usedRect(for: view.textContainer!).height ?? 100
        view.frame = NSRect(x: 0, y: 0, width: width, height: max(100, used + 20))

        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run(), FileManager.default.fileExists(atPath: url.path) else {
            throw RuntimeError("Couldn’t create the PDF.")
        }
        return url
    }
}
