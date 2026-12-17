import Foundation

/// Ask the owner's coding/agent CLI (Claude/Codex/Gemini) installed on a paired Mac, through Stella.
/// The phone sends only the prompt text over the sealed channel; the Mac runs the ACP turn under the
/// owner's own already-authenticated agent install and returns the reply. No credential crosses the
/// boundary, and consequential tools the agent requests are denied on the Mac (fail closed, since a
/// single sealed request has no interactive back-channel to authorize them).
///
/// A live agent install on the Mac is required for this to return a real answer; without one the Mac
/// replies 503 and this reports that the agent is unavailable.
enum StellaAgentTools {
    static let toolName = "ask-agent"

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(
            name: toolName,
            description: "Ask the coding/agent CLI on a paired Mac (Claude/Codex/Gemini) a question or task and return its reply. Runs on the Mac under the owner's own agent install; the phone sends only the prompt. Use for engineering/agent work that belongs on the Mac.",
            parameters: "action: ask; prompt: the text to send the agent; mac: optional Mac name or id (defaults to the only paired Mac)",
            requiredParameters: ["action", "prompt"],
            skipFollowUp: true,
            execute: { args in await execute(args) }))
    }

    private static func execute(_ args: [String: Any]) async -> String {
        let action = (args["action"] as? String)?.lowercased() ?? "ask"
        guard action == "ask" else { return reply(["ok": false, "error": "Unsupported action \(action)"]) }
        guard let prompt = (args["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
            return reply(["ok": false, "error": "Missing prompt"])
        }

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
            return reply(["ok": false, "error": bindings.isEmpty ? "No paired Mac" : "Name which Mac's agent to ask"])
        }

        // Voice is never authorization — the Mac's gate denies consequential tools regardless; pass
        // the origin through so the gate's reasoning is accurate.
        let viaVoice = (args["via_voice"] as? Bool) ?? false
        do {
            let text = try await DeviceACP.live().prompt(prompt, macID: macID, viaVoice: viaVoice)
            return reply(["ok": true, "mac": macID, "text": text])
        } catch let e as DeviceACPError {
            switch e {
            case .notPaired:
                return reply(["ok": false, "error": "That Mac is not reachable."])
            case .refused(let code, let detail):
                let hint = code == 503 ? "No agent is installed/running on that Mac." : "The Mac's agent declined (\(code))."
                return reply(["ok": false, "error": hint, "detail": detail])
            }
        } catch {
            return reply(["ok": false, "error": "The agent request could not be completed."])
        }
    }

    private static func reply(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "{\"ok\":false}" }
        return text
    }
}
