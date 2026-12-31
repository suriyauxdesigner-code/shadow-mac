import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import Quartz

struct LibraryView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \StoredDocument.importedAt, order: .reverse) private var allDocs: [StoredDocument]

    @State private var selection: UUID?
    @State private var search = ""
    @State private var importing = false
    @State private var dropTargeted = false
    @State private var message: String?
    @State private var projectFilter: String?
    @State private var statusFilter = "all"

    private var spaceDocs: [StoredDocument] { allDocs.filter { $0.spaceRaw == space.rawValue } }
    private var projects: [String] { Array(Set(spaceDocs.map(\.project).filter { !$0.isEmpty })).sorted() }

    private var docs: [StoredDocument] {
        allDocs.filter { doc in
            guard doc.spaceRaw == space.rawValue else { return false }
            if let projectFilter, doc.project != projectFilter { return false }
            switch statusFilter {
            case "analyzed": if doc.status != "analyzed" { return false }
            case "new": if doc.status == "analyzed" { return false }
            default: break
            }
            if search.isEmpty { return true }
            return doc.title.localizedCaseInsensitiveContains(search)
                || doc.project.localizedCaseInsensitiveContains(search)
                || doc.fullText.localizedCaseInsensitiveContains(search)
        }
    }

    private var selected: StoredDocument? {
        guard let selection else { return nil }
        return allDocs.first { $0.id == selection }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Library").font(.sTitleL).foregroundStyle(Theme.ink)
                            Text("\(spaceDocs.count) document\(spaceDocs.count == 1 ? "" : "s") · originals kept read-only").font(.sCaption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button { importing = true } label: { Label("Add", systemImage: "plus") }
                            .buttonStyle(.shadowPrimarySmall)
                            .help("Add documents (⌘O)")
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.muted)
                        TextField("Search titles and full text", text: $search).textFieldStyle(.plain).font(.sBodyS)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line, lineWidth: 1))
                    HStack(spacing: 6) {
                        PillTabs(options: ["all", "analyzed", "new"], selection: $statusFilter, title: { f in
                            switch f { case "analyzed": return "Analysed"; case "new": return "Not analysed"; default: return "All" }
                        })
                        Spacer(minLength: 0)
                        if !projects.isEmpty {
                            FilterMenu(title: "Project", icon: "folder", options: projects, selection: $projectFilter, label: { $0 })
                        }
                    }
                }
                .padding(14)

                if let message {
                    Text(message).font(.sCaption).foregroundStyle(Theme.gray)
                        .padding(.horizontal, 12).padding(.bottom, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if docs.isEmpty {
                    dropHint
                } else {
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(docs) { doc in
                                DocumentRow(doc: doc)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selection == doc.id ? Theme.soft2 : Theme.card))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selection == doc.id ? Theme.line2 : Theme.line, lineWidth: 1))
                                    .contentShape(Rectangle())
                                    .onTapGesture { selection = doc.id }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                    }
                }
            }
            .frame(minWidth: 280, idealWidth: 320, maxWidth: 420)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [8]))
                        .padding(6)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                importURLs(urls)
                return true
            } isTargeted: { dropTargeted = $0 }

            Group {
                if let selected {
                    DocumentDetailView(doc: selected)
                        .id(selected.id)
                } else {
                    EmptyState(icon: "doc.text.magnifyingglass", title: "Pick a document",
                               message: "Drag PRDs, PDFs, Word files or screenshots into the list on the left. Shadow keeps the original untouched, reads the text, and finds your tasks.")
                }
            }
            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { importURLs(urls) }
        }
        .navActions(.importDocument, perform: { importing = true }, seed: { search = $0 })
    }

    private var dropHint: some View {
        VStack(spacing: 12) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 34)).foregroundStyle(Theme.muted)
            Text("Drop documents here").font(.sTitleM)
            Text("PDF, Word, text, Markdown and images (PNG, JPG, HEIC)").font(.sCaption).foregroundStyle(Theme.gray)
            Button("Choose files…") { importing = true }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func importURLs(_ urls: [URL]) {
        let report = DocumentPipeline.importFiles(urls, space: space, context: context)
        var parts: [String] = []
        if !report.imported.isEmpty { parts.append("Added \(report.imported.count) document(s).") }
        if !report.skipped.isEmpty { parts.append("Skipped: " + report.skipped.joined(separator: ", ")) }
        message = parts.joined(separator: " ")
        if let first = report.imported.first { selection = first.id }
    }
}

struct DocumentRow: View {
    var doc: StoredDocument

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.sTitleL).foregroundStyle(Theme.gray).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(doc.title).font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(2)
                HStack(spacing: 6) {
                    Text(doc.importedAt.formatted(date: .abbreviated, time: .omitted))
                    if !doc.project.isEmpty { Text("· \(doc.project)") }
                }
                .font(.sCaption).foregroundStyle(Theme.gray)
                statusLine
            }
        }
        .padding(.vertical, 4)
    }

    private var icon: String {
        switch doc.fileExtension {
        case "pdf": return "doc.richtext"
        case "docx", "doc", "rtf", "pages", "odt": return "doc.text"
        case let e where TextExtractor.imageExts.contains(e): return "photo"
        default: return "doc"
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        switch doc.status {
        case "extracting", "analyzing":
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(doc.statusDetail).font(.sMicro).foregroundStyle(Theme.gray).lineLimit(1)
            }
        case "analyzed":
            let count = doc.analysis?.tasks.count ?? 0
            Text("\(count) task\(count == 1 ? "" : "s") found").font(.sMicro).foregroundStyle(Theme.accent)
        case "failed":
            Text("Couldn’t read this file").font(.sMicro).foregroundStyle(Theme.danger)
        default:
            EmptyView()
        }
    }
}

// MARK: - Document detail

struct DocumentDetailView: View {
    @Bindable var doc: StoredDocument
    @Environment(\.modelContext) private var context

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview", tasks = "Tasks", feedback = "Feedback", screens = "Screens", text = "Text", original = "Original", proof = "Proof"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .overview
    @State private var showUnverified = UserDefaults.standard.object(forKey: "showUnverified") as? Bool ?? true
    @State private var integrity: Bool?
    @State private var addedMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
            PillTabs(options: Tab.allCases, selection: $tab, title: { $0.rawValue })
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            Hairline()
            content
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Title", text: $doc.title)
                .font(.sDisplay)
                .textFieldStyle(.plain)
            HStack(spacing: 10) {
                TextField("Project (e.g. Lune SDK)", text: $doc.project)
                    .textFieldStyle(.shadow)
                    .frame(width: 220)
                Text("\(doc.pages.count) \(doc.unitName.lowercased())(s) · \(FileStore.formattedSize(doc.sizeBytes))")
                    .font(.sCaption).foregroundStyle(Theme.gray)
                if doc.ocrUsed { Pill(text: "Read with OCR", color: .blue) }
                Spacer()
                if doc.isBusy {
                    ProgressView().controlSize(.small)
                    Text(doc.statusDetail).font(.sCaption).foregroundStyle(Theme.gray)
                } else {
                    Button {
                        Task {
                            if doc.pages.isEmpty || doc.status == "failed" {
                                await DocumentPipeline.process(doc, context: context, analyze: true)
                            } else {
                                await DocumentPipeline.analyze(doc, context: context)
                            }
                        }
                    } label: {
                        Label(doc.analysisData == nil ? "Analyse with AI" : "Re-analyse", systemImage: "sparkles")
                    }
                    .buttonStyle(.shadowPrimary)
                }
            }
            if !doc.isBusy, !doc.statusDetail.isEmpty {
                Text(doc.statusDetail).font(.sCaption).foregroundStyle(Theme.danger).textSelection(.enabled)
            }
        }
    }

    // MARK: Tabs

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .overview: ScrollView { overviewTab.padding(24) }
        case .tasks: ScrollView { tasksTab.padding(24) }
        case .feedback: ScrollView { feedbackTab.padding(24) }
        case .screens: ScrollView { screensTab.padding(24) }
        case .text: ScrollView { textTab.padding(24) }
        case .original: QuickLookPreview(url: doc.fileURL)
        case .proof: ScrollView { proofTab.padding(24) }
        }
    }

    private var analysis: DocumentAnalysis? { doc.analysis }

    private var noAnalysis: some View {
        EmptyState(icon: "sparkles", title: doc.isBusy ? "Working on it…" : "Not analysed yet",
                   message: doc.isBusy ? doc.statusDetail
                       : "Click “Analyse with AI”. Every result comes with a quote from the document, checked word for word.")
            .frame(minHeight: 300)
    }

    private var accuracyNote: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.shield").foregroundStyle(Theme.accent)
            Text("Each item shows the exact quote it came from. “Verified” means Shadow found that quote word for word in this document.")
            Spacer()
            Toggle("Show unverified", isOn: $showUnverified)
                .toggleStyle(.switch).controlSize(.mini)
        }
        .font(.sCaption).foregroundStyle(Theme.gray)
    }

    @ViewBuilder
    private var overviewTab: some View {
        if let analysis {
            VStack(alignment: .leading, spacing: 18) {
                accuracyNote
                if !analysis.overview.isEmpty {
                    Card("Overview", subtitle: "Written only from the verified points below") {
                        Text(analysis.overview).textSelection(.enabled)
                    }
                }
                Card("Key points") {
                    let points = analysis.points.filter { showUnverified || $0.verified }
                    if points.isEmpty { Text("No points found.").foregroundStyle(Theme.gray) }
                    ForEach(points) { point in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(point.text).fixedSize(horizontal: false, vertical: true)
                            if let quote = point.quote {
                                QuoteBlock(quote: quote, page: point.page, unit: doc.unitName, verified: point.verified)
                            }
                        }
                        if point.id != points.last?.id { Hairline() }
                    }
                }
                Text("Analysed with \(analysis.model) on \(analysis.createdAt.shortDayTime)")
                    .font(.sMicro).foregroundStyle(Theme.muted)
            }
        } else {
            noAnalysis
        }
    }

    @ViewBuilder
    private var tasksTab: some View {
        if let analysis {
            VStack(alignment: .leading, spacing: 18) {
                accuracyNote
                let tasks = analysis.tasks.filter { showUnverified || $0.verified }
                HStack {
                    Button {
                        let n = DocumentPipeline.addToTasks(tasks.filter(\.verified), from: doc, context: context)
                        addedMessage = n == 0 ? "Those tasks are already in your list." : "Added \(n) verified task(s) to Tasks."
                    } label: {
                        Label("Add all verified tasks", systemImage: "plus.circle.fill")
                    }
                    .buttonStyle(.shadowPrimary)
                    .disabled(!tasks.contains(where: \.verified))
                    if let addedMessage { Text(addedMessage).font(.sCaption).foregroundStyle(Theme.gray) }
                }
                Card("Tasks for you", subtitle: "Things this document asks you to do") {
                    if tasks.isEmpty { Text("No tasks found in this document.").foregroundStyle(Theme.gray) }
                    ForEach(tasks) { item in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.title).font(.sBodyStrong)
                                if !item.details.isEmpty { Text(item.details).font(.sBodyS).foregroundStyle(Theme.gray) }
                                HStack(spacing: 6) {
                                    if let owner = item.owner { Pill(text: "Owner: \(owner)", color: .purple) }
                                    if let due = item.due { Pill(text: "Due: \(due)", color: .blue) }
                                }
                                if let quote = item.quote {
                                    QuoteBlock(quote: quote, page: item.page, unit: doc.unitName, verified: item.verified)
                                }
                            }
                            Spacer()
                            Button("Add") {
                                let n = DocumentPipeline.addToTasks([item], from: doc, context: context)
                                addedMessage = n == 0 ? "“\(item.title)” is already in your list." : "Added “\(item.title)”."
                            }
                        }
                        if item.id != tasks.last?.id { Hairline() }
                    }
                }
            }
        } else {
            noAnalysis
        }
    }

    @ViewBuilder
    private var feedbackTab: some View {
        if let analysis {
            VStack(alignment: .leading, spacing: 18) {
                accuracyNote
                let items = analysis.feedback.filter { showUnverified || $0.verified }
                ForEach(["gap", "risk", "question", "conflict"], id: \.self) { kind in
                    let group = items.filter { $0.kind == kind }
                    if !group.isEmpty {
                        Card(feedbackTitle(kind), subtitle: feedbackSubtitle(kind)) {
                            ForEach(group) { item in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(item.text).fixedSize(horizontal: false, vertical: true)
                                    if let quote = item.quote {
                                        QuoteBlock(quote: quote, page: item.page, unit: doc.unitName, verified: item.verified)
                                    }
                                }
                                if item.id != group.last?.id { Hairline() }
                            }
                        }
                    }
                }
                let other = items.filter { !["gap", "risk", "question", "conflict"].contains($0.kind) }
                if !other.isEmpty {
                    Card("Other notes") {
                        ForEach(other) { item in Text(item.text) }
                    }
                }
                if items.isEmpty { Text("No feedback for this document.").foregroundStyle(Theme.gray) }
            }
        } else {
            noAnalysis
        }
    }

    private func feedbackTitle(_ kind: String) -> String {
        switch kind {
        case "gap": return "Gaps and unclear requirements"
        case "risk": return "Risks"
        case "question": return "Questions to ask the PM"
        default: return "Contradictions"
        }
    }

    private func feedbackSubtitle(_ kind: String) -> String {
        switch kind {
        case "gap": return "Things the document doesn’t fully define"
        case "risk": return "What could go wrong"
        case "question": return "Bring these to your next sync"
        default: return "Places where the document disagrees with itself"
        }
    }

    @ViewBuilder
    private var screensTab: some View {
        if let analysis {
            VStack(alignment: .leading, spacing: 18) {
                accuracyNote
                let screens = analysis.screens.filter { showUnverified || $0.verified }
                Card("Screens and states to design", subtitle: "Screens come from the document; extra states are AI suggestions") {
                    if screens.isEmpty { Text("No screens found.").foregroundStyle(Theme.gray) }
                    ForEach(screens) { screen in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(screen.screen).font(.sBodyStrong)
                            if !screen.states.isEmpty {
                                FlowChips(items: screen.states)
                            }
                            if let quote = screen.quote {
                                QuoteBlock(quote: quote, page: screen.page, unit: doc.unitName, verified: screen.verified)
                            }
                        }
                        if screen.id != screens.last?.id { Hairline() }
                    }
                }
                Button {
                    let lines = screens.map { s in "\(s.screen): " + s.states.joined(separator: ", ") }
                    copyToClipboard(lines.joined(separator: "\n"))
                } label: {
                    Label("Copy checklist", systemImage: "doc.on.doc")
                }
                .disabled(screens.isEmpty)
            }
        } else {
            noAnalysis
        }
    }

    @ViewBuilder
    private var textTab: some View {
        if doc.pages.isEmpty {
            EmptyState(icon: "text.alignleft", title: "No text yet",
                       message: doc.isBusy ? "Reading the file…" : "Shadow hasn’t read this file yet.")
        } else {
            VStack(alignment: .leading, spacing: 18) {
                Text("This is the exact text copied from the file. The AI only ever reads this.")
                    .font(.sCaption).foregroundStyle(Theme.gray)
                ForEach(Array(doc.pages.enumerated()), id: \.offset) { index, page in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(doc.unitName) \(index + 1)").font(.sCaptionStrong).foregroundStyle(Theme.gray)
                        Text(page.isEmpty ? "(no text on this \(doc.unitName.lowercased()))" : page)
                            .font(.sBodyS)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Hairline()
                }
            }
        }
    }

    private var proofTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            Card("Original file", subtitle: "Stored read-only and never modified") {
                LabeledContent("File name", value: doc.originalFileName)
                LabeledContent("Imported", value: doc.importedAt.shortDayTime)
                LabeledContent("Size", value: FileStore.formattedSize(doc.sizeBytes))
                LabeledContent("SHA-256 fingerprint") {
                    Text(doc.sha256).font(.sMono).textSelection(.enabled)
                }
                HStack {
                    Button("Check it hasn’t changed") {
                        integrity = DocumentPipeline.verifyIntegrity(doc, context: context)
                    }
                    Button("Show in Finder") { FileStore.revealInFinder(doc.fileURL) }
                    Button("Copy fingerprint") { copyToClipboard(doc.sha256) }
                    if let integrity {
                        Label(integrity ? "Unchanged since import" : "File has changed!",
                              systemImage: integrity ? "checkmark.seal.fill" : "xmark.octagon.fill")
                            .foregroundStyle(integrity ? Theme.accent : Theme.danger)
                    }
                }
            }
            Card("What the fingerprint proves") {
                Text("The SHA-256 fingerprint is unique to this exact file. If even one character changed, the fingerprint would be completely different. Anyone can recompute it from the original file to confirm it’s the same one you received.")
                    .font(.sBodyS).foregroundStyle(Theme.gray)
            }
        }
    }
}

struct FlowChips: View {
    var items: [String]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.self) { item in
                Pill(text: item, color: .blue)
            }
        }
    }
}

/// Shows the original file with macOS Quick Look (PDF, Word, images…).
struct QuickLookPreview: NSViewRepresentable {
    var url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) as URL? != url {
            view.previewItem = url as NSURL
        }
    }
}
