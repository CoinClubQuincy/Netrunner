import Foundation

/// Drive a paired Mac by remote control through Stella (NetRunner Skydive / conversational computer
/// operation). The operator — or an agent acting for them — can grant control, move the pointer,
/// click, scroll, drag, type, press keys, switch windows, and stop.
///
/// Security: control must first be granted, and the grant is approved by the owner ON THE MAC (a
/// strong, owner-interactive factor — never by voice). Until then every input is refused by the
/// Mac's gate. Only input-class actions are expressible here; high-risk actions (delete, purchase,
/// quit-all) are not. Manual takeover on the Mac short-circuits all input. The tool carries no
/// credentials. The Mac-side CGEvent injection and the screen view are hardware-exclusive; physical
/// acceptance (the Mac actually acting) remains outstanding.
enum StellaReachControlTools {
    static let toolName = "reach-control"

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(
            name: toolName,
            description: "Remotely control a paired Mac: grant (ask the owner to authorize on the Mac), move/click/scroll/drag the pointer, type text, press a key, switch window, or stop. Input is refused until the owner grants control on the Mac, and while they have taken manual control. Use for hands-on remote operation of the Mac.",
            parameters: "action: grant|move|click|scroll|drag|type|key|switch|stop; mac: optional Mac name or id (defaults to the only paired Mac); x,y: normalized 0..1 pointer position; dx,dy: normalized scroll/drag delta; text: text to type; key: key chord e.g. return or cmd+c; button: 0 left or 1 right",
            requiredParameters: ["action"],
            skipFollowUp: true,
            execute: { args in await execute(args) }))
    }

    private static func execute(_ args: [String: Any]) async -> String {
        let action = (args["action"] as? String)?.lowercased() ?? ""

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
            return reply(["ok": false, "error": bindings.isEmpty ? "No paired Mac" : "Name which Mac to control"])
        }

        let control = DeviceReachControl.live()
        do {
            switch action {
            case "grant":
                try await control.requestGrant(macID: macID)
                return reply(["ok": true, "mac": macID, "message": "Control granted."])
            case "stop":
                try await control.stop(macID: macID)
                return reply(["ok": true, "mac": macID, "message": "Control stopped."])
            default:
                guard let event = event(for: action, args: args) else {
                    return reply(["ok": false, "error": "Unsupported or malformed action \(action)"])
                }
                try await control.sendInput(event, macID: macID)
                return reply(["ok": true, "mac": macID, "action": action])
            }
        } catch let e as DeviceReachControlError {
            switch e {
            case .notPaired:
                return reply(["ok": false, "error": "That Mac is not reachable."])
            case .refused(let code, let detail):
                let hint = code == 403 ? "Ask the owner to grant control on the Mac first."
                         : code == 409 ? "The owner has taken manual control."
                         : "The Mac declined (\(code))."
                return reply(["ok": false, "error": hint, "detail": detail])
            }
        } catch {
            return reply(["ok": false, "error": "The control action could not be sent."])
        }
    }

    /// Build a gate-checkable input event from the action + arguments. Returns nil for a malformed
    /// request (e.g. a click with no position); decode-side clamping rejects out-of-range values.
    private static func event(for action: String, args: [String: Any]) -> ReachControlEvent? {
        switch action {
        case "move":   guard let x = num(args["x"]), let y = num(args["y"]) else { return nil }
                       return ReachControlEvent(kind: .moveMouse, x: x, y: y)
        case "click":  guard let x = num(args["x"]), let y = num(args["y"]) else { return nil }
                       return ReachControlEvent(kind: .click, x: x, y: y, button: int(args["button"]) ?? 0)
        case "scroll": guard let dy = num(args["dy"]) ?? num(args["dx"]) else { return nil }
                       return ReachControlEvent(kind: .scroll, dx: num(args["dx"]) ?? 0, dy: dy)
        case "drag":   guard let x = num(args["x"]), let y = num(args["y"]),
                             let dx = num(args["dx"]), let dy = num(args["dy"]) else { return nil }
                       return ReachControlEvent(kind: .drag, x: x, y: y, dx: dx, dy: dy)
        case "type":   guard let text = args["text"] as? String, !text.isEmpty else { return nil }
                       return ReachControlEvent(kind: .typeText, text: text)
        case "key":    guard let key = args["key"] as? String, !key.isEmpty else { return nil }
                       return ReachControlEvent(kind: .keyPress, key: key)
        case "switch": return ReachControlEvent(kind: .switchWindow)
        default:       return nil
        }
    }

    private static func num(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }
    private static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private static func reply(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "{\"ok\":false}" }
        return text
    }
}
