import Foundation

// NetRunner Duo-first — posture-driven mode selection (pure logic).
//
// The Duo's physical posture is the navigation mechanism: folded -> Core Stella, half-folded ->
// Laptop (remote desktop above, keyboard/trackpad below), unfolded -> Multi-Tenant workspace.
// This selector maps an ABSTRACT posture signal to the canonical mode with DEBOUNCE + HYSTERESIS
// so a brief or noisy posture change never flaps the interface, and supports an unobtrusive
// manual override. It does NOT invent a hinge-angle API: the platform supplies `DuoPosture`
// (from supported device posture / layout signals — that detection is in the native-build
// register), and `.unknown` falls back to holding the current mode.
//
// Pure Foundation; compiled and unit-tested on its own by Scripts/netrunner_preflight.py.

public enum DuoPosture: Equatable, Sendable { case folded, halfFolded, unfolded, unknown }

public enum NetRunnerMode: Equatable, Sendable {
    case stella        // folded — conversational/voice-first
    case laptop        // half-folded — remote desktop + keyboard/trackpad
    case multiTenant   // unfolded — parallel workspace

    public static func canonical(for posture: DuoPosture) -> NetRunnerMode? {
        switch posture {
        case .folded: return .stella
        case .halfFolded: return .laptop
        case .unfolded: return .multiTenant
        case .unknown: return nil
        }
    }
}

public struct PostureModeSelector: Equatable, Sendable {
    public let dwell: TimeInterval
    public private(set) var mode: NetRunnerMode
    private var manualOverride: NetRunnerMode?
    private var pending: (mode: NetRunnerMode, since: Date)?

    public init(initial: NetRunnerMode = .stella, dwell: TimeInterval = 0.3) {
        self.mode = initial
        self.dwell = dwell
    }

    public static func == (a: PostureModeSelector, b: PostureModeSelector) -> Bool {
        a.dwell == b.dwell && a.mode == b.mode && a.manualOverride == b.manualOverride
    }

    public var isManuallyOverridden: Bool { manualOverride != nil }

    /// Manual override wins until cleared (pass nil). Clearing resumes posture-driven selection
    /// on the next sample.
    public mutating func setManualOverride(_ mode: NetRunnerMode?) {
        manualOverride = mode
        if let m = mode { self.mode = m }
        pending = nil
    }

    /// Feed a posture sample; returns the currently committed mode. A change is committed only
    /// after the new posture has held continuously for `dwell`; flapping back cancels it.
    @discardableResult
    public mutating func update(posture: DuoPosture, at now: Date) -> NetRunnerMode {
        if let override = manualOverride { return override }
        guard let target = NetRunnerMode.canonical(for: posture) else {
            // .unknown — hold current mode, drop any in-flight pending change (fail safe).
            pending = nil
            return mode
        }
        if target == mode { pending = nil; return mode }

        if let p = pending, p.mode == target {
            if now.timeIntervalSince(p.since) >= dwell {
                mode = target
                pending = nil
            }
        } else {
            pending = (mode: target, since: now)   // new candidate: start the dwell timer
        }
        return mode
    }
}
