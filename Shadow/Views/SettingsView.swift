import SwiftUI
import SwiftData

struct SettingsView: View {
    var body: some View {
        TabView {
            AISettingsTab().tabItem { Label("AI", systemImage: "sparkles") }
            PrivacySettingsTab().tabItem { Label("Privacy", systemImage: "lock") }
            DataSettingsTab().tabItem { Label("Backup & data", systemImage: "externaldrive") }
        }
        .frame(width: 620, height: 460)
    }
}

struct AISettingsTab: View {
    @AppStorage("ollamaURL") private var url = AISettings.defaultURL
    @AppStorage("ollamaModel") private var model = AISettings.defaultModel
    @AppStorage("autoAnalyze") private var autoAnalyze = true
    @State private var installed: [String] = []
    @State private var status: String?
    @State private var ok = false

    var body: some View {
        Form {
            Section("Local AI") {
                TextField("Address", text: $url)
                HStack {
                    TextField("Model", text: $model)
                    if !installed.isEmpty {
                        Menu("Installed") {
                            ForEach(installed, id: \.self) { name in Button(name) { model = name } }
                        }
                        .fixedSize()
                    }
                }
                HStack {
                    Button("Test connection") { Task { await test() } }
                    if let status {
                        Label(status, systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(ok ? Theme.accent : Theme.danger)
                            .font(.sBodyS)
                    }
                }
                Toggle("Analyse new documents automatically", isOn: $autoAnalyze)
            }
            Section("Setup") {
                LabeledContent("Shadow version", value: appVersion)
                AISetupStatusRow()
                Text("Shadow sets up the AI by itself: it uses Ollama if it's already on this Mac, otherwise it downloads Ollama's official Mac build, then downloads \(AISettings.defaultModel) once. After that it works offline and nothing you add is sent online.")
                    .font(.sBodyS)
                    .foregroundStyle(Theme.gray)
            }
        }
        .formStyle(.grouped)
        .task { await test() }
    }

    private func test() async {
        do {
            let models = try await OllamaClient(baseURL: URL(string: url) ?? AISettings.baseURL, model: model).installedModels()
            installed = models
            if models.contains(where: { $0 == model || $0.hasPrefix(model + ":") || model.hasPrefix($0) }) {
                ok = true
                status = "Connected · \(model) is ready"
            } else {
                ok = false
                status = models.isEmpty ? "Ollama is running but has no models yet" : "Connected, but \(model) isn’t installed"
            }
        } catch {
            ok = false
            status = "The AI engine isn’t running yet"
        }
    }
}

struct PrivacySettingsTab: View {
    @AppStorage("touchIDLock") private var touchIDLock = false
    @AppStorage("showUnverified") private var showUnverified = true

    var body: some View {
        Form {
            Section("Lock") {
                Toggle("Require Touch ID to open Shadow", isOn: $touchIDLock)
                Text("Takes effect next time Shadow opens.").font(.sCaption).foregroundStyle(Theme.gray)
            }
            Section("Accuracy") {
                Toggle("Show unverified AI items (marked with a warning)", isOn: $showUnverified)
                Text("Unverified means the quote behind an item couldn’t be found word for word in the source. Turn this off to only ever see verified items.")
                    .font(.sCaption).foregroundStyle(Theme.gray)
            }
            Section("Where your data lives") {
                Text(FileStore.appSupport.path).font(.sMono).textSelection(.enabled)
                Button("Show in Finder") { FileStore.revealInFinder(FileStore.appSupport) }
                Text("Your documents, notes and tasks never leave this Mac. The only downloads are the one-time AI engine and model setup; after that the AI runs at 127.0.0.1.")
                    .font(.sCaption).foregroundStyle(Theme.gray)
            }
        }
        .formStyle(.grouped)
    }
}

struct DataSettingsTab: View {
    @Environment(\.modelContext) private var context
    @State private var exportWork = false
    @State private var exportPersonal = true
    @State private var exportStudy = true
    @State private var message: String?
    @State private var confirmErase = false

    var body: some View {
        Form {
            Section("Export (backup or move to a new Mac)") {
                Toggle("Work", isOn: $exportWork)
                Toggle("Personal", isOn: $exportPersonal)
                Toggle("Study", isOn: $exportStudy)
                Button("Export to a folder…") { export() }
                    .disabled(!(exportWork || exportPersonal || exportStudy))
                Text("Creates a folder with your data and original files. Save it to an external drive or your personal cloud. Work is off by default: office material usually belongs to your company.")
                    .font(.sCaption).foregroundStyle(Theme.gray)
            }
            Section("Restore") {
                Button("Restore from an export folder…") { restore() }
                Text("Adds the exported items into Shadow. Nothing existing is deleted.").font(.sCaption).foregroundStyle(Theme.gray)
            }
            Section("Leaving a job") {
                Button("Erase Work space…", role: .destructive) { confirmErase = true }
                Text("Permanently deletes every Work note, task, document and log entry from this Mac.").font(.sCaption).foregroundStyle(Theme.gray)
            }
            if let message {
                Text(message).font(.sBodyS)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Erase everything in the Work space?", isPresented: $confirmErase) {
            Button("Erase Work space permanently", role: .destructive) { erase() }
        } message: {
            Text("This deletes all Work notes, tasks, documents (including original files) and log entries. It can’t be undone. Export first if you need anything.")
        }
    }

    private func export() {
        guard let folder = Backup.chooseFolder(prompt: "Export here") else { return }
        var spaces: Set<Space> = []
        if exportWork { spaces.insert(.work) }
        if exportPersonal { spaces.insert(.personal) }
        if exportStudy { spaces.insert(.study) }
        do {
            let url = try Backup.export(spaces: spaces, to: folder, context: context)
            message = "Exported to “\(url.lastPathComponent)”."
            FileStore.revealInFinder(url)
        } catch {
            message = "Export failed: \(error.localizedDescription)"
        }
    }

    private func restore() {
        guard let folder = Backup.chooseFolder(prompt: "Restore") else { return }
        do {
            let count = try Backup.restore(from: folder, context: context)
            message = "Restored \(count) items."
        } catch {
            message = "Restore failed: \(error.localizedDescription)"
        }
    }

    private func erase() {
        do {
            try Backup.erase(space: .work, context: context)
            message = "The Work space has been erased."
        } catch {
            message = "Erase failed: \(error.localizedDescription)"
        }
    }
}
