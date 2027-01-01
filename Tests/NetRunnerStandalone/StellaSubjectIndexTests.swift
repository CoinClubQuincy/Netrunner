import Foundation

@main
struct StellaSubjectIndexTests {
    static func main() {
        var index = SubjectIndex()
        index.hear("Let's talk about the garden plan")
        index.note("The garden plan needs soil.")
        precondition(index.current?.name == "the garden plan", "first subject becomes current")

        index.hear("Now the subject travel dates")
        precondition(index.current?.name == "travel dates", "a new subject replaces the current one")
        precondition(index.filed.contains(where: { $0.name == "the garden plan" }), "the old subject is filed")

        let filedHit = index.search("soil")
        precondition(filedHit.step == 2 && filedHit.fact == "The garden plan needs soil.",
                     "search finds a filed fact on step 2")

        precondition(index.bringBack("the garden plan"), "back to a filed subject restores it")
        precondition(index.current?.name == "the garden plan", "restored subject is current")
        let currentHit = index.search("soil")
        precondition(currentHit.step == 1, "search finds the current subject on step 1")

        let missing = index.search("not recorded")
        precondition(missing.step == 3 && missing.fact == nil, "missing fact ends on step 3")

        index.hear("back to travel dates")
        precondition(index.current?.name == "travel dates", "back to restores by name")

        print("StellaSubjectIndexTests passed")
    }
}
