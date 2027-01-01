import Foundation

// Per-person mood settings. Public presets are clean. Each save is a version.
// Undo restores the previous version. Preview uses the draft without saving it.

struct MoodSettings: Equatable, Sendable {
    var person: String
    var preset: String
    var firmLine: String
    var strongLanguage: Bool
}

struct MoodSettingsStore: Equatable, Sendable {
    private var versions: [String: [MoodSettings]] = [:]

    static let publicPresets: [MoodSettings] = [
        MoodSettings(person: "", preset: "clean", firmLine: "That does not line up.", strongLanguage: false),
        MoodSettings(person: "", preset: "quiet", firmLine: "Please check the record.", strongLanguage: false),
        MoodSettings(person: "", preset: "direct", firmLine: "The record disagrees.", strongLanguage: false),
    ]

    mutating func save(_ settings: MoodSettings) {
        versions[settings.person, default: []].append(settings)
    }

    func current(for person: String) -> MoodSettings? {
        versions[person]?.last
    }

    func preview(_ draft: MoodSettings) -> String {
        draft.firmLine
    }

    mutating func undo(person: String) -> MoodSettings? {
        guard var stack = versions[person], stack.count >= 2 else { return versions[person]?.last }
        stack.removeLast()
        versions[person] = stack
        return stack.last
    }

    func versionCount(for person: String) -> Int {
        versions[person]?.count ?? 0
    }
}
