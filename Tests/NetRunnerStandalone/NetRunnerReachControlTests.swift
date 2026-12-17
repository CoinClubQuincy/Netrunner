import Foundation

// Standalone suite for Reach control input (ReachControlEvent / ReachControlWire) composed with the
// ComputerControlGate spine. Proves the device encoder and Mac decoder round-trip every input kind,
// that each maps to the right gate-checkable ComputerAction, that input is refused without an owner
// grant and during manual takeover, and that out-of-range (tampered) coordinates are rejected.
// Pure Foundation. Compiled by Scripts/netrunner_preflight.py with NetRunnerComputerControl.swift +
// ReachControlInput.swift.

@main
enum NetRunnerReachControlTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func main() {
        // 1) Round-trip every kind through the wire.
        let samples: [ReachControlEvent] = [
            ReachControlEvent(kind: .moveMouse, x: 0.5, y: 0.25),
            ReachControlEvent(kind: .click, x: 0.1, y: 0.9, button: 1),
            ReachControlEvent(kind: .scroll, dx: 0.0, dy: -0.3),
            ReachControlEvent(kind: .drag, x: 0.2, y: 0.2, dx: 0.4, dy: 0.1),
            ReachControlEvent(kind: .typeText, text: "hello"),
            ReachControlEvent(kind: .keyPress, key: "cmd+c"),
            ReachControlEvent(kind: .switchWindow),
        ]
        for e in samples {
            let data = try! ReachControlWire.encodeData(e)
            require(ReachControlWire.decode(data) == e, "round trip \(e.kind.rawValue)")
        }
        require(samples.count == ReachControlEvent.Kind.allCases.count, "every input kind is covered")

        // 2) Each input maps to an .input-class action (never observe/highRisk).
        for e in samples {
            require(e.action.classification == .input, "\(e.kind.rawValue) is class .input")
        }

        // 3) Gate: input is refused without an owner grant, allowed with one, refused during takeover.
        let click = ReachControlEvent(kind: .click, x: 0.5, y: 0.5).action
        if case .requireAuthorization = ComputerControlGate.decide(click, hasActingGrant: false, manualTakeover: false) {
            require(true, "input refused without an owner grant")
        } else { require(false, "input refused without an owner grant") }
        require(ComputerControlGate.decide(click, hasActingGrant: true, manualTakeover: false) == .allow,
                "input allowed with an active grant")
        require(ComputerControlGate.decide(click, hasActingGrant: true, manualTakeover: true) == .refusedManualTakeover,
                "owner takeover refuses all AI input")

        // 4) A control session gates AI input by state; owner takeover is immediate and absolute.
        var session = ControlSession()
        require(!session.aiActionsAllowed, "idle session blocks AI input")
        try! session.apply(.beginObserve)
        require(session.aiActionsAllowed, "observing session allows AI input")
        try! session.apply(.ownerTakeover)
        require(!session.aiActionsAllowed, "manual takeover blocks AI input")

        // 5) Tampered coordinates (out of range / non-finite) are rejected at decode.
        let bad = try! JSONSerialization.data(withJSONObject: ["kind": "click", "x": 9.0, "y": 0.5])
        require(ReachControlWire.decode(bad) == nil, "out-of-range coordinate is rejected")
        let unknown = try! JSONSerialization.data(withJSONObject: ["kind": "frobnicate"])
        require(ReachControlWire.decode(unknown) == nil, "unknown input kind is rejected")

        print("\nAll \(passed) NetRunner Reach control-input checks passed.")
    }
}
