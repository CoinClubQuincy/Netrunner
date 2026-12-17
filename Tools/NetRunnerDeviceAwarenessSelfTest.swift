#if DEBUG
import Foundation

// Device Awareness pillar — functional self-test (DEBUG + simulator only).
//
// Exercises the real posture->mode selector (debounce / hysteresis / manual override) and the
// energy/thermal operating-profile selection + stream-cap mapping. The platform SIGNALS
// (device posture, battery, thermal, connectivity, pocket) are supplied by the app at runtime;
// the DECISION logic proven here is what turns those signals into behaviour.
enum NetRunnerDeviceAwarenessSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        // --- Posture -> mode mapping ---
        guard NetRunnerMode.canonical(for: .folded) == .stella,
              NetRunnerMode.canonical(for: .halfFolded) == .laptop,
              NetRunnerMode.canonical(for: .unfolded) == .multiTenant,
              NetRunnerMode.canonical(for: .unknown) == nil else {
            return fail("canonical mapping")
        }

        // --- Debounce / hysteresis ---
        var sel = PostureModeSelector(initial: .stella, dwell: 0.3)
        let t = Date()
        _ = sel.update(posture: .unfolded, at: t)
        guard sel.mode == .stella else { return fail("committed before dwell") }
        guard sel.update(posture: .unfolded, at: t.addingTimeInterval(0.1)) == .stella else { return fail("committed mid-dwell") }
        // Flap back to current mode cancels the pending change…
        _ = sel.update(posture: .folded, at: t.addingTimeInterval(0.15))
        // …so a renewed candidate must restart the dwell timer.
        guard sel.update(posture: .unfolded, at: t.addingTimeInterval(0.2)) == .stella else { return fail("flap did not cancel") }
        guard sel.update(posture: .unfolded, at: t.addingTimeInterval(0.6)) == .multiTenant else { return fail("did not commit after dwell") }
        // Unknown posture holds the current mode (fail-safe).
        guard sel.update(posture: .unknown, at: t.addingTimeInterval(1.0)) == .multiTenant else { return fail("unknown did not hold") }
        // Manual override wins until cleared.
        sel.setManualOverride(.stella)
        guard sel.mode == .stella, sel.isManuallyOverridden,
              sel.update(posture: .unfolded, at: t.addingTimeInterval(2.0)) == .stella else { return fail("override not honoured") }
        sel.setManualOverride(nil)
        guard !sel.isManuallyOverridden else { return fail("override not cleared") }

        // --- Power profile selection (priority order) ---
        func cond(bat: Double = 0.9, lpm: Bool = false, th: ThermalState = .nominal,
                  net: Bool = true, pocket: Bool = false, interacting: Bool = true) -> DeviceConditions {
            DeviceConditions(batteryFraction: bat, lowPowerMode: lpm, thermal: th,
                             networkReachable: net, pocketed: pocket, userInteracting: interacting)
        }
        let P = NetRunnerPowerProfile.self
        guard P.profile(for: cond(th: .critical)) == .efficiency,
              P.profile(for: cond(net: false)) == .offline,
              P.profile(for: cond(pocket: true)) == .pocket,
              P.profile(for: cond(lpm: true)) == .efficiency,
              P.profile(for: cond(bat: 0.1)) == .efficiency,
              P.profile(for: cond(th: .serious)) == .efficiency,
              P.profile(for: cond(interacting: false)) == .balanced,
              P.profile(for: cond()) == .performance,
              // Protect the device first: critical thermal outranks offline/pocket.
              P.profile(for: cond(th: .critical, net: false, pocket: true)) == .efficiency else {
            return fail("power profile selection")
        }

        // --- Stream caps clamp DOWN monotonically as the profile tightens ---
        let perf = P.streamCaps(for: .performance)
        let bal = P.streamCaps(for: .balanced)
        let eff = P.streamCaps(for: .efficiency)
        let pk = P.streamCaps(for: .pocket)
        guard perf.maxFps >= bal.maxFps, bal.maxFps >= eff.maxFps, eff.maxFps >= pk.maxFps,
              perf.maxBitrateKbps >= bal.maxBitrateKbps, bal.maxBitrateKbps >= eff.maxBitrateKbps,
              perf.maxDimension >= bal.maxDimension, bal.maxDimension >= eff.maxDimension else {
            return fail("stream caps not monotonic")
        }

        return Outcome(ok: true, summary: "DEVICE PASS posture+power")
        #else
        return Outcome(ok: false, summary: "DEVICE simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "DEVICE FAIL \(why)") }
}
#endif
