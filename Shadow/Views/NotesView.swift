import SwiftUI
import SwiftData

struct NotesView: View {
    let space: Space
    @Environment(\.modelContext) private var context
    @Query(sort: \Note.updatedAt, order: .reverse) private var allNotes: [Note]
    @State private var selection: UUID?
    @State private var search = ""

    private var notes: [Note] {
        allNotes.filter { note in
            guard note.spaceRaw == space.rawValue else { return false }
            if search.isEmpty { return true }
            return note.title.localizedCaseInsensitiveContains(search) || note.body.localizedCaseInsensitiveContains(search)
        }
        .sorted { ($0.pinned ? 0 : 1, $1.updatedAt) < ($1.pinned ? 0 : 1, $0.updatedAt) }
    }

    private var selected: Note? {
        guard let selection else { return nil }
        return allNotes.first { $0.id == selection }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    TextField("Search notes", text: $search).textFieldStyle(.shadow)
                    Button {
                        newNote()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .help("New note")
                    .keyboardShortcut("n", modifiers: .command)
                }
                .padding(12)
                if notes.isEmpty {
                    EmptyState(icon: "note.text", title: "No notes yet", message: "Press ⌘N to write your first note.")
                } else {
                    List(notes, id: \.id, selection: $selection) { note in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                if note.pinned { Image(systemName: "pin.fill").font(.sMicro).foregroundStyle(Theme.warning) }
                                Text(note.displayTitle).lineLimit(1)
                            }
                            Text(note.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.sCaption).foregroundStyle(Theme.gray)
                        }
                        .tag(note.id)
                        .contextMenu {
                            Button(note.pinned ? "Unpin" : "Pin") { note.pinned.toggle() }
                            Button("Delete", role: .destructive) {
                                if selection == note.id { selection = nil }
                                context.delete(note)
                            }
                        }
                    }
                    .listStyle(.inset).scrollContentBackground(.hidden)
                }
            }
            .frame(minWidth: 240, idealWidth: 280, maxWidth: 360)

            Group {
                if let selected {
                    NoteEditor(note: selected).id(selected.id)
                } else {
                    EmptyState(icon: "square.and.pencil", title: "Select or create a note",
                               message: "Notes stay in the \(space.title) space and are searchable.")
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navActions(.newNote, perform: newNote, seed: { search = $0 })
    }

    private func newNote() {
        let note = Note(space: space)
        context.insert(note)
        selection = note.id
    }
}

struct NoteEditor: View {
    @Bindable var note: Note
    @State private var recapBusy = false
    @State private var recap: TextSheetItem?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Title", text: $note.title)
                .font(.sDisplay)
                .textFieldStyle(.plain)
            HStack {
                Text("Edited \(note.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.sCaption).foregroundStyle(Theme.gray)
                Spacer()
                Button {
                    Task { await makeRecap() }
                } label: {
                    if recapBusy { ProgressView().controlSize(.small) } else { Label("Recap message", systemImage: "paperplane") }
                }
                .disabled(recapBusy || note.body.count < 20)
                .help("Turn these notes into a short Slack recap (decisions and next steps)")
            }
            if let error { ErrorBanner(message: error) { self.error = nil } }
            TextEditor(text: $note.body)
                .font(.sBody)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bg))
        }
        .padding(24)
        .onChange(of: note.body) { note.updatedAt = Date() }
        .onChange(of: note.title) { note.updatedAt = Date() }
        .sheet(item: $recap) { item in
            TextResultSheet(title: "Recap message", text: item.text)
        }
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
