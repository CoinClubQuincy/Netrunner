import Foundation

// Standalone suite for energy/thermal operating-profile selection and the derived stream caps.
// Compiled by Scripts/netrunner_preflight.py with Tools/NetRunnerPowerProfile.swift and
// Tools/NetRunnerComputerControl.swift (ScreenStreamParameters).

@main
enum NetRunnerPowerProfileTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func cond(battery: Double = 0.9, lpm: Bool = false, thermal: ThermalState = .nominal,
                     net: Bool = true, pocket: Bool = false, interacting: Bool = true) -> DeviceConditions {
        DeviceConditions(batteryFraction: battery, lowPowerMode: lpm, thermal: thermal,
                         networkReachable: net, pocketed: pocket, userInteracting: interacting)
    }

    static func main() {
        selectionPriority()
        streamCapsThrottle()
        print("\nAll \(passed) NetRunner power-profile checks passed.")
    }

    static func selectionPriority() {
        require(NetRunnerPowerProfile.profile(for: cond()) == .performance, "power: healthy + interacting -> performance")
        require(NetRunnerPowerProfile.profile(for: cond(interacting: false)) == .balanced, "power: idle -> balanced")
        require(NetRunnerPowerProfile.profile(for: cond(lpm: true)) == .efficiency, "power: Low Power Mode -> efficiency")
        require(NetRunnerPowerProfile.profile(for: cond(battery: 0.1)) == .efficiency, "power: low battery -> efficiency")
        require(NetRunnerPowerProfile.profile(for: cond(thermal: .serious)) == .efficiency, "power: serious thermal -> efficiency")
        require(NetRunnerPowerProfile.profile(for: cond(pocket: true)) == .pocket, "power: pocketed -> pocket")
        require(NetRunnerPowerProfile.profile(for: cond(net: false)) == .offline, "power: no network -> offline")
        // Priority: critical thermal beats everything (protect the device) even while pocketed.
        require(NetRunnerPowerProfile.profile(for: cond(thermal: .critical, pocket: true)) == .efficiency,
                "power: critical thermal overrides pocket")
        // Offline beats pocket when both apply (capability constraint first).
        require(NetRunnerPowerProfile.profile(for: cond(net: false, pocket: true)) == .offline,
                "power: offline overrides pocket")
    }

    static func streamCapsThrottle() {
        // A greedy 120fps/20Mbit/4K request clamps DOWN per profile.
        let greedy = ScreenStreamParameters(fps: 120, bitrateKbps: 20_000, maxDimension: 4096)
        let perf = greedy.clamped(to: NetRunnerPowerProfile.streamCaps(for: .performance))
        require(perf == ScreenStreamParameters(fps: 120, bitrateKbps: 12_000, maxDimension: 1920),
                "power: performance allows high fps, caps bitrate/resolution")
        let eff = greedy.clamped(to: NetRunnerPowerProfile.streamCaps(for: .efficiency))
        require(eff == ScreenStreamParameters(fps: 30, bitrateKbps: 3_000, maxDimension: 1280),
                "power: efficiency throttles fps/bitrate/resolution hard")
        let pocket = greedy.clamped(to: NetRunnerPowerProfile.streamCaps(for: .pocket))
        require(pocket.fps == 1, "power: pocket effectively suspends video (1 fps)")
    }
}
