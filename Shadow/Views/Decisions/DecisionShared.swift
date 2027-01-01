import SwiftUI
import SwiftData
import AVFoundation

func decisionColor(_ s: DecisionStatus) -> Color {
    switch s {
    case .proposed: return Theme.blue
    case .decided: return Theme.accentText
    case .implementing: return Theme.orange
    case .implemented: return Theme.accent
    case .revisit: return Theme.amber
    case .superseded: return Theme.muted
    case .reversed: return Theme.redText
    }
}

struct DecisionStatusIcon: View {
    var status: DecisionStatus
    var size: CGFloat = 13
    var body: some View {
        Image(systemName: status.icon)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(decisionColor(status))
            .frame(width: size + 3, height: size + 3)
    }
}

struct StatusLabel: View {
    var status: DecisionStatus
    var body: some View {
        HStack(spacing: 8) {
            DecisionStatusIcon(status: status, size: 12)
            Text(status.title).font(.sBodyS).foregroundStyle(Theme.ink)
        }
    }
}

func initials(_ name: String) -> String {
    let parts = name.split(separator: " ").filter { !$0.isEmpty }
    if parts.isEmpty { return "?" }
    if parts.count == 1 { return String(parts[0].prefix(2)).uppercased() }
    return (String(parts[0].prefix(1)) + String(parts[parts.count - 1].prefix(1))).uppercased()
}

struct PersonAvatar: View {
    var name: String
    var size: CGFloat = 22
    var body: some View {
        let me = Commitments.myName.split(separator: " ").first.map { $0.lowercased() } ?? ""
        let you = name == "You" || (!me.isEmpty && name.lowercased().hasPrefix(me))
        Text(initials(name))
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(you ? Color.white : Theme.invFg)
            .frame(width: size, height: size)
            .background(Circle().fill(you ? Theme.accent : Theme.inv))
            .help(name)
    }
}

struct ImpactBars: View {
    var impact: Priority
    var body: some View {
        let level = 4 - impact.rank
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<3, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < level ? Theme.ink.opacity(0.75) : Theme.line2)
                    .frame(width: 3, height: CGFloat(5 + i * 3))
            }
        }
        .frame(width: 14, height: 12, alignment: .bottom)
        .help("Impact: \(impact.title)")
    }
}

struct LabelChip: View {
    var text: String
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(projectColor(text)).frame(width: 6, height: 6)
            Text(text).font(.sMicro).foregroundStyle(Theme.ink).lineLimit(1)
        }
        .padding(.horizontal, 8).frame(height: 22)
        .background(Capsule().fill(Theme.card))
        .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
    }
}

struct MonoID: View {
    var text: String
    var body: some View { Text(text).font(.sMono).foregroundStyle(Theme.muted).lineLimit(1) }
}

/// Plays a short clip of a meeting from a given time (both sides mixed), for "In their words".
@MainActor
@Observable
final class ClipPlayer {
    static let shared = ClipPlayer()
    private var players: [AVAudioPlayer] = []
    private var stopTask: Task<Void, Never>?
    private(set) var playingKey: String?

    func toggle(key: String, meeting: Meeting, at time: Double, length: Double = 25) {
        if playingKey == key { stop(); return }
        stop()
        let urls = [meeting.micURL, meeting.systemURL].filter { FileManager.default.fileExists(atPath: $0.path) }
        players = urls.compactMap { try? AVAudioPlayer(contentsOf: $0) }
        guard !players.isEmpty else { return }
        let start = max(0, time - 0.6)
        let now = players[0].deviceCurrentTime + 0.05
        for p in players {
            p.currentTime = min(start, max(0, p.duration - 0.1))
            p.prepareToPlay()
            p.play(atTime: now)
        }
        playingKey = key
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(length))
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        stopTask?.cancel()
        players.forEach { $0.stop() }
        players = []
        playingKey = nil
    }
}

/// Saved filters on the Decisions screen ("My one-way doors", a project…).
struct SavedDecisionView: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var tab: String
    var project: String?
    var label: String?
    var owner: String?
    var search: String

    static func load() -> [SavedDecisionView] {
        guard let d = UserDefaults.standard.data(forKey: "decisionViews") else { return [] }
        return (try? JSONDecoder().decode([SavedDecisionView].self, from: d)) ?? []
    }
    static func save(_ v: [SavedDecisionView]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: "decisionViews")
    }
}

/// Small label/value row used in the decision page's Properties rail.
struct PropertyRow<V: View>: View {
    var label: String
    @ViewBuilder var value: V
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label).font(.sBodyS).foregroundStyle(Theme.gray).frame(width: 96, alignment: .leading)
            value
            Spacer(minLength: 0)
        }
        .frame(minHeight: 28)
    }
}

/// White rounded section like the Figma cards (no title row).
struct Panel<C: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line, lineWidth: 1))
    }
}

struct SmallCaps: View {
    var text: String
    var body: some View {
        Text(text.uppercased()).font(.sMicro).tracking(0.6).foregroundStyle(Theme.muted)
    }
}

extension Decision {
    /// Decisions linked to this one by "replaces", newest last.
    func chain(in all: [Decision]) -> [Decision] {
        var result: [Decision] = [self]
        var cursor: Decision? = self
        var guardCount = 0
        while let c = cursor, let prev = c.replacesID, let p = all.first(where: { $0.id == prev }), guardCount < 40 {
            result.insert(p, at: 0); cursor = p; guardCount += 1
        }
        cursor = self
        guardCount = 0
        while let c = cursor, let next = all.first(where: { $0.replacesID == c.id }), guardCount < 40 {
            result.append(next); cursor = next; guardCount += 1
        }
        return result
    }

    func replacedBy(in all: [Decision]) -> Decision? { all.first { $0.replacesID == id } }

    var searchText: String {
        [title, outcome, rationale, context, decidedBy, project, topic, displayID, labels.joined(separator: " ")].joined(separator: " ")
    }
}

extension AppNav {
    func openDecision(_ id: UUID) {
        openDecisionID = id
        go(.decisions)
    }

    func openMeeting(_ id: UUID, at time: Double? = nil) {
        focusMeetingID = id
        focusMeetingTime = time
        go(.meetings)
    }
}
