import SwiftUI
import SwiftData

struct NotesView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \Note.updatedAt, order: .reverse) private var allNotes: [Note]
    @State private var selection: UUID?
    @State private var search = ""
    @State private var projectFilter: String?
    @AppStorage("notesSort") private var sort = "edited"

    private var spaceNotes: [Note] { allNotes.filter { $0.spaceRaw == space.rawValue } }
    private var projects: [String] { Array(Set(spaceNotes.map(\.project).filter { !$0.isEmpty })).sorted() }

    private var notes: [Note] {
        spaceNotes.filter { note in
            if let projectFilter, note.project != projectFilter { return false }
            if search.isEmpty { return true }
            return note.title.localizedCaseInsensitiveContains(search) || note.body.localizedCaseInsensitiveContains(search)
        }
        .sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            switch sort {
            case "created": return a.createdAt > b.createdAt
            case "title": return a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle) == .orderedAscending
            default: return a.updatedAt > b.updatedAt
            }
        }
    }

    private var selected: Note? {
        guard let selection else { return nil }
        return allNotes.first { $0.id == selection }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Notes").font(.sTitleL).foregroundStyle(Theme.ink)
                        Text("\(spaceNotes.count) in \(space.title)").font(.sCaption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button { newNote() } label: { Image(systemName: "square.and.pencil") }
                        .buttonStyle(IconButtonStyle())
                        .help("New note (⌘N)")
                        .keyboardShortcut("n", modifiers: .command)
                }
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    TextField("Search notes", text: $search).textFieldStyle(.plain).font(.sBodyS)
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
                HStack(spacing: 8) {
                    if !projects.isEmpty {
                        FilterMenu(title: "Project", icon: "folder", options: projects, selection: $projectFilter, label: { $0 })
                    }
                    Spacer()
                    Menu {
                        Button("Last edited") { sort = "edited" }
                        Button("Created") { sort = "created" }
                        Button("Title") { sort = "title" }
                    } label: {
                        Label(sort == "title" ? "Title" : (sort == "created" ? "Created" : "Last edited"), systemImage: "arrow.up.arrow.down")
                            .font(.sCaption).foregroundStyle(Theme.gray)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                }

                if notes.isEmpty {
                    EmptyState(icon: "note.text", title: search.isEmpty ? "No notes yet" : "No matches",
                               message: search.isEmpty ? "Press ⌘N to write your first note." : "Try another word.")
                } else {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(notes) { note in
                                NoteCard(note: note, selected: note.id == selection)
                                    .onTapGesture { selection = note.id }
                                    .shadowContextMenu {
                                        Button(note.pinned ? "Unpin" : "Pin") { note.pinned.toggle() }
                                        Button("Duplicate") { duplicate(note) }
                                        Button("Copy text") { copyToClipboard(note.body) }
                                        MenuDivider()
                                        Button("Delete", role: .destructive) { delete(note) }
                                    }
                            }
                        }
                        .padding(.bottom, 16)
                    }
                }
            }
            .padding(16)
            .frame(width: 320)
            .background(Theme.bg)

            Rectangle().fill(Theme.line).frame(width: 1)

            Group {
                if let selected {
                    NoteEditor(note: selected, space: space, onDelete: { delete(selected) }, onDuplicate: { duplicate(selected) })
                        .id(selected.id)
                } else {
                    EmptyState(icon: "square.and.pencil", title: "Select or create a note",
                               message: "Notes stay in the \(space.title) space. Turn checklist lines into tasks with one click.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navActions(.newNote, perform: newNote, seed: { search = $0 })
        .onAppear { if selection == nil { selection = notes.first?.id } }
    }

    private func newNote() {
        let note = Note(space: space)
        note.project = projectFilter ?? ""
        context.insert(note)
        selection = note.id
    }

    private func duplicate(_ note: Note) {
        let copy = Note(title: note.title.isEmpty ? "" : note.title + " (copy)", body: note.body, space: space)
        copy.project = note.project
        context.insert(copy)
        selection = copy.id
    }

    private func delete(_ note: Note) {
        if selection == note.id { selection = nil }
        Audit.log(context, kind: "note", detail: "Deleted note “\(note.displayTitle)”", space: space)
        context.delete(note)
    }
}

struct NoteCard: View {
    @Bindable var note: Note
    var selected: Bool

    private var preview: String {
        note.body.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .prefix(2).joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if note.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Theme.orange) }
                Text(note.displayTitle).font(.sBodyStrong).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer()
                Text(note.updatedAt.formatted(.relative(presentation: .named))).font(.sMicro).foregroundStyle(Theme.muted)
            }
            if !preview.isEmpty {
                Text(preview).font(.sCaption).foregroundStyle(Theme.gray).lineLimit(2)
            }
            if !note.project.isEmpty { ProjectChip(name: note.project) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Theme.soft2 : Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(selected ? Theme.line2 : Theme.line, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

struct NoteEditor: View {
    @Bindable var note: Note
    let space: Space
    var onDelete: () -> Void
    var onDuplicate: () -> Void

    @Environment(\.modelContext) private var context
    @State private var recapBusy = false
    @State private var recap: TextSheetItem?
    @State private var error: String?
    @State private var message: String?

    private var wordCount: Int { note.body.split { $0.isWhitespace || $0.isNewline }.count }

    /// Lines that look like to-dos: "- [ ] …", "[ ] …", "TODO …", "→ …".
    private var todoLines: [String] {
        note.body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.compactMap { line in
            for prefix in ["- [ ] ", "* [ ] ", "[ ] ", "TODO: ", "TODO ", "Todo: ", "→ ", "-> "] where line.hasPrefix(prefix) {
                let rest = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return rest.isEmpty ? nil : rest
            }
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Button { note.pinned.toggle() } label: {
                    Label(note.pinned ? "Pinned" : "Pin", systemImage: note.pinned ? "pin.fill" : "pin")
                }
                .buttonStyle(.shadowSecondarySmall)
                HStack(spacing: 8) {
                    Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(Theme.muted)
                    TextField("Project", text: $note.project).textFieldStyle(.plain).font(.sBodyS).frame(width: 140)
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.soft))
                Spacer()
                Button {
                    makeTasks()
                } label: {
                    Label(todoLines.isEmpty ? "Make tasks" : "Make \(todoLines.count) task\(todoLines.count == 1 ? "" : "s")", systemImage: "checklist")
                }
                .disabled(todoLines.isEmpty)
                .help("Turns lines starting with “- [ ]”, “[ ]”, “TODO” or “→” into tasks")
                Button {
                    Task { await makeRecap() }
                } label: {
                    if recapBusy { ProgressView().controlSize(.small) } else { Label("Recap", systemImage: "paperplane") }
                }
                .disabled(recapBusy || note.body.count < 20)
                .help("Turn these notes into a short Slack recap (decisions and next steps)")
                Menu {
                    Button("Copy text") { copyToClipboard(note.body) }
                    Button("Copy as Markdown") { copyToClipboard("# \(note.displayTitle)\n\n\(note.body)") }
                    Button("Duplicate") { onDuplicate() }
                    MenuDivider()
                    Button("Delete note", role: .destructive) { onDelete() }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 30, height: 30)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }

            TextField("Untitled note", text: $note.title)
                .font(.sDisplay)
                .textFieldStyle(.plain)

            HStack(spacing: 12) {
                Text("Edited \(note.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                Text("·")
                Text("\(wordCount) words")
                if !todoLines.isEmpty {
                    Text("·")
                    Text("\(todoLines.count) to-do line\(todoLines.count == 1 ? "" : "s")").foregroundStyle(Theme.accentText)
                }
                if let message {
                    Text("·")
                    Text(message).foregroundStyle(Theme.accentText)
                }
            }
            .font(.sCaption)
            .foregroundStyle(Theme.muted)

            if let error { ErrorBanner(message: error) { self.error = nil } }

            TextEditor(text: $note.body)
                .font(.custom("InstrumentSans-Regular", size: 15))
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .overlay(alignment: .topLeading) {
                    if note.body.isEmpty {
                        Text("Start writing… Tip: lines starting with “- [ ]” can become tasks.")
                            .font(.custom("InstrumentSans-Regular", size: 15))
                            .foregroundStyle(Theme.muted)
                            .padding(.leading, 4)
                            .allowsHitTesting(false)
                    }
                }
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 24)
        .frame(maxWidth: 960, alignment: .leading)
                .frame(maxWidth: .infinity)
        .frame(maxWidth: .infinity, alignment: .center)
        .onChange(of: note.body) { note.updatedAt = Date() }
        .onChange(of: note.title) { note.updatedAt = Date() }
        .shadowSheet(item: $recap, width: 620) { item in
            TextResultSheet(title: "Recap message", text: item.text)
        }
    }

    private func makeTasks() {
        var count = 0
        for line in todoLines {
            if let task = TaskService.makeTask(from: line, space: space, origin: "note", context: context) {
                if task.project.isEmpty { task.project = note.project }
                count += 1
            }
        }
        // Tick the lines so they aren't added twice.
        let swaps: [(String, String)] = [("- [ ] ", "- [x] "), ("* [ ] ", "* [x] "), ("[ ] ", "[x] "),
                                         ("TODO: ", "✓ "), ("TODO ", "✓ "), ("Todo: ", "✓ "), ("→ ", "✓ "), ("-> ", "✓ ")]
        note.body = note.body.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            let line = String(raw)
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            let trimmed = String(line.dropFirst(indent.count))
            for (from, to) in swaps where trimmed.hasPrefix(from) {
                return indent + to + trimmed.dropFirst(from.count)
            }
            return line
        }.joined(separator: "\n")
        Audit.log(context, kind: "task", detail: "Made \(count) task(s) from note “\(note.displayTitle)”", space: space)
        message = "Added \(count) task\(count == 1 ? "" : "s")"
    }

    private func makeRecap() async {
        recapBusy = true
        error = nil
        do {
            recap = TextSheetItem(text: try await Assistant.recap(from: "Title: \(note.displayTitle)\n\n\(note.body)"))
        } catch {
            self.error = error.localizedDescription
        }
        recapBusy = false
    }
}
