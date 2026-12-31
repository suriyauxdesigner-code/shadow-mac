import SwiftUI
import SwiftData
import AppKit

// MARK: - Screenshot inbox

struct ScreenshotInboxView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query(sort: \ScreenshotItem.takenAt, order: .reverse) private var all: [ScreenshotItem]
    @AppStorage("screenshotInbox") private var enabled = false
    @State private var inbox = ScreenshotInbox.shared
    @State private var filter = "Inbox"
    @State private var search = ""

    private var items: [ScreenshotItem] {
        all.filter { s in
            s.spaceRaw == space.rawValue &&
            (filter == "All" || (filter == "Inbox" ? s.status == "inbox" : s.status == "filed")) &&
            (search.isEmpty || s.ocrText.localizedCaseInsensitiveContains(search) || s.note.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    PageHeader(title: "Screenshot inbox", subtitle: "New screenshots land here with their text read out, ready to file as a task, feedback or document.")
                    Spacer()
                    Toggle("Collect screenshots", isOn: $enabled)
                }
                if enabled {
                    HStack(spacing: 8) {
                        Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(Theme.muted)
                        Text("Watching \(inbox.watching?.path ?? ScreenshotInbox.sourceFolder.path)").font(.sCaption).foregroundStyle(Theme.gray)
                        Button("Change…") { chooseFolder() }.buttonStyle(.shadowGhostSmall)
                    }
                } else {
                    Card {
                        HStack(spacing: 14) {
                            Image(systemName: "camera.viewfinder").font(.system(size: 22)).foregroundStyle(Theme.accentText)
                                .frame(width: 48, height: 48).background(Circle().fill(Theme.accentSoft))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Turn on to collect screenshots").font(.sBodyStrong)
                                Text("Shadow watches your screenshots folder (usually the Desktop). macOS may ask once for access to it. Only screenshots taken from now on are collected.")
                                    .font(.sCaption).foregroundStyle(Theme.gray)
                            }
                            Spacer()
                            Button("Turn on") { enabled = true }.buttonStyle(.shadowPrimarySmall)
                        }
                    }
                }
                HStack {
                    PillTabs(options: ["Inbox", "Filed", "All"], selection: $filter, title: { $0 }, count: { f in
                        let list = all.filter { $0.spaceRaw == space.rawValue }
                        switch f {
                        case "Inbox": return list.filter { $0.status == "inbox" }.count
                        case "Filed": return list.filter { $0.status == "filed" }.count
                        default: return nil
                        }
                    })
                    Spacer()
                    searchField($search, "Search text in screenshots")
                }
                if items.isEmpty {
                    EmptyState(icon: "photo.on.rectangle", title: filter == "Inbox" ? "Inbox is empty" : "Nothing here",
                               message: "Take a screenshot (⇧⌘4) and it shows up here within a few seconds.")
                        .frame(height: 280)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
                    ForEach(items) { item in ScreenshotCard(item: item, space: space) }
                }
            }
            .padding(32)
        }
        .onChange(of: enabled) {
            if enabled {
                UserDefaults.standard.set(Date(), forKey: "screenshotSince")
                ScreenshotInbox.shared.start(container: context.container)
            } else {
                ScreenshotInbox.shared.stop()
            }
        }
    }

    private func chooseFolder() {
        guard let url = Backup.chooseFolder(prompt: "Watch this folder") else { return }
        UserDefaults.standard.set(url.path, forKey: "screenshotFolder")
        ScreenshotInbox.shared.start(container: context.container)
    }
}

private struct ScreenshotCard: View {
    @Bindable var item: ScreenshotItem
    let space: Space
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let image = NSImage(contentsOf: item.fileURL) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(height: 170).frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onTapGesture { preview(image) }
            }
            HStack {
                Text(item.takenAt.formatted(date: .abbreviated, time: .shortened)).font(.sCaption).foregroundStyle(Theme.muted)
                Spacer()
                if item.status == "filed" { Pill(text: "Filed", color: Theme.accentText) }
            }
            if !item.ocrText.isEmpty {
                Text(item.ocrText).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(3)
            }
            TextField("Add a note…", text: $item.note).textFieldStyle(.shadow)
            HStack(spacing: 6) {
                Button { makeTask() } label: { Label("Task", systemImage: "checklist") }.buttonStyle(.shadowSecondarySmall)
                Button { makeFeedback() } label: { Label("Feedback", systemImage: "bubble.left") }.buttonStyle(.shadowSecondarySmall)
                Spacer()
                Menu {
                    Button { addToLibrary() } label: { Label("Add to Library", systemImage: "books.vertical") }
                    Button { copyToClipboard(item.ocrText); overlay?.showToast("Text copied") } label: { Label("Copy text", systemImage: "doc.on.doc") }
                        .disabled(item.ocrText.isEmpty)
                    Button { FileStore.revealInFinder(URL(fileURLWithPath: item.originalPath)) } label: { Label("Show original", systemImage: "folder") }
                    MenuDivider()
                    Button { item.status = item.status == "inbox" ? "filed" : "inbox" } label: {
                        Label(item.status == "inbox" ? "Mark as filed" : "Back to inbox", systemImage: "tray")
                    }
                    Button(role: .destructive) { remove() } label: { Label("Remove from Shadow", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.soft))
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    private var summary: String {
        let note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { return note }
        let first = item.ocrText.split(separator: "\n").first.map(String.init) ?? ""
        return first.isEmpty ? "Screenshot from \(item.takenAt.formatted(date: .abbreviated, time: .shortened))" : String(first.prefix(80))
    }

    private func makeTask() {
        let task = TaskItem(title: summary, space: space, origin: "screenshot")
        task.details = "Screenshot: \(item.fileURL.path)\n\n\(item.ocrText.prefix(800))"
        context.insert(task)
        item.status = "filed"
        try? context.save()
        overlay?.showToast("Task created")
    }

    private func makeFeedback() {
        let f = FeedbackEntry(screen: "", comment: summary, fromWho: "", space: space)
        f.response = ""
        context.insert(f)
        item.status = "filed"
        try? context.save()
        overlay?.showToast("Added to Feedback")
    }

    private func addToLibrary() {
        let report = DocumentPipeline.importFiles([item.fileURL], space: space, context: context)
        for doc in report.imported {
            Task { await DocumentPipeline.process(doc, context: context, analyze: false) }
        }
        item.status = "filed"
        try? context.save()
        overlay?.showToast(report.imported.isEmpty ? "Already in Library" : "Added to Library")
    }

    private func remove() {
        try? FileManager.default.removeItem(at: item.fileURL)
        context.delete(item)
        try? context.save()
    }

    private func preview(_ image: NSImage) {
        overlay?.present(width: 1000) {
            DialogFrame(title: "Screenshot", subtitle: item.takenAt.formatted(date: .long, time: .shortened)) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 12))
                        if !item.ocrText.isEmpty { Text(item.ocrText).font(.sBodyS).foregroundStyle(Theme.gray).textSelection(.enabled) }
                    }
                    .padding(.horizontal, 24).padding(.bottom, 24)
                }
            }
        }
    }
}

// MARK: - PRD vs design check

struct DesignCheckView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @Query(sort: \DesignCheck.createdAt, order: .reverse) private var checks: [DesignCheck]
    @State private var selectedID: UUID?
    @State private var filter: CoverageStatus?

    private var list: [DesignCheck] { checks.filter { $0.spaceRaw == space.rawValue } }
    private var selected: DesignCheck? { list.first { $0.id == selectedID } ?? list.first }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PRD vs design").font(.sTitleL)
                        Text("Does the design cover every requirement?").font(.sCaption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button { newCheck() } label: { Label("New check", systemImage: "plus") }.buttonStyle(.shadowPrimarySmall)
                }
                .padding(18)
                Hairline()
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(list) { c in
                            HoverRow(selected: selected?.id == c.id, height: 64) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(c.title).font(.sBodySStrong).foregroundStyle(Theme.ink).lineLimit(2)
                                    HStack(spacing: 8) {
                                        if c.status == "running" { Spinner(size: 10) }
                                        Text(summaryLine(c)).font(.sCaption).foregroundStyle(Theme.muted)
                                    }
                                }
                                .padding(.vertical, 8)
                            } action: { selectedID = c.id }
                            .shadowContextMenu {
                                Button(role: .destructive) { context.delete(c); try? context.save() } label: { Label("Delete check", systemImage: "trash") }
                            }
                        }
                    }
                    .padding(12)
                }
            }
            .frame(width: 320)
            .background(Theme.bg)
            Rectangle().fill(Theme.line).frame(width: 1)
            Group {
                if let c = selected { detail(c) } else {
                    EmptyState(icon: "rectangle.on.rectangle.angled", title: "Check a design against its PRD",
                               message: "Add the PRD and exported design frames (PNG or PDF) to your Library, then start a check. Every requirement and every piece of screen evidence is verified word for word.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func summaryLine(_ c: DesignCheck) -> String {
        if c.status == "running" { return c.statusDetail.isEmpty ? "Checking…" : c.statusDetail }
        if c.status == "failed" { return "Failed" }
        let r = c.results
        return "\(r.filter { $0.status == .covered }.count) covered · \(r.filter { $0.status == .missing }.count) missing · \(r.count) total"
    }

    private func detail(_ c: DesignCheck) -> some View {
        let results = c.results
        let shown = results.filter { filter == nil || $0.status == filter }
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    PageHeader(title: c.title, subtitle: "Started \(c.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    Spacer()
                    Menu {
                        Button { copyToClipboard(DesignCheckService.report(c)); overlay?.showToast("Report copied") } label: { Label("Copy report (Markdown)", systemImage: "doc.on.doc") }
                        Button { Task { await DesignCheckService.run(c, context: context) } } label: { Label("Run again", systemImage: "arrow.clockwise") }
                            .disabled(c.status == "running")
                        MenuDivider()
                        Button(role: .destructive) { context.delete(c); try? context.save() } label: { Label("Delete", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
                    }
                }
                if c.status == "running" {
                    HStack(spacing: 10) { Spinner(size: 14); Text(c.statusDetail).font(.sBodyS).foregroundStyle(Theme.gray) }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.accentSoft))
                }
                if c.status == "failed" {
                    ErrorBanner(message: c.statusDetail) {}
                }
                HStack(spacing: 10) {
                    ForEach(CoverageStatus.allCases) { s in
                        StatTile(value: "\(results.filter { $0.status == s }.count)", label: s.title, tint: coverageColor(s))
                            .onTapGesture { filter = filter == s ? nil : s }
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(filter == s ? coverageColor(s) : .clear, lineWidth: 1.5))
                    }
                }
                VStack(spacing: 10) {
                    ForEach(shown) { r in requirementRow(r, check: c) }
                }
            }
            .padding(28)
            .frame(maxWidth: 940, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func requirementRow(_ r: RequirementCheck, check: DesignCheck) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Pill(text: r.status.title, color: coverageColor(r.status))
                Text(r.requirement).font(.sBodyStrong).foregroundStyle(Theme.ink)
                Spacer()
                if r.status == .missing || r.status == .partial || r.status == .unclear {
                    Menu {
                        Button { makeTask(r, check: check) } label: { Label("Make a design task", systemImage: "checklist") }
                        Button { makeFeedback(r, check: check) } label: { Label("Ask the PM (feedback)", systemImage: "bubble.left") }
                    } label: {
                        Label("Follow up", systemImage: "arrow.turn.down.right").font(.sCaptionStrong).foregroundStyle(Theme.ink)
                            .padding(.horizontal, 9).frame(height: 26)
                            .background(Capsule().fill(Theme.soft))
                    }
                }
            }
            if let q = r.quote { QuoteBlock(quote: q, page: r.page, verified: r.verified) }
            if let screen = r.screen {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "rectangle.on.rectangle").font(.system(size: 11)).foregroundStyle(Theme.gray)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(screen).font(.sBodySStrong)
                        if let ev = r.evidence, !ev.isEmpty {
                            HStack(spacing: 6) {
                                Text("Shows: “\(ev)”").font(.sCaption).foregroundStyle(Theme.gray)
                                VerifiedBadge(verified: r.evidenceVerified)
                            }
                        }
                    }
                }
            }
            if let note = r.note, !note.isEmpty { Text(note).font(.sCaption).foregroundStyle(Theme.gray) }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }

    private func makeTask(_ r: RequirementCheck, check: DesignCheck) {
        let task = TaskItem(title: "Design: \(r.requirement)", space: space, origin: "check")
        task.sourceTitle = check.title
        task.sourceQuote = r.quote
        task.sourcePage = r.page
        task.verified = r.verified
        task.priority = r.status == .missing ? .high : .medium
        context.insert(task)
        try? context.save()
        overlay?.showToast("Task created")
    }

    private func makeFeedback(_ r: RequirementCheck, check: DesignCheck) {
        context.insert(FeedbackEntry(screen: r.screen ?? check.title, comment: "PRD vs design: \(r.requirement) — \(r.status.title.lowercased()). \(r.note ?? "")", fromWho: "Design check", space: space))
        try? context.save()
        overlay?.showToast("Added to Feedback")
    }

    private func newCheck() {
        let id = UUID()
        overlay?.present(id: id, width: 620) {
            NewDesignCheckDialog(space: space) { check in
                context.insert(check)
                try? context.save()
                selectedID = check.id
                overlay?.dismissModal(id)
                Task { await DesignCheckService.run(check, context: context) }
            }
        }
    }
}

func coverageColor(_ s: CoverageStatus) -> Color {
    switch s {
    case .covered: return Theme.accentText
    case .partial: return Theme.orange
    case .missing: return Theme.redText
    case .unclear: return Theme.gray
    }
}

private struct NewDesignCheckDialog: View {
    let space: Space
    var onStart: (DesignCheck) -> Void
    @Query(sort: \StoredDocument.importedAt, order: .reverse) private var docs: [StoredDocument]
    @State private var prd: StoredDocument?
    @State private var designs: Set<UUID> = []

    private var spaceDocs: [StoredDocument] { docs.filter { $0.spaceRaw == space.rawValue } }

    var body: some View {
        DialogFrame(title: "New PRD vs design check", subtitle: "Pick the PRD and the design frames from your Library.") {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    FieldCaption(text: "PRD")
                    Dropdown(selection: $prd, options: spaceDocs, noneTitle: "Choose the PRD", title: { $0.title })
                }
                VStack(alignment: .leading, spacing: 6) {
                    FieldCaption(text: "Design files (\(designs.count) selected)")
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(spaceDocs.filter { $0.id != prd?.id }) { d in
                                HStack(spacing: 10) {
                                    ShadowCheckbox(isOn: Binding(get: { designs.contains(d.id) },
                                                                 set: { on in if on { designs.insert(d.id) } else { designs.remove(d.id) } }))
                                    Image(systemName: TextExtractor.imageExts.contains(d.fileExtension) ? "photo" : "doc").font(.system(size: 11)).foregroundStyle(Theme.gray)
                                    Text(d.title).font(.sBodyS).lineLimit(1)
                                    Spacer()
                                    Text(d.fileExtension.uppercased()).font(.sMicro).foregroundStyle(Theme.muted)
                                }
                                .padding(.horizontal, 10).frame(height: 34)
                                .background(RoundedRectangle(cornerRadius: 8).fill(designs.contains(d.id) ? Theme.soft : .clear))
                                .contentShape(Rectangle())
                                .onTapGesture { if designs.contains(d.id) { designs.remove(d.id) } else { designs.insert(d.id) } }
                            }
                        }
                    }
                    .frame(height: 260)
                    .background(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
                }
                HStack {
                    Text("Tip: export each Figma frame as PNG so its text can be read.").font(.sCaption).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Start check") {
                        guard let prd else { return }
                        onStart(DesignCheck(title: prd.title, prdID: prd.id, designIDs: Array(designs), space: space))
                    }
                    .buttonStyle(.shadowPrimary)
                    .disabled(prd == nil || designs.isEmpty)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 22)
        }
    }
}
