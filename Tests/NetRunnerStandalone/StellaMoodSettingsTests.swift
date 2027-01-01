import Foundation

@main
struct StellaMoodSettingsTests {
    static func main() {
        precondition(MoodSettingsStore.publicPresets.allSatisfy { $0.strongLanguage == false }, "public presets stay clean")
        precondition(Set(MoodSettingsStore.publicPresets.map(\.preset)) == ["clean", "quiet", "direct"], "three public presets")

        var store = MoodSettingsStore()
        var first = MoodSettingsStore.publicPresets[0]
        first.person = "person.a"
        store.save(first)
        var second = first
        second.firmLine = "Please check the record."
        second.strongLanguage = true
        store.save(second)
        precondition(store.current(for: "person.a")?.strongLanguage == true, "a person can change the language setting")
        precondition(MoodSettingsStore.publicPresets.allSatisfy { !$0.firmLine.lowercased().contains("damn") }, "public preset lines stay clean")
        precondition(store.versionCount(for: "person.a") == 2, "each save is a version")
        precondition(store.preview(second) == "Please check the record.", "preview uses the draft")
        let undone = store.undo(person: "person.a")
        precondition(undone?.firmLine == "That does not line up.", "undo restores the previous version")
        precondition(store.current(for: "person.b") == nil, "settings stay with one person")
        print("StellaMoodSettingsTests passed")
    }
}
