import Foundation
import SwiftUI
import UIKit

// MARK: - TEMPORARY: Duo layout diagnostics (development only)
//
// A small read-out the owner can read on the physical foldable to report real window sizes.
// Off by default. Turn on and off in Settings > Development, the phone drawer or the rail's More
// menu ("Layout diagnostics (dev)"), or launch with
// `-nr.duo.diagnostics YES`. Read-only: it never takes a touch.
//
// TO REMOVE: delete this file, the `DUO-DIAG` lines in NetRunnerRoot.swift (drawer row and
// overlay) and the file's entries in PhoneClaw.xcodeproj. Nothing else depends on it.
// It shows only geometry, counters and a short local session tag: no conversation text, no secrets.

enum NRDuoDiagnostics {
    static let enabledKey = "nr.duo.diagnostics"
}

#if DEBUG || NR_DIAGNOSTICS
// Compiled only into Debug builds and founder device builds made with
// SWIFT_ACTIVE_COMPILATION_CONDITIONS including NR_DIAGNOSTICS; never into a distribution build.
/// What the root measured for this frame.
struct NRDuoMetrics: Equatable {
    var content: CGSize          // the root's area inside the safe area
    var insets: EdgeInsets       // safe-area insets around it
    var mode: NRLayoutMode
    var override: NRLayoutOverride
    var stellaWidth: CGFloat
    var workspace: CGSize
    var terminalsShown: Int
    var terminalsWanted: Int
    /// R-DUO-3: "window w×h · insets T L B R · usable w · nav: phone | rail" (NRWorkspaceNav).
    var navLine: String = ""

    var window: CGSize {
        CGSize(width: content.width + insets.leading + insets.trailing,
               height: content.height + insets.top + insets.bottom)
    }
}

struct NRDuoDiagnosticsPanel: View {
    let metrics: NRDuoMetrics
    let switchCount: Int
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    @Environment(\.scenePhase) private var phase
    @State private var phaseLog: [String] = []
    @ObservedObject private var engineProbe = NRDuoEngineProbe.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("DEV · LAYOUT DIAGNOSTICS · TEMPORARY · turn off in Settings")
                .font(Theme.mono(9, weight: .semibold)).foregroundStyle(Theme.warning)
                .lineLimit(1).minimumScaleFactor(0.7)
            ForEach(lines, id: \.self) { line in
                Text(line).font(Theme.mono(10)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            // One machine-readable line for the continuity UI test: layout mode, switches, Stella
            // view instances, chat turns.
            Text(probeLine)
                .font(Theme.mono(8)).foregroundStyle(Theme.textTertiary)
                .lineLimit(1).minimumScaleFactor(0.5)
                .accessibilityIdentifier("duo.diag.probe")
                .accessibilityLabel(probeLine)
        }
        .padding(8)
        .frame(maxWidth: 360, alignment: .leading)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.warning.opacity(0.5), lineWidth: 1))
        // Read-only: never takes a touch from the screen beneath it.
        .allowsHitTesting(false)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("duo.diag")
        .onChange(of: phase, initial: true) { _, p in
            let t = Date().formatted(date: .omitted, time: .standard)
            phaseLog = Array((phaseLog + ["\(t) \(String(describing: p))"]).suffix(3))
        }
    }

    private var probeLine: String {
        "mode=\(metrics.mode.rawValue) switches=\(switchCount) stellaViews=\(NRViewLifetime.created["stella", default: 0])"
            + " user=\(engineProbe.userTurns) replies=\(engineProbe.replies) busy=\(engineProbe.busy ? 1 : 0)"
            + " session=\(engineProbe.sessionTag) terms=\(metrics.terminalsShown)/\(metrics.terminalsWanted)"
    }

    private var lines: [String] {
        let m = metrics
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        let screen = scene?.screen
        let orientation = scene.map { Self.name($0.effectiveGeometry.interfaceOrientation) } ?? "?"
        return [
            "device \(Self.model) · iOS \(UIDevice.current.systemVersion) · idiom \(Self.idiom)",
            "window \(Self.f(m.window.width))×\(Self.f(m.window.height)) pt · content \(Self.f(m.content.width))×\(Self.f(m.content.height))",
            "screen \(screen.map { "\(Self.f($0.bounds.width))×\(Self.f($0.bounds.height)) pt @\(Self.f($0.scale))x" } ?? "?")"
                + (screen.map { " native \(Self.f($0.nativeBounds.width))×\(Self.f($0.nativeBounds.height))" } ?? ""),
            "safe area T\(Self.f(m.insets.top)) L\(Self.f(m.insets.leading)) B\(Self.f(m.insets.bottom)) R\(Self.f(m.insets.trailing))",
            m.navLine,
            "orientation \(orientation) · size class H \(Self.name(hSize)) V \(Self.name(vSize))",
            "layout \(m.mode.rawValue.uppercased()) (override \(m.override.rawValue)) · switches \(switchCount)",
            "stella \(Self.f(m.stellaWidth)) pt · workspace \(Self.f(m.workspace.width))×\(Self.f(m.workspace.height))",
            "terminals shown \(m.terminalsShown) of \(m.terminalsWanted)",
            "scene " + phaseLog.joined(separator: " → "),
        ]
    }

    private static func f(_ v: CGFloat) -> String { String(format: v.rounded() == v ? "%.0f" : "%.1f", v) }

    private static func name(_ s: UserInterfaceSizeClass?) -> String {
        switch s {
        case .compact: return "compact"
        case .regular: return "regular"
        default: return "none"
        }
    }

    private static func name(_ o: UIInterfaceOrientation) -> String {
        switch o {
        case .portrait: return "portrait"
        case .portraitUpsideDown: return "portrait↓"
        case .landscapeLeft: return "landscapeL"
        case .landscapeRight: return "landscapeR"
        default: return "unknown"
        }
    }

    private static var idiom: String {
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: return "phone"
        case .pad: return "pad"
        default: return "other"
        }
    }

    /// Hardware model (e.g. iPhone19,4); the simulator reports the model it simulates.
    private static var model: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim + " (sim)" }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

/// Counts read from the engine for the probe line (turn counts, busy flag, the first 8 characters
/// of the local session id; no text). Updated by the root.
@MainActor
final class NRDuoEngineProbe: ObservableObject {
    static let shared = NRDuoEngineProbe()
    @Published var userTurns = 0
    @Published var replies = 0
    @Published var busy = false
    @Published var sessionTag = "-"

    func update(engine: AgentEngine) {
        let user = engine.messages.filter { $0.role == .user }.count
        let replies = engine.messages.filter { $0.role == .assistant }.count
        let tag = String(engine.sessionStore.currentSessionID.uuidString.prefix(8))
        if user != userTurns { userTurns = user }
        if replies != self.replies { self.replies = replies }
        if engine.isProcessing != busy { busy = engine.isProcessing }
        if tag != sessionTag { sessionTag = tag }
    }
}
#endif
