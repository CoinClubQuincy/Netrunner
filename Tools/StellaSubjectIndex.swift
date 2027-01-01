import Foundation

// Subject index: Stella keeps the current subject, files the previous one,
// and brings a filed subject back. Search looks in three steps and does not
// carry a long history.

struct SubjectRecord: Equatable, Sendable {
    var name: String
    var facts: [String]
}

struct SubjectHit: Equatable, Sendable {
    var step: Int
    var subject: String
    var fact: String?
}

struct SubjectIndex: Equatable, Sendable {
    private(set) var current: SubjectRecord?
    private(set) var filed: [SubjectRecord] = []

    mutating func hear(_ text: String) {
        let name = Self.subjectName(in: text)
        guard let name else { return }
        if current?.name == name { return }
        if let current { filed.removeAll { $0.name == current.name }; filed.append(current) }
        if let existing = filed.first(where: { $0.name == name }) {
            filed.removeAll { $0.name == name }
            current = existing
        } else {
            current = SubjectRecord(name: name, facts: [])
        }
    }

    mutating func note(_ fact: String) {
        guard var current else { return }
        current.facts.append(fact)
        self.current = current
    }

    mutating func bringBack(_ name: String) -> Bool {
        let key = name.lowercased()
        guard let existing = filed.first(where: { $0.name == key }) else { return false }
        if let current { filed.removeAll { $0.name == current.name }; filed.append(current) }
        filed.removeAll { $0.name == key }
        current = existing
        return true
    }

    /// Step 1: current subject. Step 2: filed subjects. Step 3: not found.
    func search(_ query: String) -> SubjectHit {
        let needle = query.lowercased()
        if let current, let fact = current.facts.first(where: { $0.lowercased().contains(needle) }) {
            return SubjectHit(step: 1, subject: current.name, fact: fact)
        }
        for subject in filed.reversed() {
            if let fact = subject.facts.first(where: { $0.lowercased().contains(needle) }) {
                return SubjectHit(step: 2, subject: subject.name, fact: fact)
            }
        }
        return SubjectHit(step: 3, subject: current?.name ?? "", fact: nil)
    }

    static func subjectName(in text: String) -> String? {
        let lowered = text.lowercased()
        if lowered.hasPrefix("back to ") {
            return String(lowered.dropFirst("back to ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let markers = ["about ", "subject "]
        for marker in markers {
            if let range = lowered.range(of: marker) {
                let rest = lowered[range.upperBound...].split(separator: " ").prefix(3).joined(separator: " ")
                if !rest.isEmpty { return rest }
            }
        }
        return nil
    }
}
