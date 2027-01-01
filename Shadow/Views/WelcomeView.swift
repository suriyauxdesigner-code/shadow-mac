import SwiftUI
import SwiftData

/// First run for a new person: what Shadow is, the privacy promise, their name and role, and which
/// features to turn on. Permissions are asked later, one at a time, from the Today checklist.
enum Welcome {
    static var done: Bool {
        get { UserDefaults.standard.bool(forKey: "welcomeDone") }
        set { UserDefaults.standard.set(newValue, forKey: "welcomeDone") }
    }

    /// New installs only. Anyone who already has meetings or commitments skips it.
    @MainActor
    static func shouldShow(_ context: ModelContext) -> Bool {
        if done { return false }
        let meetings = (try? context.fetchCount(FetchDescriptor<Meeting>())) ?? 0
        let tasks = (try? context.fetchCount(FetchDescriptor<TaskItem>())) ?? 0
        if meetings + tasks > 0 || !Commitments.myName.isEmpty {
            done = true
            return false
        }
        return true
    }

    static let roles = ["Design", "Engineering", "Product", "Sales", "Marketing", "Operations", "Other"]
}

struct WelcomeView: View {
    var finish: () -> Void
    @State private var step = 0
    @AppStorage("myName") private var name = ""
    @AppStorage("workRole") private var role = ""
    @State private var meetings = true
    @State private var dictation = true
    @State private var assistant = false
    @State private var calendar = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 8) {
                ForEach(0..<3) { i in
                    Capsule().fill(i <= step ? Theme.accent : Theme.line).frame(width: i == step ? 24 : 8, height: 6)
                }
                Spacer()
                Text("Step \(step + 1) of 3").font(.sCaption).foregroundStyle(Theme.muted)
            }
            Group {
                switch step {
                case 0: intro
                case 1: about
                default: features
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                if step > 0 {
                    Button("Back") { withAnimation(.easeOut(duration: 0.15)) { step -= 1 } }.buttonStyle(.shadowGhostSmall)
                }
                Spacer()
                Button(step == 2 ? "Start using Shadow" : "Continue") {
                    if step < 2 { withAnimation(.easeOut(duration: 0.15)) { step += 1 } } else { save() }
                }
                .buttonStyle(.shadowPrimary)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(32)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "hexagongrid.fill").font(.system(size: 28)).foregroundStyle(Theme.accentText)
            Text("Your private work memory").font(.sDisplay).foregroundStyle(Theme.ink)
            Text("Shadow remembers what was said, decided and promised at work, so you don't have to.")
                .font(.sBody).foregroundStyle(Theme.gray)
            VStack(alignment: .leading, spacing: 12) {
                point("waveform", "Meeting notes without a bot", "It notices when a call uses your mic and offers to take notes.")
                point("checkmark.circle", "Your commitments", "Promises you make in meetings land in one list with their due dates.")
                point("signpost.right", "Decisions with proof", "Each decision keeps the quote and the meeting it came from.")
                point("lock.shield", "Stays on this Mac", "No accounts, no cloud. Audio, notes and documents never leave this computer.")
            }
            .padding(.top, 8)
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("About you").font(.sDisplay).foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 8) {
                Text("Your name, as people say it in meetings").font(.sBodySStrong).foregroundStyle(Theme.ink)
                TextField("e.g. Priya", text: $name).textFieldStyle(.shadow).frame(maxWidth: 320)
                Text("Used to spot the things you promise (\"Priya will send the deck\"). Stays on this Mac.")
                    .font(.sCaption).foregroundStyle(Theme.gray)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("What do you work on?").font(.sBodySStrong).foregroundStyle(Theme.ink)
                FlowChips(options: Welcome.roles, selection: $role)
                Text("Helps Shadow word weekly updates for your kind of work.").font(.sCaption).foregroundStyle(Theme.gray)
            }
        }
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose what to turn on").font(.sDisplay).foregroundStyle(Theme.ink)
            Text("You can change any of these later in Settings.").font(.sBodyS).foregroundStyle(Theme.gray)
            VStack(spacing: 0) {
                SettingSwitchRow(title: "Offer meeting notes", detail: "When Zoom, Meet, Teams or Slack use your mic, Shadow asks before recording.", isOn: $meetings)
                Hairline()
                SettingSwitchRow(title: "Dictation", detail: "Hold a shortcut and talk; the text is typed where your cursor is.", isOn: $dictation)
                Hairline()
                SettingSwitchRow(title: "Writing help in every app", detail: "Fix grammar and tone in any text field. Off by default; it never reads password fields.", isOn: $assistant)
                Hairline()
                SettingSwitchRow(title: "Read my Mac Calendar", detail: "Read-only. Names recordings after the event in progress. No account is connected.", isOn: $calendar)
            }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line, lineWidth: 1))
        }
    }

    private func point(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Theme.accentText)
                .frame(width: 30, height: 30).background(Circle().fill(Theme.accentSoft))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sBodySStrong).foregroundStyle(Theme.ink)
                Text(detail).font(.sCaption).foregroundStyle(Theme.gray)
            }
        }
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(meetings, forKey: "meetingDetect")
        d.set(dictation, forKey: "dictationEnabled")
        d.set(assistant, forKey: "assistEnabled")
        CalendarLink.enabled = calendar
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Welcome.done = true
        if calendar { Task { await CalendarLink.shared.requestAccess() } }
        finish()
    }
}

/// Wrapping row of single-choice chips.
struct FlowChips: View {
    var options: [String]
    @Binding var selection: String

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(options, id: \.self) { o in
                Button { selection = o } label: {
                    Text(o).font(.sBodyS).foregroundStyle(selection == o ? Theme.bg : Theme.ink)
                        .frame(maxWidth: .infinity).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selection == o ? Theme.ink : Theme.card))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(selection == o ? Theme.ink : Theme.line, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: 480, alignment: .leading)
    }
}
