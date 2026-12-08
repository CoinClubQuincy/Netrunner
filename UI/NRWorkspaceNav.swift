import CoreGraphics
import Foundation

// MARK: - Workspace navigation (R-DUO-2)
//
// Pure navigation rules for NetRunner's four established workspaces. No SwiftUI or UIKit: the
// standalone suite (Tests/NetRunnerStandalone/NRWorkspaceNavTests.swift) compiles this file with
// NRAdaptiveLayout.swift on macOS.
//
// - Unfolded (medium/expanded): a persistent vertical sidebar on the leading edge gives
//   permanent access to the four workspaces; Stella keeps her column beside the workspace. The
//   collapsed rail's width is part of the layout breakpoints; the labelled sidebar only opens
//   where both columns keep their full minimum, so opening or closing it never changes the layout.
// - Folded (compact): Stella dominant; the expandable sidebar (drawer) lists all four workspaces
//   and opens from its button or a swipe from the leading edge.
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

    /// Collapsed rail: icons only, a 44 pt touch target with room around it. Reserved by the
    /// two-column breakpoints.
    static let railWidth: CGFloat = 64
    /// Labelled sidebar at default text size (grows with the text).
    static let sidebarExpandedWidth: CGFloat = 188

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

    /// The layout for the usable window width: the two-column breakpoints count the rail.
    static func layoutMode(width: CGFloat, height: CGFloat = .infinity, textScale: CGFloat = 1,
                           previous: NRLayoutMode?, override: NRLayoutOverride = .auto) -> NRLayoutMode {
        NRAdaptiveLayout.mode(width: width - railWidth, height: height, textScale: textScale,
                              previous: previous, override: override)
    }

    /// The sidebar's width: none folded; the labelled sidebar when the owner keeps it open and
    /// both columns keep their full minimum beside it; otherwise the rail.
    static func sidebarWidth(total: CGFloat, mode: NRLayoutMode, textScale: CGFloat = 1, expandedPreferred: Bool) -> CGFloat {
        guard mode.twoColumn else { return 0 }
        let s = NRAdaptiveLayout.clampScale(textScale)
        let open = sidebarExpandedWidth * s
        let need = mode == .expanded ? NRAdaptiveLayout.expandedMinWidth(textScale: s)
                                     : NRAdaptiveLayout.twoColumnMinWidth(textScale: s)
        return expandedPreferred && total - open >= need ? open : railWidth
    }

    static func contentWidth(total: CGFloat, sidebar: CGFloat) -> CGFloat { max(0, total - sidebar) }

    /// Compact, one-handed: a rightward swipe that starts at the leading edge opens the sidebar.
    static let edgeWidth: CGFloat = 24
    static func edgeSwipeOpensSidebar(startX: CGFloat, dx: CGFloat, dy: CGFloat, twoColumn: Bool) -> Bool {
        !twoColumn && startX <= edgeWidth && dx >= 64 && dx > abs(dy) * 1.5
    }
}

/// The owner's sidebar choice (labelled or rail), kept across launches and folds.
struct NRSidebarStore {
    static let expandedKey = "nr.duo.sidebarExpanded"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func expanded() -> Bool { defaults.object(forKey: Self.expandedKey) as? Bool ?? true }

    func save(expanded: Bool) { defaults.set(expanded, forKey: Self.expandedKey) }
}
