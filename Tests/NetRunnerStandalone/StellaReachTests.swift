import Foundation

@main
struct StellaReachTests {
    static func main() {
        let locked = StellaReach.open(ReachRequest(entry: .actionButton, prompt: "What is live?", unlocked: false))
        precondition(locked == .refusedLocked, "a locked phone does not open the prompt")

        let shortcut = StellaReach.open(ReachRequest(entry: .shortcut, prompt: "What is live?", unlocked: true))
        precondition(shortcut == .heldForReview("What is live?"), "a shortcut holds the prompt for review")

        let button = StellaReach.open(ReachRequest(entry: .actionButton, prompt: "What is stuck?", unlocked: true))
        precondition(button == .heldForReview("What is stuck?"), "the Action button holds the prompt for review")

        let island = StellaReach.open(ReachRequest(entry: .island, prompt: "", unlocked: true))
        precondition(island == .islandStatus("Stella is ready."), "the island shows status and does not send")

        print("StellaReachTests passed")
    }
}
