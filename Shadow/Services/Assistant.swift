import Foundation
import SwiftData

/// Day-to-day helpers: task steps, daily and weekly summaries, recaps and UX copy.
/// Each one only works from the items it is given.
@MainActor
enum Assistant {
    private struct StepsReply: Decodable { var steps: FlexStrings }
    private struct CopyReply: Decodable { var options: FlexStrings }

    static func planSteps(for task: TaskItem) async throws -> [String] {
        var context = "Task: \(task.title)"
        if !task.details.isEmpty { context += "\nDetails: \(task.details)" }
        if let quote = task.sourceQuote { context += "\nSource text: \"\(quote)\"" }
        if let source = task.sourceTitle { context += "\nFrom document: \(source)" }
        let reply = try await AISettings.fast.json(StepsReply.self, system: Prompts.stepsSystem, user: context, numCtx: 4096)
        return reply.steps.values.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func daySummary(done: [TaskItem], open: [TaskItem], log: [String], space: Space) async throws -> String {
        let doneList = done.map { "- \($0.title)" }.joined(separator: "\n")
        let openList = open.map { "- \($0.title)" }.joined(separator: "\n")
        let logList = log.map { "- \($0)" }.joined(separator: "\n")
        let input = """
        Space: \(space.title)
        Finished tasks:
        \(doneList.isEmpty ? "(none)" : doneList)
        Unfinished tasks:
        \(openList.isEmpty ? "(none)" : openList)
        Log notes:
        \(logList.isEmpty ? "(none)" : logList)
        """
        return try await AISettings.client.chat(system: Prompts.daySummarySystem, user: input, json: false, numCtx: 4096)
    }

    static func weeklyUpdate(byDay: [(Date, [TaskItem])], open: [TaskItem]) async throws -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE"
        var lines: [String] = []
        for (day, tasks) in byDay where !tasks.isEmpty {
            lines.append("\(formatter.string(from: day)):")
            lines.append(contentsOf: tasks.map { "- \($0.title)" })
        }
        let role = UserDefaults.standard.string(forKey: "workRole") ?? ""
        let input = (role.isEmpty || role == "Other" ? "" : "The writer works in \(role). Use the words people in \(role) use.\n") + """
        Finished this week:
        \(lines.isEmpty ? "(none)" : lines.joined(separator: "\n"))
        Still open:
        \(open.isEmpty ? "(none)" : open.prefix(15).map { "- \($0.title)" }.joined(separator: "\n"))
        """
        return try await AISettings.client.chat(system: Prompts.weeklySystem, user: input, json: false, numCtx: 6144)
    }

    static func recap(from notes: String) async throws -> String {
        try await AISettings.fast.chat(system: Prompts.recapSystem, user: notes, json: false, numCtx: 8192)
    }

    static func rewriteCopy(_ text: String, rules: String, goal: String) async throws -> [String] {
        let input = """
        Writing rules:
        \(rules.isEmpty ? "Clear, short, plain English. Sentence case. No jargon." : rules)
        Goal: \(goal.isEmpty ? "make it clearer and shorter" : goal)
        Text to rewrite:
        \(text)
        """
        let reply = try await AISettings.fast.json(CopyReply.self, system: Prompts.copySystem, user: input, numCtx: 4096)
        return reply.options.values
    }

    /// Turns "- task one\n2. task two" into clean task titles.
    static func parsePlan(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { line -> String in
                var s = String(line).trimmingCharacters(in: .whitespaces)
                s = s.replacingOccurrences(of: "^([-*•·]|\\d+[.)]|\\[ ?\\])\\s*", with: "", options: .regularExpression)
                return s.trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
    }
}
