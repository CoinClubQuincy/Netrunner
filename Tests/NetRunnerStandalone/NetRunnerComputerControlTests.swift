import Foundation

// Standalone regression suite for the Sill/Skydive pillar: computer-action gate, owner-takeover
// state machine, and adaptive stream-parameter clamping.
// Compiled by Scripts/netrunner_preflight.py with Tools/NetRunnerComputerControl.swift.

@main
enum NetRunnerComputerControlTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func main() {
        observationIsFree()
        inputNeedsGrant()
        highRiskAlwaysExplicit()
        manualTakeoverRefusesEverything()
        takeoverStateMachine()
        streamClamp()
        print("\nAll \(passed) NetRunner computer-control checks passed.")
    }

    static func observationIsFree() {
        for a in [ComputerAction.screenshot, .readAccessibilityTree, .listWindows] {
            require(ComputerControlGate.decide(a, hasActingGrant: false, manualTakeover: false) == .allow,
                    "control: observation \(a) allowed without a grant")
        }
    }

    static func inputNeedsGrant() {
        let click = ComputerAction.click
        if case .requireAuthorization = ComputerControlGate.decide(click, hasActingGrant: false, manualTakeover: false) {
            require(true, "control: input without grant needs authorization")
        } else { require(false, "control: input without grant must require authorization") }
        require(ComputerControlGate.decide(click, hasActingGrant: true, manualTakeover: false) == .allow,
                "control: input with an active grant allowed")
    }

    static func highRiskAlwaysExplicit() {
        for a in [ComputerAction.deleteItem, .emptyTrash, .sendMessage, .purchase, .quitAllApps, .runInApp] {
            if case .requireAuthorization = ComputerControlGate.decide(a, hasActingGrant: true, manualTakeover: false) {
                require(true, "control: high-risk \(a) needs explicit authorization even with a grant")
            } else { require(false, "control: high-risk \(a) must require authorization") }
        }
    }

    static func manualTakeoverRefusesEverything() {
        for a in [ComputerAction.screenshot, .click, .deleteItem] {
            require(ComputerControlGate.decide(a, hasActingGrant: true, manualTakeover: true) == .refusedManualTakeover,
                    "control: \(a) refused during manual takeover")
        }
    }

    static func takeoverStateMachine() {
        var s = ControlSession()
        try! s.apply(.beginObserve); require(s.state == .observing, "session: observing")
        try! s.apply(.aiAct); require(s.state == .aiActing && s.aiActionsAllowed, "session: ai acting")
        try! s.apply(.ownerTakeover)
        require(s.state == .manualTakeover && !s.aiActionsAllowed, "session: owner takeover halts AI immediately")
        try! s.apply(.ownerRelease); require(s.state == .observing, "session: owner releases control")

        var t = ControlSession()
        var threw = false
        do { try t.apply(.aiAct) } catch { threw = true }   // can't act before observing
        require(threw, "session: aiAct before observe rejected")
    }

    static func streamClamp() {
        let caps = ScreenStreamParameters.Caps(maxFps: 60, maxBitrateKbps: 8000, maxDimension: 1920)
        let requested = ScreenStreamParameters(fps: 120, bitrateKbps: 20000, maxDimension: 4096)
        let c = requested.clamped(to: caps)
        require(c == ScreenStreamParameters(fps: 60, bitrateKbps: 8000, maxDimension: 1920),
                "stream: clamps down to device/thermal caps")
        let modest = ScreenStreamParameters(fps: 30, bitrateKbps: 4000, maxDimension: 1280)
        require(modest.clamped(to: caps) == modest, "stream: never upscales a profile already under caps")
    }
}
