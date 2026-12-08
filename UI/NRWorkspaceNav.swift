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
//   layout breakpoints are unchanged (3c50eff); the sidebar takes the form the remaining width
//   allows (labelled, rail, or icons in Stella's header), so it never changes the layout.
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

    /// The layout for the usable window width: exactly the 3c50eff rules (NRAdaptiveLayout,
    /// full width). The sidebar never moves a breakpoint; it takes the form the remaining width allows.
    static func layoutMode(width: CGFloat, height: CGFloat = .infinity, textScale: CGFloat = 1,
                           previous: NRLayoutMode?, override: NRLayoutOverride = .auto) -> NRLayoutMode {
        NRAdaptiveLayout.mode(width: width, height: height, textScale: textScale, previous: previous, override: override)
    }

    /// Four 44 pt workspace icons and the expand control in Stella's column header (the
    /// narrowest two-column form).
    static let headerIconsWidth: CGFloat = 5 * 44

    /// The rail's and the header's expand control: keep the labels open where they fit beside
    /// the columns (the owner's saved choice), otherwise slide them over the columns.
    static func expandAction(form: NRSidebarForm, labelledFits: Bool) -> NRExpandAction {
        labelledFits && form == .rail ? .persist : .overlay
    }

    /// The sidebar's form for a two-column layout: the labelled sidebar where the owner keeps it
    /// open and both columns keep their full minimum beside it; else the rail where they still
    /// do; else the four workspace icons in Stella's header (no width taken). A pure function of
    /// width, mode and text size: it never feeds back into the mode, so it cannot flap.
    static func sidebarForm(total: CGFloat, mode: NRLayoutMode, textScale: CGFloat = 1,
                            expandedPreferred: Bool) -> NRSidebarForm {
        guard mode.twoColumn else { return .none }
        let s = NRAdaptiveLayout.clampScale(textScale)
        let need = mode == .expanded ? NRAdaptiveLayout.expandedMinWidth(textScale: s)
                                     : NRAdaptiveLayout.twoColumnMinWidth(textScale: s)
        if expandedPreferred && total - NRSidebarForm.labelled.width(textScale: s) >= need { return .labelled }
        if total - railWidth >= need { return .rail }
        return .header
    }

    static func contentWidth(total: CGFloat, sidebar: CGFloat) -> CGFloat { max(0, total - sidebar) }

    /// Compact, one-handed: a rightward flick that starts at the leading edge opens the sidebar.
    /// A slow drag (text selection) does not.
    static let edgeWidth: CGFloat = 24
    static let edgeSwipeMinVelocity: CGFloat = 300
    /// Workspace pages (Multi-Terminal, Cyberdeck): a pass-through page gesture that only acts
    /// on a flick starting this close to the edge, so the pages' own taps, pans and scrolls work.
    static let pageEdgeWidth: CGFloat = 16
    static func edgeSwipeOpensSidebar(startX: CGFloat, dx: CGFloat, dy: CGFloat, velocityX: CGFloat,
                                      twoColumn: Bool, edge: CGFloat = edgeWidth) -> Bool {
        !twoColumn && startX <= edge && dx >= 64 && dx > abs(dy) * 1.5 && velocityX >= edgeSwipeMinVelocity
    }
}

/// How the unfolded navigation shows the four workspaces.
enum NRSidebarForm: String, Sendable {
    /// Folded: no permanent sidebar (the expandable drawer instead).
    case none
    /// Icons in Stella's column header: two columns at their minimum leave no room for a rail.
    case header
    /// The 64 pt icon rail.
    case rail
    /// Icons and titles.
    case labelled

    func width(textScale: CGFloat) -> CGFloat {
        switch self {
        case .none, .header: return 0
        case .rail: return NRWorkspaceNav.railWidth
        case .labelled: return NRWorkspaceNav.sidebarExpandedWidth * NRAdaptiveLayout.clampScale(textScale)
        }
    }

    var showsWorkspaces: Bool { self != .none }
}

enum NRExpandAction: Equatable, Sendable {
    /// Save the owner's choice: the labelled sidebar beside the columns.
    case persist
    /// Slide the labelled sidebar over the columns for now.
    case overlay
}

/// The labelled sidebar slid over the columns from the rail or the header icons. It reserves no
/// width, so the layout mode, the column widths and Stella's view never change. Transient: it is
/// never saved, and closes on a selection, an outside tap, VoiceOver escape and a layout change.
struct NRSidebarOverlay: Equatable, Sendable {
    enum Event: Sendable {
        case open, toggle, select, outsideTap, escape
        case layoutChanged(NRLayoutMode, NRLayoutMode)
        case formChanged(NRSidebarForm)
    }

    static let reservedWidth: CGFloat = 0

    private(set) var isOpen = false

    static func canOffer(_ form: NRSidebarForm) -> Bool { form == .rail || form == .header }

    static func width(total: CGFloat, textScale: CGFloat) -> CGFloat {
        min(NRSidebarForm.labelled.width(textScale: textScale), max(0, total))
    }

    mutating func handle(_ event: Event, form: NRSidebarForm) {
        switch event {
        case .open:
            if Self.canOffer(form) { isOpen = true }
        case .toggle:
            isOpen = isOpen ? false : Self.canOffer(form)
        case .select, .outsideTap, .escape:
            isOpen = false
        case let .layoutChanged(old, new):
            if old != new { isOpen = false }
        case let .formChanged(new):
            if !Self.canOffer(new) { isOpen = false }
        }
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
