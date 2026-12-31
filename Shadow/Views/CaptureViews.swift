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
