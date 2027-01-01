import SwiftUI
import EventKit
import SwiftData

/// Settings live inside the main window, in Shadow's own layout (no macOS settings window).
struct SettingsView: View {
    /// v2 groups. The list shows in the main sidebar while Settings is open.
    enum Section: String, CaseIterable, Identifiable {
        case general, meetings, dictation, ai, privacy, permissions, updates
        var id: String { rawValue }
        var title: String {
            switch self {
            case .general: return "General"
            case .meetings: return "Meetings & recording"
            case .dictation: return "Dictation & writing"
            case .ai: return "AI models"
            case .privacy: return "Privacy & data"
            case .permissions: return "Permissions"
            case .updates: return "Updates"
            }
        }
        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .meetings: return "person.2.wave.2"
            case .dictation: return "mic"
            case .ai: return "sparkles"
            case .privacy: return "lock"
            case .permissions: return "checkmark.shield"
            case .updates: return "arrow.down.circle"
            }
        }
        var subtitle: String {
            switch self {
            case .general: return "Appearance and how Shadow starts."
            case .meetings: return "Detecting calls, recording and the floating pill."
            case .dictation: return "Talk instead of typing, and the writing assistant in every app."
            case .ai: return "The models Shadow runs on this Mac."
            case .privacy: return "What Shadow keeps, how accurate it must be, backups and sample data."
            case .permissions: return "What macOS lets Shadow do."
            case .updates: return "New versions install from inside Shadow."
            }
        }
    }

    @AppStorage("settingsSection") private var sectionRaw = Section.general.rawValue
    private var section: Section { Section(rawValue: sectionRaw) ?? .general }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: section.title, subtitle: section.subtitle)
                switch section {
                case .general:
                    GeneralSettings()
                    YouSettings()
                case .meetings:
                    MeetingSettings()
                    EtiquetteSettings()
                    CalendarSettings()
                    SpeechSettings()
                    OverlaySettings()
                case .dictation:
                    DictationSettings()
                    AssistantSettings()
                    CaptureSettings()
                case .ai:
                    AISettingsSection()
                case .privacy:
                    PrivacySettings()
                    DataSettings()
                    DemoSettings()
                    SettingsGroup(title: "Evidence log") {
                        SettingRow(title: "Everything Shadow did", detail: "Imports, AI summaries, edits and exports, with dates. Export as CSV from there.") {
                            Button("Open") { AppNav.shared.go(.evidence) }.buttonStyle(.shadowSecondarySmall)
                        }
                    }
                case .permissions:
                    PermissionsSettings()
                case .updates:
                    UpdatesSettings()
                }
            }
            .pageFrame(PageWidth.reading)
        }
        .onAppear {
            // Older builds stored sections that no longer exist.
            if Section(rawValue: sectionRaw) == nil {
                let map = ["speech": "meetings", "capture": "dictation", "figma": "general", "data": "privacy", "demo": "privacy"]
                sectionRaw = map[sectionRaw] ?? Section.general.rawValue
            }
        }
    }
}

/// Who you are (to spot your promises) and the end-of-day nudge.
struct YouSettings: View {
    @AppStorage("myName") private var name = ""
    @AppStorage("nudgeEnabled") private var nudge = true
    @AppStorage("nudgeHour") private var hour = 17

    var body: some View {
        SettingsGroup(title: "You") {
            SettingRow(title: "Your name", detail: "As people say it in meetings. Shadow uses it to tell your promises from other people's.") {
                TextField("e.g. Priya", text: $name).textFieldStyle(.shadow).frame(width: 200)
            }
            Hairline()
            SettingSwitchRow(title: "End-of-day nudge", detail: "A notification on weekdays: what you promised today, what's due tomorrow, what's overdue.", isOn: $nudge)
            if nudge {
                Hairline()
                SettingRow(title: "Nudge time", detail: nil) {
                    PillTabs(options: [16, 17, 18, 19], selection: $hour, title: { "\($0):00" })
                }
            }
        }
    }
}

/// Recording etiquette: consent line and meetings never to record.
struct EtiquetteSettings: View {
    @AppStorage("consentLine") private var line = RecordingEtiquette.consentLine
    @AppStorage("neverRecord") private var never = ""

    var body: some View {
        SettingsGroup(title: "Recording etiquette") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Consent line").font(.sBodyStrong).foregroundStyle(Theme.ink)
                Text("Copy it from the menu bar or the floating pill and paste it in the meeting chat. Recording laws and company rules vary; ask when in doubt.")
                    .font(.sCaption).foregroundStyle(Theme.gray)
                TextEditor(text: $line).font(.sBodyS).frame(height: 64).editorBox(minHeight: 64)
            }
            .padding(.vertical, 12)
            Hairline()
            SettingRow(title: "Never record", detail: "Meeting titles containing any of these words (comma separated) are never offered for notes, e.g. 1:1, HR, interview.") {
                TextField("1:1, HR, interview", text: $never).textFieldStyle(.shadow).frame(width: 220)
            }
        }
    }
}

/// Optional, read-only Mac Calendar link. Off by default; no accounts are connected.
struct CalendarSettings: View {
    @State private var link = CalendarLink.shared
    @AppStorage("calendarEnabled") private var enabled = false
    @State private var asking = false

    var body: some View {
        SettingsGroup(title: "Calendar (optional)") {
            SettingSwitchRow(title: "Read my Mac Calendar",
                             detail: "Names recordings after the event in progress and shows your next meeting on Today. Read-only: Shadow never changes events and doesn't connect to any account. It only sees calendars the Calendar app already shows.",
                             isOn: Binding(get: { enabled }, set: { on in
                                 enabled = on
                                 if on && !link.hasAccess { ask() }
                             }))
            if enabled {
                Hairline()
                SettingRow(title: "Access", detail: accessDetail) {
                    if link.hasAccess {
                        Pill(text: "Allowed", color: Theme.accentText)
                    } else if link.status == .notDetermined {
                        Button(asking ? "Asking…" : "Allow") { ask() }.buttonStyle(.shadowPrimarySmall).disabled(asking)
                    } else {
                        Button("Open System Settings") { link.openPrivacySettings() }.buttonStyle(.shadowSecondarySmall)
                    }
                }
                if let next = link.next() {
                    Hairline()
                    SettingRow(title: "Next event Shadow sees", detail: "\(next.title) · \(next.start.formatted(date: .abbreviated, time: .shortened))") { EmptyView() }
                }
            }
        }
        .onAppear { link.refreshStatus() }
    }

    private var accessDetail: String {
        if link.hasAccess { return "Shadow can read event titles and times." }
        if link.status == .notDetermined { return "macOS will ask once." }
        return "Access was turned off. Allow Shadow under Privacy & Security → Calendars."
    }

    private func ask() {
        asking = true
        Task {
            await link.requestAccess()
            asking = false
        }
    }
}

/// Floating windows: the meeting pill, the "Start notes?" prompt and the dictation bubble.
struct OverlaySettings: View {
    @AppStorage("pillHoverOpens") private var hoverOpens = false
    @AppStorage("pillFades") private var fades = true
    @AppStorage("overlaysHiddenFromShares") private var hidden = true
    @AppStorage("hudFollowsField") private var follow = false

    var body: some View {
        SettingsGroup(title: "Floating windows") {
            SettingSwitchRow(title: "Open the live panel on hover", detail: "Off: click the pill to open it, so passing the mouse over it doesn't make it jump.", isOn: $hoverOpens)
            Hairline()
            SettingSwitchRow(title: "Fade the pill when the mouse isn't near", detail: "It stays at 40% until you point at it.", isOn: $fades)
            Hairline()
            SettingSwitchRow(title: "Leave floating windows out of screen shares", detail: "You still see them; people watching your screen or a recording don't.", isOn: $hidden)
            Hairline()
            SettingSwitchRow(title: "Dictation bubble follows the text field", detail: "Shows the bubble just below the field you're typing in. Otherwise it stays where you dragged it.", isOn: $follow)
            Hairline()
            SettingRow(title: "Positions", detail: "Drag any floating window to move it. Shadow remembers the spot on each display.") {
                Button("Reset positions") { FloatingPanels.shared.resetPositions() }.buttonStyle(.shadowSecondarySmall)
            }
        }
    }
}

/// White settings group.
struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.sCaptionStrong).foregroundStyle(Theme.muted).padding(.leading, 4) }
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
        }
    }
}

private struct GeneralSettings: View {
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("currentSpace") private var spaceRaw = Space.work.rawValue
    @State private var launch = LaunchAtLogin.isOn
    @AppStorage("plannerStart") private var dayStart = 9
    @AppStorage("plannerEnd") private var dayEnd = 18

    var body: some View {
        SettingsGroup {
            SettingRow(title: "Appearance", detail: "The moon / sun button in the top bar switches quickly.") {
                PillTabs(options: ["system", "light", "dark"], selection: Binding(get: { appearance }, set: { appearance = $0; AppAppearance.apply($0) }),
                         title: { $0 == "system" ? "Match Mac" : $0.capitalized })
            }
            Hairline()
            SettingSwitchRow(title: "Open Shadow when you log in", detail: "Needed for call detection and shortcuts to work all day.", isOn: $launch)
                .onChange(of: launch) { LaunchAtLogin.set(launch) }
            Hairline()
            SettingRow(title: "Working hours", detail: "Used by the Planner and Auto-plan.") {
                HStack(spacing: 8) {
                    Dropdown(selection: $dayStart, options: Array(5...12), width: 100, compact: true, title: { hourName($0) })
                    Text("to").font(.sCaption).foregroundStyle(Theme.muted)
                    Dropdown(selection: $dayEnd, options: Array(14...23), width: 100, compact: true, title: { hourName($0) })
                }
            }
        }
    }

    private func hourName(_ h: Int) -> String {
        let d = Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: Date()) ?? Date()
        return d.formatted(date: .omitted, time: .shortened)
    }
}

private struct AISettingsSection: View {
    @AppStorage("ollamaURL") private var url = AISettings.defaultURL
    @AppStorage("ollamaModel") private var accurate = AISettings.defaultModel
    @AppStorage("fastModel") private var fast = ""
    @AppStorage("autoAnalyze") private var autoAnalyze = true
    @AppStorage("autoCaptureDecisions") private var autoCapture = true
    @State private var runtime = AIRuntime.shared
    @State private var indexer = Indexer.shared
    @Environment(\.modelContext) private var context

    private var others: [String] {
        runtime.installed.filter { name in !name.contains("embed") && !AISettings.catalog.contains { $0.id == name || $0.id + ":latest" == name } }
    }

    var body: some View {
        SettingsGroup {
            VStack(alignment: .leading, spacing: 12) {
                AISetupStatusRow()
                Text("Everything runs on this Mac through Ollama. Pick a fast model for quick edits and an accurate one for meetings, decisions and documents. Nothing is sent online.")
                    .font(.sCaption).foregroundStyle(Theme.gray)
            }
            .padding(.vertical, 16)
            Hairline()
            SettingRow(title: "Fast", detail: "Grammar, tone, rewrites, dictation clean-up, task steps.") {
                Dropdown(selection: Binding(get: { fast.isEmpty ? accurate : fast }, set: { fast = $0 }),
                         options: slotOptions, width: 240, title: { AISettings.displayName($0) })
            }
            Hairline()
            SettingRow(title: "Accurate", detail: "Meeting notes, decisions, documents, Ask and PRD checks.") {
                Dropdown(selection: $accurate, options: slotOptions.filter { $0 != AISettings.appleID }, width: 240, title: { AISettings.displayName($0) })
            }
        }
        SettingsGroup(title: "Models") {
            ForEach(AISettings.catalog) { m in
                ModelRow(info: m, isFast: (fast.isEmpty ? accurate : fast) == m.id, isAccurate: accurate == m.id,
                         setFast: { fast = m.id }, setAccurate: { accurate = m.id })
                Hairline()
            }
            ForEach(others, id: \.self) { name in
                SettingRow(title: name, detail: "Installed") {
                    Button("Remove") { Task { await runtime.remove(name) } }.buttonStyle(.shadowGhostSmall)
                }
                Hairline()
            }
            Text("Sizes are downloads. 16 GB Macs run models up to about 8 GB comfortably; bigger ones slow everything else down.")
                .font(.sCaption).foregroundStyle(Theme.muted).padding(.vertical, 12)
        }
        SettingsGroup(title: "Behaviour") {
            SettingSwitchRow(title: "Capture decisions from meetings", detail: "Shadow saves decisions it hears, with the exact words, and asks you to check them in the Inbox.", isOn: $autoCapture)
            Hairline()
            SettingSwitchRow(title: "Analyse new documents automatically", isOn: $autoAnalyze)
            Hairline()
            SettingRow(title: "Search index (Ask)", detail: indexer.statusText) {
                Button("Rebuild") { Task { await indexer.refresh(context: context) } }.buttonStyle(.shadowSecondarySmall)
            }
            Hairline()
            SettingRow(title: "Address", detail: "Only local addresses keep everything on this Mac.") {
                TextField("Address", text: $url).textFieldStyle(.shadow).frame(width: 220)
            }
        }
        .task { await runtime.refreshInstalled() }
    }

    private var slotOptions: [String] {
        var ids = AISettings.catalog.map(\.id).filter { runtime.isInstalled($0) }
        ids += others
        if !ids.contains(accurate) { ids.append(accurate) }
        if !fast.isEmpty && !ids.contains(fast) { ids.append(fast) }
        return ids
    }
}

private struct ModelRow: View {
    let info: AIModelInfo
    var isFast: Bool
    var isAccurate: Bool
    var setFast: () -> Void
    var setAccurate: () -> Void
    @State private var runtime = AIRuntime.shared

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(info.name).font(.sBodyStrong)
                    Text(info.size).font(.sCaption).foregroundStyle(Theme.muted)
                    if isFast { Pill(text: "Fast", color: Theme.blue) }
                    if isAccurate { Pill(text: "Accurate", color: Theme.accentText) }
                }
                Text(info.note).font(.sCaption).foregroundStyle(Theme.gray)
                HStack(spacing: 12) {
                    meter("Speed", info.speed)
                    meter("Quality", info.quality)
                }
                if let e = runtime.downloadErrors[info.id] { Text(e).font(.sCaption).foregroundStyle(Theme.amber) }
                if info.apple && !AppleModel.isAvailable { Text(AppleModel.unavailableReason).font(.sCaption).foregroundStyle(Theme.muted) }
            }
            Spacer()
            if let f = runtime.downloads[info.id] {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("Downloading · \(Int(f * 100))%").font(.sCaption).foregroundStyle(Theme.gray)
                    ProgressBar(value: f).frame(width: 140)
                }
            } else if runtime.isInstalled(info.id) {
                HStack(spacing: 8) {
                    if !isFast { Button("Use for fast") { setFast() }.buttonStyle(.shadowSecondarySmall) }
                    if !isAccurate && !info.apple { Button("Use for accurate") { setAccurate() }.buttonStyle(.shadowSecondarySmall) }
                    if !info.apple && !isFast && !isAccurate {
                        Button("Remove") { Task { await runtime.remove(info.id) } }.buttonStyle(.shadowGhostSmall)
                    }
                }
            } else if !info.apple {
                Button { Task { await runtime.download(info.id) } } label: { Label("Download", systemImage: "arrow.down.circle") }
                    .buttonStyle(.shadowSecondarySmall)
            }
        }
        .padding(.vertical, 12)
    }

    private func meter(_ label: String, _ value: Int) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.sMicro).foregroundStyle(Theme.muted)
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(i < value ? Theme.ink.opacity(0.7) : Theme.line2).frame(width: 12, height: 4)
            }
        }
    }
}

private struct SpeechSettings: View {
    @AppStorage("whisperModel") private var modelID = SpeechEngine.models[0].id
    @AppStorage("speechLanguage") private var language = "en"
    @AppStorage("keepMeetingAudio") private var keepAudio = true
    @State private var speech = SpeechEngine.shared

    private let languages: [(String, String)] = [("en", "English"), ("auto", "Detect automatically"), ("ta", "Tamil"), ("hi", "Hindi")]

    var body: some View {
        SettingsGroup {
            SettingRow(title: "Status", detail: speech.statusText) {
                if speech.isReady {
                    Button("Unload") { speech.unload() }.buttonStyle(.shadowSecondarySmall)
                } else {
                    Button("Download & load") { Task { await speech.prepare() } }.buttonStyle(.shadowPrimarySmall)
                }
            }
            Hairline()
            VStack(alignment: .leading, spacing: 12) {
                Text("Model").font(.sBodyStrong)
                ForEach(SpeechEngine.models) { m in
                    let on = m.id == modelID
                    HStack(spacing: 12) {
                        Circle().stroke(on ? Theme.ink : Theme.line2, lineWidth: on ? 5 : 1.5).frame(width: 16, height: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).font(.sBodySStrong)
                            Text(m.detail).font(.sCaption).foregroundStyle(Theme.gray)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(on ? Theme.soft : .clear))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        modelID = m.id
                        speech.unload()
                    }
                }
            }
            .padding(.vertical, 16)
            Hairline()
            SettingRow(title: "Language", detail: "English is most accurate for mixed Indian English.") {
                Dropdown(selection: Binding(get: { languages.first { $0.0 == language }?.1 ?? "English" },
                                            set: { name in language = languages.first { $0.1 == name }?.0 ?? "en" }),
                         options: languages.map { $0.1 }, width: 200, title: { $0 })
            }
            Hairline()
            SettingSwitchRow(title: "Keep meeting audio", detail: "Lets you replay any moment. Turn off to delete audio after notes are written.", isOn: $keepAudio)
        }
    }
}

private struct MeetingSettings: View {
    @AppStorage("meetingDetect") private var detect = true
    @AppStorage("meetingAutoStart") private var autoStart = false
    @AppStorage("meetingAutoStop") private var autoStop = true
    @AppStorage("meetingAnyApp") private var anyApp = false
    @AppStorage("meetingRecordScreen") private var recordScreen = false
    @AppStorage("meetingSlides") private var slides = true
    @AppStorage("meetingPill") private var pill = true
    @AppStorage("meetingVideoScope") private var scope = "window"
    @AppStorage("meetingVideoQuality") private var quality = "standard"
    @AppStorage("meetingLiveTranscript") private var live = true
    @AppStorage("separateSpeakers") private var separate = true

    var body: some View {
        SettingsGroup(title: "Detection") {
            SettingSwitchRow(title: "Notice calls", detail: "When Zoom, Meet, Teams, Slack or FaceTime use your mic, Shadow asks if you want notes. No bot joins.", isOn: $detect)
            Hairline()
            SettingSwitchRow(title: "Start without asking", detail: "Off = Shadow asks first (recommended).", isOn: $autoStart)
            Hairline()
            SettingSwitchRow(title: "Stop when the call ends", detail: "Stops 20 seconds after no other app uses the mic.", isOn: $autoStop)
            Hairline()
            SettingSwitchRow(title: "Any app using the mic", detail: "Also ask for apps that aren’t known call apps.", isOn: $anyApp)
        }
        SettingsGroup(title: "Recording") {
            SettingSwitchRow(title: "Save slides", detail: "Keeps a still each time the shared screen changes, with its text.", isOn: $slides)
            Hairline()
            SettingSwitchRow(title: "Record video by default", detail: "You can still switch between audio only and audio + video from the floating controls.", isOn: $recordScreen)
            Hairline()
            SettingRow(title: "What the video shows") {
                PillTabs(options: ["window", "screen"], selection: $scope, title: { $0 == "window" ? "Call window" : "Whole screen" })
            }
            Hairline()
            SettingRow(title: "Video quality", detail: quality == "high" ? "About 1 GB per hour" : (quality == "low" ? "About 250 MB per hour" : "About 500 MB per hour")) {
                PillTabs(options: ["low", "standard", "high"], selection: $quality, title: { $0.capitalized })
            }
            Hairline()
            SettingSwitchRow(title: "Live transcript", detail: "Shows who’s saying what while the meeting runs (hover the floating pill). A more accurate pass runs afterwards.", isOn: $live)
            Hairline()
            SettingSwitchRow(title: "Tell speakers apart", detail: "After the meeting, splits the other side into Speaker 1, 2, 3… Rename them once in the transcript.", isOn: $separate)
            Hairline()
            SettingSwitchRow(title: "Show the floating controls", detail: "Timer, pause, mute, mark and the live transcript at the top of the screen.", isOn: $pill)
            Hairline()
            SettingRow(title: "Start or stop from anywhere") {
                ShortcutRecorder(action: .meeting, fallback: .meetingDefault)
            }
        }
    }
}

private struct AssistantSettings: View {
    @AppStorage("assistEnabled") private var assist = true
    @AppStorage("assistLive") private var assistLive = true
    @AppStorage("assistSkip") private var skip = ""

    var body: some View {
        SettingsGroup(title: "Writing assistant") {
            SettingSwitchRow(title: "Writing assistant in every app", detail: "A small Shadow dot appears on any text field you click into. Click it for grammar fixes, rephrasing, tone and length. Text is checked on this Mac only; password fields are never read.", isOn: $assist)
            Hairline()
            SettingSwitchRow(title: "Check grammar while I type", detail: "Checks a moment after you pause and shows how many fixes it has.", isOn: $assistLive)
            Hairline()
            SettingRow(title: "Skip these apps", detail: "App names, separated by commas. Terminal, Xcode and password managers are always skipped.") {
                TextField("e.g. Messages, WhatsApp", text: $skip).textFieldStyle(.shadow).frame(width: 240)
            }
        }
    }
}

private struct DictationSettings: View {
    @AppStorage("dictationEnabled") private var enabled = true
    @AppStorage("dictationHold") private var hold = false
    @AppStorage("writingBarAfterDictation") private var bar = true
    @AppStorage("dictationLive") private var live = true
    @AppStorage("dictationTidyAfter") private var tidy = true
    @AppStorage("assistEnabled") private var assist = true
    @AppStorage("assistLive") private var assistLive = true
    @AppStorage("assistSkip") private var skip = ""

    var body: some View {
        SettingsGroup {
            SettingSwitchRow(title: "Dictation anywhere", isOn: $enabled)
                .onChange(of: enabled) { DictationController.shared.registerShortcuts() }
            Hairline()
            SettingRow(title: "Dictate") { ShortcutRecorder(action: .dictate, fallback: .dictateDefault) }
            Hairline()
            SettingRow(title: "Rewrite selection by voice") { ShortcutRecorder(action: .rewrite, fallback: .rewriteDefault) }
            Hairline()
            SettingRow(title: "Writing bar on selected text", detail: "Fix grammar, rephrase, change tone or length of any selected text.") {
                ShortcutRecorder(action: .writingBar, fallback: .writingDefault)
            }
            Hairline()
            SettingSwitchRow(title: "Type as I speak", detail: "Words go into the app while you talk instead of all at the end.", isOn: $live)
            Hairline()
            SettingSwitchRow(title: "Tidy into proper sentences when I stop", detail: "After you finish, Shadow replaces what it typed with a cleaned-up version (uses your style below).", isOn: $tidy)
            Hairline()
            SettingSwitchRow(title: "Show the writing bar after dictating", detail: "Only when “Type as I speak” is off.", isOn: $bar)
            Hairline()
            SettingRow(title: "Key behaviour") {
                PillTabs(options: [false, true], selection: $hold, title: { $0 ? "Hold to talk" : "Press to toggle" })
            }
            Hairline()
            SettingRow(title: "Style, word list and history") {
                Button("History & word list") { AppNav.shared.go(.dictation) }.buttonStyle(.shadowSecondarySmall)
            }
        }
    }
}

private struct CaptureSettings: View {
    @AppStorage("screenshotInbox") private var screenshots = false

    var body: some View {
        SettingsGroup {
            SettingRow(title: "Quick capture", detail: "Add a task, note or feedback from any app.") {
                ShortcutRecorder(action: .capture, fallback: .captureDefault)
            }
            Hairline()
            SettingSwitchRow(title: "Screenshot inbox", detail: "Collect new screenshots with their text, ready to file.", isOn: $screenshots)
        }
    }
}

private struct FigmaSettings: View {
    @AppStorage("figmaHelper") private var enabled = false
    @AppStorage("figmaWorkKeywords") private var work = ""
    @AppStorage("figmaIgnoreKeywords") private var ignore = ""
    @State private var helper = FigmaHelper.shared

    var body: some View {
        SettingsGroup {
            SettingSwitchRow(title: "Track time in Figma files", detail: "Reads only the open file’s name (needs Accessibility). Suggestions only — nothing is logged until you add it.", isOn: $enabled)
            Hairline()
            VStack(alignment: .leading, spacing: 8) {
                Text("Work files contain").font(.sBodyStrong)
                TextField("e.g. Atlas, Orion, Northwind", text: $work).textFieldStyle(.shadow)
                Text("Comma separated. Matching files count as Work; others as Personal. Leave empty to treat all as Work.").font(.sCaption).foregroundStyle(Theme.gray)
            }
            .padding(.vertical, 16)
            Hairline()
            VStack(alignment: .leading, spacing: 8) {
                Text("Never track files containing").font(.sBodyStrong)
                TextField("e.g. Personal, Draft", text: $ignore).textFieldStyle(.shadow)
            }
            .padding(.vertical, 16)
            if let f = helper.currentFile {
                Hairline()
                SettingRow(title: "Now open", detail: f) { Pill(text: "Tracking", color: Theme.accentText) }
            }
        }
    }
}

private struct PrivacySettings: View {
    @AppStorage("touchIDLock") private var touchIDLock = false
    @AppStorage("showUnverified") private var showUnverified = true

    var body: some View {
        SettingsGroup {
            SettingSwitchRow(title: "Require Touch ID to open Shadow", detail: "Takes effect next time Shadow opens.", isOn: $touchIDLock)
            Hairline()
            SettingSwitchRow(title: "Show unverified AI items", detail: "Unverified = the quote couldn’t be found word for word in the source. Turn off to only see verified items.", isOn: $showUnverified)
            Hairline()
            SettingRow(title: "Where your data lives", detail: FileStore.appSupport.path) {
                Button("Show in Finder") { FileStore.revealInFinder(FileStore.appSupport) }.buttonStyle(.shadowSecondarySmall)
            }
        }
        Text("No accounts are connected. Your documents, notes, meetings and tasks never leave this Mac. The only downloads are the one-time AI, speech and search models.")
            .font(.sCaption).foregroundStyle(Theme.gray)
        StorageSettings()
    }
}

/// What Shadow keeps on this Mac, and how long recordings are kept.
private struct StorageSettings: View {
    @Environment(\.modelContext) private var context
    @AppStorage("recordingRetentionDays") private var retention = 0
    @State private var summary = StorageSummary()
    @State private var bytes: Int64?

    private let choices: [(String, Int)] = [("Keep", 0), ("30 days", 30), ("90 days", 90), ("1 year", 365)]

    var body: some View {
        SettingsGroup(title: "What Shadow stores") {
            VStack(alignment: .leading, spacing: 12) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 12) {
                    stat("Meetings", summary.meetings, detail: "\(summary.recordings) with audio")
                    stat("Commitments", summary.commitments)
                    stat("Decisions", summary.decisions)
                    stat("Documents", summary.documents)
                    stat("Notes", summary.notes)
                    stat("Dictations", summary.dictations)
                }
                Text(bytes.map { "About \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) on disk, not counting the AI models. Everything is in one folder you can back up or delete." }
                     ?? "Working out the size…")
                    .font(.sCaption).foregroundStyle(Theme.gray)
            }
            .padding(.vertical, 12)
            Hairline()
            SettingRow(title: "Delete recordings after", detail: "Removes old meeting audio and video. Notes, transcripts, decisions and commitments stay.") {
                PillTabs(options: choices.map(\.0), selection: Binding(
                    get: { choices.first { $0.1 == retention }?.0 ?? "Keep" },
                    set: { label in
                        retention = choices.first { $0.0 == label }?.1 ?? 0
                        Retention.run(context)
                        summary = StorageSummary.load(context)
                    }), title: { $0 })
            }
        }
        .task {
            summary = StorageSummary.load(context)
            bytes = await StorageSummary.diskUsage()
        }
    }

    private func stat(_ label: String, _ value: Int, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)").font(.sTitleM).foregroundStyle(Theme.ink).monospacedDigit()
            Text(detail.map { "\(label) · \($0)" } ?? label).font(.sCaption).foregroundStyle(Theme.gray)
        }
    }
}

private struct DataSettings: View {
    @Environment(\.modelContext) private var context
    @Environment(\.overlay) private var overlay
    @State private var exportWork = false
    @State private var exportPersonal = true
    @State private var exportStudy = true
    @State private var message: String?

    var body: some View {
        SettingsGroup(title: "Export (backup or move to a new Mac)") {
            SettingRow(title: "Export everything", detail: "Notes, commitments, documents, meetings and decisions, to a folder you choose. Office material usually belongs to your company.") {
                Button("Export to a folder…") { exportWork = true; export() }.buttonStyle(.shadowSecondarySmall)
            }
        }
        SettingsGroup(title: "Restore") {
            SettingRow(title: "Restore from an export folder", detail: "Adds exported items. Nothing existing is deleted.") {
                Button("Choose folder…") { restore() }.buttonStyle(.shadowSecondarySmall)
            }
        }
        SettingsGroup(title: "Leaving a job") {
            SettingRow(title: "Erase everything", detail: "Permanently deletes every note, commitment, document, meeting and decision from this Mac.") {
                Button("Erase…") {
                    overlay?.confirm("Erase everything in Shadow?",
                                     message: "This deletes all Work notes, tasks, documents (including original files) and log entries. It can’t be undone. Export first if you need anything.",
                                     confirmTitle: "Erase permanently", destructive: true) { erase() }
                }
                .buttonStyle(ShadowButtonStyle(kind: .danger, small: true))
            }
        }
        if let message { Text(message).font(.sBodyS).foregroundStyle(Theme.ink) }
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
            for m in (try? context.fetch(FetchDescriptor<Meeting>())) ?? [] where m.spaceRaw == Space.work.rawValue {
                try? FileManager.default.removeItem(at: m.folder)
                context.delete(m)
            }
            for d in (try? context.fetch(FetchDescriptor<Decision>())) ?? [] where d.spaceRaw == Space.work.rawValue { context.delete(d) }
            for c in (try? context.fetch(FetchDescriptor<IndexChunk>())) ?? [] where c.spaceRaw == Space.work.rawValue { context.delete(c) }
            for a in (try? context.fetch(FetchDescriptor<AskEntry>())) ?? [] where a.spaceRaw == Space.work.rawValue { context.delete(a) }
            for b in (try? context.fetch(FetchDescriptor<PlanBlock>())) ?? [] where b.spaceRaw == Space.work.rawValue { context.delete(b) }
            for s in (try? context.fetch(FetchDescriptor<WorkSession>())) ?? [] where s.spaceRaw == Space.work.rawValue { context.delete(s) }
            for s in (try? context.fetch(FetchDescriptor<ScreenshotItem>())) ?? [] where s.spaceRaw == Space.work.rawValue {
                try? FileManager.default.removeItem(at: s.fileURL)
                context.delete(s)
            }
            for c in (try? context.fetch(FetchDescriptor<DesignCheck>())) ?? [] where c.spaceRaw == Space.work.rawValue { context.delete(c) }
            try? context.save()
            message = "Everything has been erased."
        } catch {
            message = "Erase failed: \(error.localizedDescription)"
        }
    }
}

struct PermissionsSettings: View {
    @State private var granted: [Permissions.Kind: Bool] = [:]

    var body: some View {
        SettingsGroup {
            ForEach(Array(Permissions.Kind.allCases.enumerated()), id: \.element) { index, kind in
                if index > 0 { Hairline() }
                HStack(spacing: 16) {
                    Image(systemName: kind.icon).font(.system(size: 14)).foregroundStyle(Theme.ink)
                        .frame(width: 36, height: 36).background(Circle().fill(Theme.soft))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(kind.title).font(.sBodyStrong)
                        Text(kind.why).font(.sCaption).foregroundStyle(Theme.gray).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if granted[kind] == true {
                        Pill(text: "Allowed", color: Theme.accentText)
                    } else {
                        Button("Allow") { Task { await Permissions.request(kind); await refresh() } }.buttonStyle(.shadowPrimarySmall)
                    }
                }
                .padding(.vertical, 12)
            }
        }
        Text("After allowing Screen Recording or Accessibility in System Settings, macOS may ask you to reopen Shadow. Each new version of Shadow may need to be allowed again, because it isn’t signed with an Apple developer certificate.")
            .font(.sCaption).foregroundStyle(Theme.gray)
            .task { await refresh() }
            .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in Task { await refresh() } }
    }

    private func refresh() async {
        var map: [Permissions.Kind: Bool] = [:]
        for k in Permissions.Kind.allCases { map[k] = await Permissions.isGranted(k) }
        granted = map
    }
}

private struct UpdatesSettings: View {
    @State private var updater = Updater.shared

    var body: some View {
        SettingsGroup {
            SettingRow(title: "Installed version", detail: updater.lastChecked.map { "Last checked \($0.formatted(date: .abbreviated, time: .shortened))" }) {
                Text(appVersion).font(.sBodyStrong)
            }
            Hairline()
            VStack(alignment: .leading, spacing: 12) {
                switch updater.phase {
                case .idle:
                    Button("Check for updates") { Task { await updater.check() } }.buttonStyle(.shadowSecondarySmall)
                case .checking:
                    HStack(spacing: 8) { Spinner(size: 13); Text("Checking GitHub…").font(.sBodyS) }
                case .upToDate:
                    Label("You’re on the latest version.", systemImage: "checkmark.circle.fill").font(.sBodyS).foregroundStyle(Theme.accentText)
                    Button("Check again") { Task { await updater.check() } }.buttonStyle(.shadowSecondarySmall)
                case .available(let version, let notes):
                    Label("Version \(version) is available.", systemImage: "arrow.down.circle.fill").font(.sBodyS).foregroundStyle(Theme.accentText)
                    if !notes.isEmpty { Text(notes).font(.sCaption).foregroundStyle(Theme.gray) }
                    Button("Install and reopen") { Task { await updater.installUpdate() } }.buttonStyle(.shadowPrimarySmall)
                case .downloading(let f):
                    ProgressView(value: f) { Text("Downloading… \(Int(f * 100))%") }
                case .installing:
                    HStack(spacing: 8) { Spinner(size: 13); Text("Installing. Shadow will reopen by itself.").font(.sBodyS) }
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill").font(.sBodyS).foregroundStyle(Theme.redText)
                    Button("Try again") { Task { await updater.check() } }.buttonStyle(.shadowSecondarySmall)
                }
            }
            .padding(.vertical, 16)
        }
        KeepPermissionsSettings()
        Text("Updates replace only the app; your notes, tasks, meetings and documents stay where they are.")
            .font(.sCaption).foregroundStyle(Theme.gray)
    }
}


private struct KeepPermissionsSettings: View {
    @AppStorage("keepPermissions") private var keep = true
    @State private var working = false

    var body: some View {
        let signed = LocalSigner.runningIsLocallySigned
        SettingsGroup {
            SettingSwitchRow(title: "Keep permissions after updates",
                             detail: "Shadow signs itself with a key made on this Mac (it never leaves it), so macOS treats every update as the same app.",
                             isOn: $keep)
            Hairline()
            HStack(spacing: 12) {
                if signed {
                    Label("On — Microphone, Screen Recording and Accessibility stay allowed after updates.", systemImage: "checkmark.seal.fill")
                        .font(.sBodyS).foregroundStyle(Theme.accentText)
                } else if working {
                    Spinner(size: 13); Text("Signing Shadow… it will reopen by itself.").font(.sBodyS)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Not set up yet — permissions reset with each update.").font(.sBodyS)
                        if let error = LocalSigner.lastError {
                            Text(error).font(.sCaption).foregroundStyle(Theme.redText).lineLimit(3)
                        }
                    }
                    Spacer()
                    Button("Set up now") { working = true; LocalSigner.selfSignAndRelaunch() }
                        .buttonStyle(.shadowPrimarySmall).disabled(!keep)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 16)
        }
    }
}

// MARK: - Demo data

private struct DemoSettings: View {
    @Environment(\.overlay) private var overlay
    @State private var pack = DemoSeeder.findPack()
    @State private var seeder = DemoSeeder.shared

    var body: some View {
        SettingsGroup {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Demo data").font(.sBodyStrong)
                    if FileStore.isDemo { Pill(text: "On now", color: Theme.orange) }
                }
                Text("Fills Shadow with sample meetings, transcripts, decisions, documents, tasks and notes so you can see how everything works. It runs in a separate copy: your real data isn’t touched, and turning it off brings your data back.")
                    .font(.sCaption).foregroundStyle(Theme.gray).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 16)
            Hairline()
            SettingRow(title: "Use demo data", detail: FileStore.isDemo ? "Shadow restarts on your real data when you turn this off." : "Shadow restarts on demo data.") {
                ShadowSwitch(isOn: Binding(get: { FileStore.isDemo }, set: { toggle($0) }))
            }
            Hairline()
            SettingRow(title: "Demo pack", detail: pack.map { "Found: \($0.lastPathComponent) in \($0.deletingLastPathComponent().lastPathComponent)" } ?? "Not found. Shadow looks for shadow-demo-pack.json in your home folders. Without it, a smaller built-in sample is used.") {
                Button("Look again") { pack = DemoSeeder.findPack() }.buttonStyle(.shadowGhostSmall)
            }
            if FileStore.isDemo {
                Hairline()
                SettingRow(title: "Reload demo data", detail: seeder.status.isEmpty ? "Clears the demo copy and fills it again." : seeder.status) {
                    Button("Reload") { reload() }.buttonStyle(.shadowSecondarySmall).disabled(seeder.busy)
                }
            }
        }
    }

    private func toggle(_ on: Bool) {
        overlay?.confirm(on ? "Switch to demo data?" : "Switch back to your data?",
                         message: on ? "Shadow restarts with sample data in a separate copy. Your own data stays exactly as it is." : "Shadow restarts on your own data. The demo copy is kept until you reload it.",
                         confirmTitle: "Restart Shadow") {
            UserDefaults.standard.set(on, forKey: "demoMode")
            if on { UserDefaults.standard.set(true, forKey: "demoNeedsSeed") }
            UserDefaults.standard.synchronize()
            Relauncher.relaunch()
        }
    }

    private func reload() {
        overlay?.confirm("Reload demo data?", message: "The demo copy is cleared and filled again from the demo pack.", confirmTitle: "Reload") {
            Task { await seeder.reseed() }
        }
    }
}
