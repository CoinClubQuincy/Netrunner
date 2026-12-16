import Foundation

// Standalone suite for posture-driven mode selection: canonical mapping, debounce, hysteresis
// (flapping ignored), unknown-posture hold, and manual override.
// Compiled by Scripts/netrunner_preflight.py with Tools/NetRunnerPosture.swift.

@main
enum NetRunnerPostureTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }
    static func t(_ s: Double) -> Date { Date(timeIntervalSince1970: s) }

    static func main() {
        canonicalMapping()
        debounceCommitsAfterDwell()
        flappingIgnored()
        unknownHoldsCurrent()
        manualOverride()
        print("\nAll \(passed) NetRunner posture checks passed.")
    }

    static func canonicalMapping() {
        require(NetRunnerMode.canonical(for: .folded) == .stella, "posture: folded -> Stella")
        require(NetRunnerMode.canonical(for: .halfFolded) == .laptop, "posture: half-folded -> Laptop")
        require(NetRunnerMode.canonical(for: .unfolded) == .multiTenant, "posture: unfolded -> Multi-Tenant")
        require(NetRunnerMode.canonical(for: .unknown) == nil, "posture: unknown has no canonical mode")
    }

    static func debounceCommitsAfterDwell() {
        var s = PostureModeSelector(initial: .stella, dwell: 0.3)
        require(s.update(posture: .unfolded, at: t(0)) == .stella, "posture: change not committed immediately (debounce)")
        require(s.update(posture: .unfolded, at: t(0.2)) == .stella, "posture: still held before dwell elapses")
        require(s.update(posture: .unfolded, at: t(0.31)) == .multiTenant, "posture: committed after dwell")
    }

    static func flappingIgnored() {
        var s = PostureModeSelector(initial: .stella, dwell: 0.3)
        _ = s.update(posture: .unfolded, at: t(0))          // start pending unfolded
        _ = s.update(posture: .folded, at: t(0.1))          // flap back before dwell -> cancels
        require(s.update(posture: .folded, at: t(0.2)) == .stella, "posture: flapping back cancels the pending change")
        // Now a sustained unfold still works.
        _ = s.update(posture: .unfolded, at: t(1.0))
        require(s.update(posture: .unfolded, at: t(1.4)) == .multiTenant, "posture: sustained change still commits")
    }

    static func unknownHoldsCurrent() {
        var s = PostureModeSelector(initial: .laptop, dwell: 0.3)
        require(s.update(posture: .unknown, at: t(0)) == .laptop, "posture: unknown holds the current mode")
        _ = s.update(posture: .unfolded, at: t(1))
        require(s.update(posture: .unknown, at: t(1.1)) == .laptop, "posture: unknown drops an in-flight pending change (fail safe)")
    }

    static func manualOverride() {
        var s = PostureModeSelector(initial: .stella, dwell: 0.3)
        s.setManualOverride(.multiTenant)
        require(s.mode == .multiTenant && s.isManuallyOverridden, "posture: manual override takes effect")
        require(s.update(posture: .folded, at: t(5)) == .multiTenant, "posture: override wins over posture")
        s.setManualOverride(nil)
        _ = s.update(posture: .folded, at: t(6))
        require(s.update(posture: .folded, at: t(6.4)) == .stella, "posture: clearing override resumes posture-driven selection")
    }
}
