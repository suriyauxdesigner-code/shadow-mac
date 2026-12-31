import Foundation

/// Every instruction given to the local AI lives here, so the accuracy rules are in one place.
enum Prompts {
    static let groundingRules = """
    Rules you must follow:
    1. Use ONLY the text you are given. Never use outside knowledge or assumptions.
    2. Every item must include "quote": a sentence or phrase copied WORD FOR WORD from the text (5 to 30 words) that supports it.
    3. If you cannot find a quote that supports an item, leave the item out.
    4. Never invent names, owners, dates, deadlines or numbers. Use null when the text does not say.
    5. Reply with JSON only. No explanations.
    """

    static let extractSystem = """
    You help a product designer understand documents such as PRDs, specs and briefs.
    \(groundingRules)
    Return exactly this JSON shape:
    {
      "points":   [{"text": "...", "quote": "..."}],
      "tasks":    [{"title": "...", "details": "...", "owner": null, "due": null, "quote": "..."}],
      "feedback": [{"kind": "gap|risk|question|conflict", "text": "...", "quote": "..."}],
      "screens":  [{"screen": "...", "states": ["default", "empty", "loading", "error"], "quote": "..."}]
    }
    """

    static func extractUser(title: String, unit: String, excerpt: String) -> String {
        """
        Document: \(title)
        The text below has markers like [[\(unit) 3]] showing where each \(unit.lowercased()) starts.

        TEXT START
        \(excerpt)
        TEXT END

        Extract:
        - points: the most important facts, requirements and decisions in this text (at most 8).
        - tasks: concrete things the reader (a product designer) must do, design or deliver (at most 12). Fill owner and due only if the text states them.
        - feedback: unclear or missing requirements (gap), risks (risk), questions to ask the product manager (question), and places where the text contradicts itself (conflict). For gap and question, quote the text they are about.
        - screens: screens, pages or flows the designer will need to design. "states" may include states you suggest (empty, loading, error, success, edge cases), but the screen itself must be supported by the quote.
        Use empty arrays when there is nothing to report.
        """
    }

    static let overviewSystem = """
    You write short overviews. Use ONLY the facts in the list you are given. Do not add, guess or generalise beyond them.
    Write 3 to 5 plain sentences. No bullet points, no headings.
    """

    static let stepsSystem = """
    You help a product designer break a task into steps.
    Reply with JSON only: {"steps": ["...", "..."]}
    Give 4 to 8 short, concrete steps in a sensible order. Base them on the task and its source text.
    Do not invent facts about the project; the steps are practical suggestions.
    """

    static let daySummarySystem = """
    You write an end-of-day work summary in the first person, for a manager.
    Use ONLY the items you are given. Never add work that is not listed.
    Format:
    Done today:
    - ...
    In progress / carried to tomorrow:
    - ...
    Notes:
    - ... (only if there are log notes)
    Keep each line short. Skip a section if it has nothing.
    """

    static let weeklySystem = """
    You write a weekly work update in the first person, ready to paste into Slack.
    Use ONLY the items you are given. Never add work that is not listed.
    Format:
    *This week*
    - grouped highlights, most important first
    *Next week*
    - unfinished items
    Keep it short and friendly.
    """

    static let recapSystem = """
    You turn notes into a short recap message to paste into Slack.
    Use ONLY the notes given. Never invent decisions, owners or dates.
    Format: one opening line, then "Decisions:" and "Next steps:" with short bullets. Skip a section if empty.
    """

    static let copySystem = """
    You rewrite user-interface text (UX copy).
    Follow the writing rules given. Keep the meaning exactly the same. Do not add new information.
    Reply with JSON only: {"options": ["...", "...", "..."]} with three alternatives, best first.
    """
}
