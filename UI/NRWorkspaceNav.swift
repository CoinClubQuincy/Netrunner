import CoreGraphics
import Foundation

// MARK: - Workspace navigation (R-DUO-2, corrected by founder ruling R-DUO-3)
//
// Pure navigation rules for NetRunner's four established workspaces. No SwiftUI or UIKit: the
// standalone suite (Tests/NetRunnerStandalone/NRWorkspaceNavTests.swift) compiles this file with
// NRAdaptiveLayout.swift on macOS.
//
// - The navigation chrome depends only on the usable window width (window minus the leading and
//   trailing safe-area insets): below `railMinUsableWidth` (480 pt) the phone navigation NetRunner
//   had at 3c50eff (header menu button + drawer, "Switch screen" menu, no bottom bar); from 480 pt
//   a persistent 80 pt navigation rail on the leading edge with the four workspaces. No drawer,
//   no bottom bar and no top tabs beside the rail. Independent of Dynamic Type.
// - The content arrangement (Stella beside the workspace, expanded workstation) keeps the 3c50eff
//   breakpoints (NRAdaptiveLayout), applied to the width left after the rail.
// - Navigation state (screen mode, workspace beside Stella, Quickhacks open, compact page) lives
//   above the layout switch; these rules only read it, so a fold never resets it.

/// Screen modes. Quickhacks are not a mode: they open over (compact) or in (unfolded) the workspace.
enum NRMode: String, CaseIterable, Identifiable {
    case stella, multi, map
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stella: return "Stella"
        case .multi: return "Multi-Terminal"
        case .map: return "Cyberdeck"
        }
    }
}

/// The four established workspaces. Settings is not a workspace (it stays a sheet).
enum NRWorkspace: String, CaseIterable, Codable, Sendable {
    case stella, multi, cyberdeck, quickhack

    init(mode: NRMode) {
        switch mode {
        case .stella: self = .stella
        case .multi: self = .multi
        case .map: self = .cyberdeck
        }
    }

    var title: String {
        switch self {
        case .stella: return NRMode.stella.title
        case .multi: return NRMode.multi.title
        case .cyberdeck: return NRMode.map.title
        case .quickhack: return "Quickhacks"
        }
    }

    /// SF Symbol; the same symbols the earlier tabs and menus used.
    var symbol: String {
        switch self {
        case .stella: return "waveform"
        case .multi: return "rectangle.split.1x2"
        case .cyberdeck: return "point.3.connected.trianglepath.dotted"
        case .quickhack: return "hexagon"
        }
    }

    var mode: NRMode? {
        switch self {
        case .stella: return .stella
        case .multi: return .multi
        case .cyberdeck: return .map
        case .quickhack: return nil
        }
    }

    /// Unfolded sidebar item id (the ids the earlier top tabs carried).
    var tabID: String { "nav.tab." + title }
    /// Compact sidebar (drawer) row id.
    var drawerID: String { "drawer." + title }
}

enum NRNavAction: Equatable, Sendable {
    /// Show this screen mode. `closesQuickhack`: the workspace replaces open Quickhacks (which
    /// ends their tools, as Close does); choosing Stella never does.
    case select(NRMode, closesQuickhack: Bool)
    case openQuickhack
    /// Quickhack mode is off: explain and offer to turn it on (never open them).
    case quickhackOff
}

enum NRWorkspaceNav {
    static let items: [NRWorkspace] = NRWorkspace.allCases

    /// The rail from this usable window width (points, inside the side safe areas). No iPhone
    /// slab is wider than 440 pt in portrait; the unfolded foldable is. One constant, one place.
    static let railMinUsableWidth: CGFloat = 480
    /// Material 3 navigation rail width.
    static let navRailWidth: CGFloat = 80
    /// Rail item touch target (48 x 48 pt).
    static let railItemTarget: CGFloat = 48
    /// Rail labels stay on one line and shrink to this factor before truncating.
    static let railLabelMinScale: CGFloat = 0.7
    /// The rail lists exactly the four workspaces.
    static let railItems: [NRWorkspace] = items

    static func action(for item: NRWorkspace, quickhackEnabled: Bool) -> NRNavAction {
        switch item {
        case .stella: return .select(.stella, closesQuickhack: false)
        case .multi: return .select(.multi, closesQuickhack: true)
        case .cyberdeck: return .select(.map, closesQuickhack: true)
        case .quickhack: return quickhackEnabled ? .openQuickhack : .quickhackOff
        }
    }

    /// The workspace on screen beside Stella. Two columns always show one: the last workspace
    /// used (Multi-Terminal at first) when Stella is the selected mode.
    static func workspaceMode(mode: NRMode, saved: String, twoColumn: Bool) -> NRMode {
        guard twoColumn && mode == .stella else { return mode }
        return saved == NRMode.map.rawValue ? .map : .multi
    }

    /// The item the navigation marks as selected: unfolded, the workspace beside Stella; folded,
    /// the one panel on screen.
    static func selected(mode: NRMode, saved: String, showQuickhack: Bool, twoColumn: Bool, phonePage: Int) -> NRWorkspace {
        if showQuickhack { return .quickhack }
        if twoColumn { return NRWorkspace(mode: workspaceMode(mode: mode, saved: saved, twoColumn: true)) }
        return mode == .stella || phonePage == 0 ? .stella : NRWorkspace(mode: mode)
    }

    /// Everything visible: unfolded, Stella is always on screen beside the selected workspace.
    static func onScreen(mode: NRMode, saved: String, showQuickhack: Bool, twoColumn: Bool, phonePage: Int) -> Set<NRWorkspace> {
        let main = selected(mode: mode, saved: saved, showQuickhack: showQuickhack, twoColumn: twoColumn, phonePage: phonePage)
        return twoColumn ? [.stella, main] : [main]
    }

    // MARK: Widths

    static func usableWidth(window: CGFloat, leadingInset: CGFloat, trailingInset: CGFloat) -> CGFloat {
        max(0, window - max(0, leadingInset) - max(0, trailingInset))
    }

    static func chrome(usableWidth: CGFloat) -> NRNavChrome {
        usableWidth >= railMinUsableWidth ? .rail : .phone
    }

    /// The content layout for a content width: exactly the 3c50eff rules (NRAdaptiveLayout).
    static func layoutMode(width: CGFloat, height: CGFloat = .infinity, textScale: CGFloat = 1,
                           previous: NRLayoutMode?, override: NRLayoutOverride = .auto) -> NRLayoutMode {
        NRAdaptiveLayout.mode(width: width, height: height, textScale: textScale, previous: previous, override: override)
    }

    /// Navigation chrome from the usable width; the content layout from what the chrome leaves.
    static func resolve(window: CGFloat, height: CGFloat, leadingInset: CGFloat, trailingInset: CGFloat,
                        textScale: CGFloat, previous: NRLayoutMode?, override: NRLayoutOverride = .auto) -> NRNavLayout {
        let usable = usableWidth(window: window, leadingInset: leadingInset, trailingInset: trailingInset)
        let chrome = chrome(usableWidth: usable)
        let content = max(0, usable - chrome.reservedWidth)
        let mode = layoutMode(width: content, height: height, textScale: textScale, previous: previous, override: override)
        return NRNavLayout(chrome: chrome, usable: usable, contentWidth: content, mode: mode)
    }

    /// The 3c50eff workspace tabs above the columns: phone navigation only, when the owner forces
    /// two columns with the layout override on a narrow window. Never beside the rail.
    static func showsTopTabs(chrome: NRNavChrome, mode: NRLayoutMode) -> Bool {
        chrome == .phone && mode.twoColumn
    }

    /// Settings > Layout diagnostics read-out line.
    static func diagnosticsLine(_ nav: NRNavLayout, window: CGSize, top: CGFloat, leading: CGFloat,
                                bottom: CGFloat, trailing: CGFloat) -> String {
        "window \(f(window.width))×\(f(window.height)) · insets T\(f(top)) L\(f(leading)) B\(f(bottom)) R\(f(trailing))"
            + " · usable \(f(nav.usable)) · nav: \(nav.chrome.diagnosticName)"
    }

    private static func f(_ v: CGFloat) -> String { String(format: v.rounded() == v ? "%.0f" : "%.1f", Double(v)) }
}

/// Phone navigation (3c50eff) or the navigation rail (R-DUO-3).
enum NRNavChrome: String, Sendable {
    case phone, rail

    var reservedWidth: CGFloat { self == .rail ? NRWorkspaceNav.navRailWidth : 0 }
    /// The header menu button and its drawer (phone only).
    var hasDrawer: Bool { self == .phone }
    /// NetRunner never had a bottom navigation bar; the rail replaces any.
    var hasBottomBar: Bool { false }
    /// The R-DUO-2 edge-swipe drawer existed only for the sidebar work; removed.
    var hasEdgeSwipe: Bool { false }
    var diagnosticName: String { rawValue }
}

struct NRNavLayout: Equatable, Sendable {
    let chrome: NRNavChrome
    /// Window width minus the side safe-area insets.
    let usable: CGFloat
    /// What the chrome leaves for Stella and the workspace.
    let contentWidth: CGFloat
    /// Content arrangement (3c50eff breakpoints on `contentWidth`).
    let mode: NRLayoutMode
}
