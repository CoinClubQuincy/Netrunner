import Foundation

@main
struct SkillPromptBudgetTests {
    static func main() {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let budget = 3500
        let reserved = 700

        let contacts = prompt(root: root, skill: "contacts", question: "Find a contact phone number.", compact: false)
        let contactsCompact = prompt(root: root, skill: "contacts", question: "Find a contact phone number.", compact: true)
        let calendar = prompt(root: root, skill: "calendar", question: "What is on my calendar tomorrow?", compact: false)
        let calendarCompact = prompt(root: root, skill: "calendar", question: "What is on my calendar tomorrow?", compact: true)

        let contactsFull = PromptTokenEstimator.estimate(contacts)
        let contactsSmall = PromptTokenEstimator.estimate(contactsCompact)
        let calendarFull = PromptTokenEstimator.estimate(calendar)
        let calendarSmall = PromptTokenEstimator.estimate(calendarCompact)

        print("contacts full \(contactsFull)+\(reserved) compact \(contactsSmall)+\(reserved) budget \(budget)")
        print("calendar full \(calendarFull)+\(reserved) compact \(calendarSmall)+\(reserved) budget \(budget)")

        // The fault: a first contacts turn with the full skill body does not fit.
        precondition(
            SkillPromptBudget.exceeds(promptTokens: contactsFull, reservedOutputTokens: reserved, budget: budget),
            "contacts full prompt should exceed the budget; if this fails the measurement changed"
        )
        // Required cure: compact schema must fit, and the policy must choose it instead of rejecting.
        precondition(
            !SkillPromptBudget.exceeds(promptTokens: contactsSmall, reservedOutputTokens: reserved, budget: budget),
            "contacts compact prompt must fit"
        )
        precondition(
            SkillPromptBudget.action(
                fullPromptTokens: contactsFull,
                compactPromptTokens: contactsSmall,
                reservedOutputTokens: reserved,
                budget: budget
            ) == .sendCompact,
            "contacts turn must compact instead of ending empty"
        )

        let calendarAction = SkillPromptBudget.action(
            fullPromptTokens: calendarFull,
            compactPromptTokens: calendarSmall,
            reservedOutputTokens: reserved,
            budget: budget
        )
        precondition(calendarAction != .reject, "calendar turn must not be rejected when compact fits")
        precondition(
            !SkillPromptBudget.exceeds(promptTokens: calendarSmall, reservedOutputTokens: reserved, budget: budget),
            "calendar compact prompt must fit"
        )

        // A short chat with no skill still sends the full prompt.
        precondition(
            SkillPromptBudget.action(
                fullPromptTokens: 100,
                compactPromptTokens: 80,
                reservedOutputTokens: reserved,
                budget: budget
            ) == .sendFull
        )
        print("Skill prompt budget checks passed")
    }

    static func prompt(root: URL, skill: String, question: String, compact: Bool) -> String {
        let locale = read(root.appendingPathComponent("LLM/PromptLocale.swift"))
        let system = englishAgentPrompt(locale)
        let situation = situationBlock(read(root.appendingPathComponent("Tools/StellaSituation.swift")))
        let body = read(root.appendingPathComponent("Skills/Library/\(skill)/SKILL.en.md"))
        let schema = compact ? compactSchema(skill: skill) : body
        let tools = toolLines(skill: skill)
        return """
        \(system)
        \(situation)
        \(tools)
        \(schema)
        \(question)
        """
    }

    static func situationBlock(_ source: String) -> String {
        guard let start = source.range(of: "static let capabilities = \"\"\"") else { return source }
        let rest = source[start.upperBound...]
        guard let end = rest.range(of: "\"\"\"") else { return String(rest) }
        return String(rest[..<end.lowerBound])
    }

    static func toolLines(skill: String) -> String {
        if skill == "contacts" {
            return """
            - `contacts-upsert` — arguments: name: contact name, phone: phone number (optional), company: company (optional), email: email address (optional), notes: notes (optional) (required: name)
            - `contacts-search` — arguments: query: name, phone, email, or other contact text
            - `contacts-delete` — arguments: query: contact to delete
            """
        }
        return """
        - `calendar-create-event` — arguments: title: event title (optional), start: start time (required: start)
        - `calendar-query-events` — arguments: period: preset range, start: start time or range expression, end: end time (optional), days: number of days, calendar: calendar title filter, limit: max events, include_notes: include event notes
        """
    }

    static func englishAgentPrompt(_ localeFile: String) -> String {
        guard let start = localeFile.range(of: "private let kDefaultSystemPromptAgentEn = \"\"\"") else { return localeFile }
        let rest = localeFile[start.upperBound...]
        guard let end = rest.range(of: "\"\"\"") else { return String(rest) }
        return String(rest[..<end.lowerBound])
    }

    static func compactSchema(skill: String) -> String {
        switch skill {
        case "contacts":
            return """
            - `contacts-search`: Search contacts
              Parameters: query
            - `contacts-upsert`: Create or update a contact
              Parameters: name
            - `contacts-delete`: Delete a contact
              Parameters: query
            """
        default:
            return """
            - `calendar-query-events`: Read calendar events
              Parameters: period, start, end
            - `calendar-create-event`: Create a calendar event
              Parameters: title, start
            """
        }
    }

    static func read(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}
