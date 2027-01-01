import Foundation

#if os(iOS)
// Registers the front-door briefing. The stand-in answers until a live ARC
// connection is switched on separately. This tool does not approve anything.
enum StellaFrontDoorTools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(
            name: "stella-front-door",
            description: "Answer what is live, what is stuck, and what needs the person, with the age of each fact. Uses the local stand-in. Does not contact a live ARC.",
            parameters: "question: string; person: string",
            requiredParameters: ["question", "person"],
            skipFollowUp: true,
            execute: { args in
                try await StellaAppLock.requireUnlocked()
                guard let question = args["question"] as? String,
                      let person = args["person"] as? String else {
                    throw StellaDeviceError.invalid
                }
                let door = FrontDoor(arc: .fixture(now: Date()))
                let text = door.answer(question, person: person, now: Date())
                return successPayload(result: text, extras: ["person": person])
            }
        ))
    }
}
#endif
