import Foundation

// Seven moods chosen from the records. Stella can argue with true facts.
// She never blocks, delays, or changes an order. "Overruled" ends the argument.
// Public lines stay clean. Strong language is a setting and starts off.

enum StellaMood: String, Equatable, Sendable, CaseIterable {
    case steady
    case pleased
    case firm
    case sharp
    case correcting
    case waiting
    case overruled
}

struct MoodRecord: Equatable, Sendable {
    var aligned: Bool
    var waiting: Bool
    var corrected: Bool
    var overruled: Bool
}

enum StellaMoodPick {
    static func mood(from record: MoodRecord) -> StellaMood {
        if record.overruled { return .overruled }
        if record.waiting { return .waiting }
        if record.corrected { return .correcting }
        if record.aligned { return .pleased }
        return .firm
    }

    static func line(for mood: StellaMood, fact: String, strongLanguage: Bool) -> String {
        _ = strongLanguage
        switch mood {
        case .steady: return "Here is the record. \(fact)"
        case .pleased: return "That lines up. \(fact)"
        case .firm: return "That does not line up. \(fact)"
        case .sharp: return "The record disagrees. \(fact)"
        case .correcting: return "The record was corrected. \(fact)"
        case .waiting: return "This is still waiting. \(fact)"
        case .overruled: return "Overruled. I will do it. \(fact)"
        }
    }

    /// An order is carried out. Mood never blocks it.
    static func carryOut(order: String, mood: StellaMood) -> String {
        _ = mood
        return order
    }
}
