import Foundation

// NetRunner Duo-first — energy/thermal operating-profile selection (pure logic).
//
// The Duo is the primary device, engineered for all-day use. This selects one of five operating
// profiles from live device conditions and derives the remote-desktop stream caps, so battery,
// thermal pressure, Low Power Mode and connectivity actually throttle the heaviest workloads
// (video decode / inference / network) while host-side execution continues untouched.
//
// The signals (UIDevice battery, ProcessInfo.lowPowerMode/thermalState, NWPathMonitor, pocket
// detection, MetricKit measurement) are supplied by the app; that wiring is in the native-build
// register. The selection and stream-cap mapping here are verifiable.
//
// Compiled and unit-tested on its own by netrunner_preflight.py, with NetRunnerComputerControl.swift.

public enum ThermalState: Int, Equatable, Sendable, Comparable {
    case nominal = 0, fair = 1, serious = 2, critical = 3
    public static func < (a: ThermalState, b: ThermalState) -> Bool { a.rawValue < b.rawValue }
}

public enum PowerProfile: Equatable, Sendable {
    case performance   // maximum responsiveness / visual quality
    case balanced      // adaptive
    case efficiency    // reduced rendering/inference/network
    case pocket        // voice-first, minimal visual processing
    case offline       // local intelligence + local data only
}

public struct DeviceConditions: Equatable, Sendable {
    public let batteryFraction: Double   // 0...1
    public let lowPowerMode: Bool
    public let thermal: ThermalState
    public let networkReachable: Bool
    public let pocketed: Bool             // AirPods engaged, screen not in active use
    public let userInteracting: Bool
    public init(batteryFraction: Double, lowPowerMode: Bool, thermal: ThermalState,
                networkReachable: Bool, pocketed: Bool, userInteracting: Bool) {
        self.batteryFraction = batteryFraction; self.lowPowerMode = lowPowerMode
        self.thermal = thermal; self.networkReachable = networkReachable
        self.pocketed = pocketed; self.userInteracting = userInteracting
    }
}

public enum NetRunnerPowerProfile {
    /// Priority order: protect the device first (critical thermal), then capability constraints
    /// (offline), then the hands-free case (pocket), then conserve (LPM / low battery / serious
    /// thermal), then idle (balanced), else full performance.
    public static func profile(for c: DeviceConditions) -> PowerProfile {
        if c.thermal == .critical { return .efficiency }
        if !c.networkReachable { return .offline }
        if c.pocketed { return .pocket }
        if c.lowPowerMode || c.batteryFraction < 0.20 || c.thermal == .serious { return .efficiency }
        if !c.userInteracting { return .balanced }
        return .performance
    }

    /// Remote-desktop stream caps per profile. `ScreenStreamParameters.clamped(to:)` (pillar 6)
    /// then clamps any requested profile down to these — never up.
    public static func streamCaps(for profile: PowerProfile) -> ScreenStreamParameters.Caps {
        switch profile {
        case .performance: return .init(maxFps: 120, maxBitrateKbps: 12_000, maxDimension: 1920)
        case .balanced:    return .init(maxFps: 60,  maxBitrateKbps: 8_000,  maxDimension: 1680)
        case .efficiency:  return .init(maxFps: 30,  maxBitrateKbps: 3_000,  maxDimension: 1280)
        case .pocket:      return .init(maxFps: 1,   maxBitrateKbps: 500,    maxDimension: 640)   // video effectively suspended
        case .offline:     return .init(maxFps: 1,   maxBitrateKbps: 500,    maxDimension: 640)   // remote desktop unavailable
        }
    }
}
