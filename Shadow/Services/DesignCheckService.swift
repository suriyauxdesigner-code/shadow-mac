import Foundation
import SwiftData

/// PRD vs design check: pulls testable requirements (with verified quotes) from a PRD,
/// then checks each one against the text on the design screens (OCR), with verified evidence.
@MainActor
enum DesignCheckService {
    private struct RawReq: Decodable { var text: String?; var quote: String? }
    private struct RawReqs: Decodable { var requirements: [RawReq]? }
    private struct RawResult: Decodable {
        var id: Int?
        var status: String?
        var screen: String?
        var evidence: String?
        var note: String?
    }
    private struct RawResults: Decodable { var results: [RawResult]? }

    private struct Screen {
        var name: String
        var text: String
        var normalized: String
    }

    static func run(_ check: DesignCheck, context: ModelContext) async {
        let docs = (try? context.fetch(FetchDescriptor<StoredDocument>())) ?? []
        guard let prd = docs.first(where: { $0.id == check.prdID }) else {
            check.status = "failed"; check.statusDetail = "The PRD is no longer in your Library."; return
        }
        let designs = docs.filter { check.designIDs.contains($0.id) }
        do {
            check.status = "running"
            if prd.pages.isEmpty || designs.contains(where: { $0.pages.isEmpty }) {
                check.statusDetail = "Reading files…"
                for d in [prd] + designs where d.pages.isEmpty { await DocumentPipeline.extract(d, context: context) }
            }

            // 1. Requirements from the PRD.
            check.statusDetail = "Finding requirements in the PRD…"
            let normalizedPages = prd.pages.map(Grounding.normalize)
            var requirements: [RequirementCheck] = []
            for excerpt in DocumentPipeline.makeChunks(prd.pages, unit: prd.unitName, maxChars: 9000) {
                let raw = try await AISettings.client.json(RawReqs.self, system: Prompts.requirementsSystem,
                                                           user: "PRD: \(prd.title)\n\nTEXT START\n\(excerpt)\nTEXT END", numCtx: 16384)
                for r in raw.requirements ?? [] {
                    guard let text = r.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                    let page = Grounding.locate(r.quote, in: normalizedPages)
                    requirements.append(RequirementCheck(requirement: text, quote: r.quote, page: page, verified: page != nil,
                                                         statusRaw: "unclear", screen: nil, evidence: nil, evidenceVerified: false, note: nil))
                }
            }
            requirements = DocumentPipeline.dedupe(requirements) { $0.requirement.lowercased() }
            if !(UserDefaults.standard.object(forKey: "showUnverified") as? Bool ?? true) {
                requirements = requirements.filter { $0.verified }
            }

            // 2. Screens (each page of each design file is one screen).
            var screens: [Screen] = []
            for d in designs {
                for (i, page) in d.pages.enumerated() {
                    let name = d.pages.count > 1 ? "\(d.title) · \(d.unitName) \(i + 1)" : d.title
                    screens.append(Screen(name: name, text: page, normalized: Grounding.normalize(page)))
                }
            }
            guard !screens.isEmpty else { throw RuntimeError("The design files have no readable text. Export frames as PNG or PDF with visible text.") }

            // 3. Check in small batches with the most relevant screens.
            var index = 0
            while index < requirements.count {
                let batch = Array(requirements[index..<min(requirements.count, index + 5)])
                check.statusDetail = "Checking requirements \(index + 1)–\(index + batch.count) of \(requirements.count)…"
                let relevant = topScreens(for: batch.map(\.requirement).joined(separator: " "), in: screens, limit: 4)
                var input = "REQUIREMENTS\n"
                for (i, r) in batch.enumerated() { input += "\(i + 1). \(r.requirement)\n" }
                input += "\nSCREENS\n"
                for s in relevant { input += "=== \(s.name) ===\n\(s.text.prefix(2500))\n\n" }
                let raw = try await AISettings.client.json(RawResults.self, system: Prompts.coverageSystem, user: input, numCtx: 16384)
                for r in raw.results ?? [] {
                    guard let id = r.id, id >= 1, id <= batch.count else { continue }
                    var item = batch[id - 1]
                    let status = CoverageStatus(rawValue: (r.status ?? "").lowercased()) ?? .unclear
                    item.statusRaw = status.rawValue
                    item.screen = r.screen
                    item.evidence = r.evidence
                    item.note = r.note
                    if let ev = r.evidence, !ev.isEmpty {
                        let screen = relevant.first(where: { $0.name == r.screen }) ?? relevant.first(where: { Grounding.contains(ev, in: $0.text) })
                        item.evidenceVerified = screen.map { Grounding.contains(ev, in: $0.text) } ?? false
                        if item.screen == nil { item.screen = screen?.name }
                    }
                    // Claims of coverage without real evidence are downgraded.
                    if (status == .covered || status == .partial) && !item.evidenceVerified {
                        item.statusRaw = CoverageStatus.unclear.rawValue
                        item.note = (item.note.map { $0 + " " } ?? "") + "(Evidence not found on the screen, so marked unclear.)"
                    }
                    if let pos = requirements.firstIndex(where: { $0.id == item.id }) { requirements[pos] = item }
                }
                index += batch.count
                check.results = requirements
                try? context.save()
            }
            check.results = requirements
            check.status = "ready"
            check.statusDetail = ""
            Audit.log(context, kind: "check", detail: "PRD vs design check finished for “\(check.title)”", space: check.space)
            try? context.save()
        } catch {
            check.status = "failed"
            check.statusDetail = error.localizedDescription
            try? context.save()
        }
    }

    private static func topScreens(for text: String, in screens: [Screen], limit: Int) -> [Screen] {
        let terms = Set(Grounding.normalize(text).split(separator: " ").map(String.init).filter { $0.count > 3 })
        let scored = screens.map { s -> (Screen, Int) in
            (s, terms.filter { s.normalized.contains($0) }.count)
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    static func report(_ check: DesignCheck) -> String {
        var lines = ["# PRD vs design: \(check.title)", ""]
        for status in CoverageStatus.allCases {
            let items = check.results.filter { $0.status == status }
            guard !items.isEmpty else { continue }
            lines.append("## \(status.title) (\(items.count))")
            for r in items {
                var line = "- \(r.requirement)"
                if let s = r.screen { line += " — \(s)" }
                if let n = r.note, !n.isEmpty { line += ". \(n)" }
                lines.append(line)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

extension DesignCheck {
    var space: Space { Space(rawValue: spaceRaw) ?? .work }
}
