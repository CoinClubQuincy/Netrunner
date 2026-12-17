import Foundation

/// Request a biometric-authorized unlock of a paired Mac through Stella. The operator (or an agent)
/// may ASK to unlock; the request carries no key or password and completes only if the owner passes
/// a fresh biometric check on this device, which releases the enrolled phone key. Stella never
/// receives the password or the phone key, and the Mac types the password at its own login window.
/// Enrollment (entering the Mac password once) is a dedicated secure screen, not a conversational
/// tool, so it is deliberately not exposed here.
///
/// The biometric release, the live gateway send and the Mac-side typing are hardware/environment-
/// gated; physical unlock acceptance remains outstanding.
enum StellaMacUnlockTools {
    static let toolName = "stella-mac-unlock"

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(
            name: toolName,
            description: "Request a biometric unlock of a paired Mac. Prompts Face ID / Touch ID on this device; nothing unlocks without the owner's biometric. Stella never sees the password. Use when the owner asks to unlock or wake their Mac. Enrollment is done on a separate secure screen, not here.",
            parameters: "action: unlock; mac: optional Mac name or id (defaults to the only paired Mac)",
            requiredParameters: ["action"],
            skipFollowUp: true,
            execute: { args in await execute(args) }))
    }

    private static func execute(_ args: [String: Any]) async -> String {
        let action = (args["action"] as? String)?.lowercased() ?? "unlock"
        guard action == "unlock" else { return reply(["ok": false, "error": "Unsupported action \(action)"]) }

        // Resolve the target Mac: an explicit id/name, else the single paired Mac.
        let bindings = BindingStore().all()
        let requested = (args["mac"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let macID: String?
        if let requested, !requested.isEmpty {
            macID = bindings.first { $0.macID == requested || $0.name == requested }?.macID
        } else {
            macID = bindings.count == 1 ? bindings.first?.macID : nil
        }
        guard let macID else {
            return reply(["ok": false, "error": bindings.isEmpty ? "No paired Mac" : "Name which Mac to unlock"])
        }

        do {
            try await DeviceMacUnlock.live().requestUnlock(macID: macID, requestedBy: "stella")
            return reply(["ok": true, "mac": macID, "message": "Unlock authorized and sent."])
        } catch let e as DeviceMacUnlockError {
            switch e {
            case .notPaired: return reply(["ok": false, "error": "That Mac is not reachable or not enrolled for unlock."])
            case .refused(let code, let detail):
                return reply(["ok": false, "error": "The Mac declined the unlock (\(code)).", "detail": detail])
            }
        } catch {
            // A withheld biometric or any other failure: report without leaking details.
            return reply(["ok": false, "error": "Unlock could not be authorized."])
        }
    }

    private static func reply(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "{\"ok\":false}" }
        return text
    }
}
