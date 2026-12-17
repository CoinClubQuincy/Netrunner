import Foundation

// MARK: - Reach control input (device -> Mac, over the sealed channel)
//
// A single pointer/keyboard input the device sends to the paired Mac for remote desktop control
// (Reach / Sill parity). It is a STRUCTURED intent, not pixels — the Mac maps it to a
// ComputerAction, runs it through ComputerControlGate (input needs an active owner grant; owner
// takeover short-circuits), and only then injects it. Coordinates are normalized (0...1) so they
// are resolution-independent; the Mac scales to the captured display.
//
// Shared by both halves (symlinked into the MacGateway package) so the device encoder and the Mac
// decoder cannot drift. Carries no authority: an event never grants permission — the grant lives in
// the ControlSession, established through deterministic Authority, never by voice or screen content.
//
// The actual CGEvent injection, capture and encode/decode live in the native-build register and are
// hardware-gated; this file is the verifiable protocol beneath them. Pure Foundation.

public struct ReachControlEvent: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case moveMouse, click, scroll, drag, typeText, keyPress, switchWindow
    }
    public let kind: Kind
    public let x: Double?        // normalized 0...1 pointer position (moveMouse/click/drag start)
    public let y: Double?
    public let dx: Double?       // normalized scroll/drag delta
    public let dy: Double?
    public let text: String?     // typeText payload
    public let key: String?      // keyPress chord, e.g. "return", "cmd+c"
    public let button: Int?      // click button: 0 left, 1 right

    public init(kind: Kind, x: Double? = nil, y: Double? = nil, dx: Double? = nil, dy: Double? = nil,
                text: String? = nil, key: String? = nil, button: Int? = nil) {
        self.kind = kind; self.x = x; self.y = y; self.dx = dx; self.dy = dy
        self.text = text; self.key = key; self.button = button
    }

    /// The gate-checkable action this input maps to. Every control input is class `.input`, so it is
    /// refused unless an owner-authorized control grant is active (ComputerControlGate).
    public var action: ComputerAction {
        switch kind {
        case .moveMouse: return .moveMouse
        case .click: return .click
        case .scroll: return .scroll
        case .drag: return .drag
        case .typeText: return .typeText
        case .keyPress: return .keyPress
        case .switchWindow: return .switchWindow
        }
    }
}

public enum ReachControlWire {
    public static func encode(_ e: ReachControlEvent) -> [String: Any] {
        var o: [String: Any] = ["kind": e.kind.rawValue]
        if let x = e.x { o["x"] = x }
        if let y = e.y { o["y"] = y }
        if let dx = e.dx { o["dx"] = dx }
        if let dy = e.dy { o["dy"] = dy }
        if let text = e.text { o["text"] = text }
        if let key = e.key { o["key"] = key }
        if let button = e.button { o["button"] = button }
        return o
    }

    public static func encodeData(_ e: ReachControlEvent) throws -> Data {
        try JSONSerialization.data(withJSONObject: encode(e))
    }

    public static func decode(_ data: Data) -> ReachControlEvent? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return decode(o)
    }

    public static func decode(_ o: [String: Any]) -> ReachControlEvent? {
        guard let raw = o["kind"] as? String, let kind = ReachControlEvent.Kind(rawValue: raw) else { return nil }
        // Normalized coordinates, when present, must be finite and within 0...1; reject tampering.
        func norm(_ v: Any?) -> Double?? {
            guard let d = v as? Double else { return v == nil ? .some(nil) : nil }
            guard d.isFinite, d >= 0, d <= 1 else { return nil }
            return .some(d)
        }
        func delta(_ v: Any?) -> Double?? {
            guard let d = v as? Double else { return v == nil ? .some(nil) : nil }
            guard d.isFinite, d >= -1, d <= 1 else { return nil }
            return .some(d)
        }
        guard let x = norm(o["x"]), let y = norm(o["y"]), let dx = delta(o["dx"]), let dy = delta(o["dy"]) else { return nil }
        return ReachControlEvent(kind: kind, x: x, y: y, dx: dx, dy: dy,
                                 text: o["text"] as? String, key: o["key"] as? String, button: o["button"] as? Int)
    }
}
