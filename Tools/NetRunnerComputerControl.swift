import Foundation

// NetRunner Sill/Skydive pillar — computer-control authorization + takeover + stream params.
//
// Conversational computer operation (Skydive/Freefall parity) and graphical remote desktop
// (Sill parity) share one security spine, encoded here as pure logic:
//   * Action gate: observation is free; input injection needs an active owner-authorized control
//     grant; high-risk actions always need explicit per-action authorization. "Structured tools
//     before pixels" is the default observation preference.
//   * Screen/accessibility observation is UNTRUSTED. There is deliberately no API mapping an
//     observation to an authorization — on-screen content can never grant permission or issue a
//     command (mirrors the SSH untrusted-output rule).
//   * Owner takeover is immediate and absolute: once the owner takes manual control, no AI action
//     is permitted until they release it.
//   * Stream parameters clamp to device/thermal caps (adaptive bitrate/fps/resolution).
//
// The capture/encode/decode/render/input-injection stack (ScreenCaptureKit, VideoToolbox, Metal,
// CGEvent, accessibility APIs, the Freefall/Open-Computer-Use operator) is app-target and in the
// native-build register. Pure Foundation; unit-tested on its own by netrunner_preflight.py.

// MARK: - Action classification + gate

public enum ComputerActionClass: Equatable, Sendable { case observe, input, highRisk }

public enum ComputerAction: Equatable, Sendable {
    case screenshot
    case readAccessibilityTree
    case listWindows
    case moveMouse, click, scroll, drag, typeText, keyPress, switchWindow
    case deleteItem, emptyTrash, sendMessage, purchase, quitAllApps, runInApp

    public var classification: ComputerActionClass {
        switch self {
        case .screenshot, .readAccessibilityTree, .listWindows:
            return .observe
        case .moveMouse, .click, .scroll, .drag, .typeText, .keyPress, .switchWindow:
            return .input
        case .deleteItem, .emptyTrash, .sendMessage, .purchase, .quitAllApps, .runInApp:
            return .highRisk
        }
    }
}

public enum ComputerControlDecision: Equatable, Sendable {
    case allow
    case requireAuthorization(reason: String)
    case refusedManualTakeover
}

public enum ComputerControlGate {
    /// `hasActingGrant` must have been established through deterministic Authority with a strong
    /// factor — never by voice. `manualTakeover` short-circuits everything.
    public static func decide(_ action: ComputerAction, hasActingGrant: Bool, manualTakeover: Bool) -> ComputerControlDecision {
        if manualTakeover { return .refusedManualTakeover }
        switch action.classification {
        case .observe:
            return .allow
        case .input:
            return hasActingGrant
                ? .allow
                : .requireAuthorization(reason: "input injection needs an active owner-authorized control grant")
        case .highRisk:
            return .requireAuthorization(reason: "high-risk action requires explicit per-action owner authorization")
        }
    }
}

// MARK: - Control session (owner takeover)

public enum ControlSessionState: Equatable, Sendable { case idle, observing, aiActing, manualTakeover }

public enum ControlSessionEvent: Equatable, Sendable {
    case beginObserve, aiAct, aiDone, ownerTakeover, ownerRelease, stop
}

public struct ControlSession: Equatable, Sendable {
    public private(set) var state: ControlSessionState
    public init() { state = .idle }

    /// AI may act only while observing/aiActing and never during manual takeover.
    public var aiActionsAllowed: Bool { state == .observing || state == .aiActing }

    public enum TransitionError: Error, Equatable { case invalid(from: ControlSessionState, event: ControlSessionEvent) }

    public mutating func apply(_ event: ControlSessionEvent) throws {
        switch (state, event) {
        case (_, .stop):
            state = .idle
        case (_, .ownerTakeover):
            // Immediate and absolute from any state.
            state = .manualTakeover
        case (.manualTakeover, .ownerRelease):
            state = .observing
        case (.idle, .beginObserve):
            state = .observing
        case (.observing, .aiAct):
            state = .aiActing
        case (.aiActing, .aiDone):
            state = .observing
        default:
            throw TransitionError.invalid(from: state, event: event)
        }
    }
}

// MARK: - Adaptive stream parameters (Sill)

public struct ScreenStreamParameters: Equatable, Sendable {
    public let fps: Int
    public let bitrateKbps: Int
    public let maxDimension: Int

    public init(fps: Int, bitrateKbps: Int, maxDimension: Int) {
        self.fps = fps; self.bitrateKbps = bitrateKbps; self.maxDimension = maxDimension
    }

    public struct Caps: Equatable, Sendable {
        public let maxFps: Int
        public let maxBitrateKbps: Int
        public let maxDimension: Int
        public init(maxFps: Int, maxBitrateKbps: Int, maxDimension: Int) {
            self.maxFps = maxFps; self.maxBitrateKbps = maxBitrateKbps; self.maxDimension = maxDimension
        }
    }

    /// Clamp a requested profile to the device/thermal caps. Never upscales beyond caps.
    public func clamped(to caps: Caps) -> ScreenStreamParameters {
        ScreenStreamParameters(fps: max(1, min(fps, caps.maxFps)),
                               bitrateKbps: max(1, min(bitrateKbps, caps.maxBitrateKbps)),
                               maxDimension: max(1, min(maxDimension, caps.maxDimension)))
    }
}
