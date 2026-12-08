import CoreGraphics
import Foundation

/// R-DUO-2 navigation model (founder standard, 2026-12-08): the four workspaces, what each
/// selection does, which item is on screen, the sidebar width inside the layout breakpoints and
/// the saved sidebar state. Compiled with UI/NRAdaptiveLayout.swift and UI/NRWorkspaceNav.swift.
@main
enum NRWorkspaceNavTests {
    nonisolated(unsafe) static var passed = 0

    static func check(_ good: Bool, _ label: String) {
        guard good else { FileHandle.standardError.write(Data(("FAIL " + label + "\n").utf8)); exit(1) }
        passed += 1
        print("PASS " + label)
    }

    static func main() {
        items()
        actions()
        selection()
        breakpoints()
        sidebarWidths()
        persistence()
        edgeSwipe()
        print("NRWorkspaceNav: \(passed) checks passed")
    }

    // MARK: The four established workspaces, no invented destinations

    static func items() {
        let all = NRWorkspaceNav.items
        check(all == [.stella, .multi, .cyberdeck, .quickhack], "exactly four workspaces, Stella first")
        check(all.map(\.title) == ["Stella", "Multi-Terminal", "Cyberdeck", "Quickhacks"], "workspace titles")
        check(Set(all.map(\.symbol)).count == 4 && !all.contains { $0.symbol.isEmpty }, "each workspace has its own symbol")
        // Accessibility ids stay what the UI tests already use.
        check(NRWorkspace.multi.tabID == "nav.tab.Multi-Terminal", "Multi-Terminal tab id unchanged")
        check(NRWorkspace.cyberdeck.tabID == "nav.tab.Cyberdeck", "Cyberdeck tab id unchanged")
        check(NRWorkspace.quickhack.tabID == "nav.tab.Quickhacks", "Quickhacks tab id unchanged")
        check(NRWorkspace.stella.drawerID == "drawer.Stella", "Stella drawer id unchanged")
        check(NRWorkspace.quickhack.drawerID == "drawer.Quickhacks", "Quickhacks drawer id unchanged")
        check(NRWorkspace.multi.drawerID == "drawer.Multi-Terminal" && NRWorkspace.cyberdeck.drawerID == "drawer.Cyberdeck",
              "the compact sidebar lists Multi-Terminal and Cyberdeck too")
        // Screen modes and workspaces correspond one to one; Quickhacks is not a screen mode.
        check(NRWorkspace.stella.mode == .stella && NRWorkspace.multi.mode == .multi && NRWorkspace.cyberdeck.mode == .map,
              "workspace -> screen mode")
        check(NRWorkspace.quickhack.mode == nil, "Quickhacks is not a screen mode")
        check(NRMode.allCases.allSatisfy { NRWorkspace(mode: $0).mode == $0 }, "screen mode -> workspace round trip")
        check(NRMode.allCases.map(\.title) == ["Stella", "Multi-Terminal", "Cyberdeck"], "screen mode titles unchanged")
    }

    // MARK: Selection -> action (Quickhacks gating preserved)

    static func actions() {
        for enabled in [false, true] {
            check(NRWorkspaceNav.action(for: .stella, quickhackEnabled: enabled) == .select(.stella, closesQuickhack: false),
                  "Stella never closes running Quickhack tools (enabled=\(enabled))")
            check(NRWorkspaceNav.action(for: .multi, quickhackEnabled: enabled) == .select(.multi, closesQuickhack: true),
                  "Multi-Terminal replaces Quickhacks in the workspace (enabled=\(enabled))")
            check(NRWorkspaceNav.action(for: .cyberdeck, quickhackEnabled: enabled) == .select(.map, closesQuickhack: true),
                  "Cyberdeck replaces Quickhacks in the workspace (enabled=\(enabled))")
        }
        check(NRWorkspaceNav.action(for: .quickhack, quickhackEnabled: true) == .openQuickhack, "Quickhacks open when on")
        check(NRWorkspaceNav.action(for: .quickhack, quickhackEnabled: false) == .quickhackOff,
              "Quickhacks off: the item explains and never opens them")
    }

    // MARK: Which workspace is on screen

    static func selection() {
        // Two columns: Stella is always beside the workspace; the workspace is the last one used.
        check(NRWorkspaceNav.workspaceMode(mode: .stella, saved: "multi", twoColumn: true) == .multi, "unfolded Stella: Multi-Terminal beside her")
        check(NRWorkspaceNav.workspaceMode(mode: .stella, saved: "map", twoColumn: true) == .map, "unfolded Stella: last Cyberdeck beside her")
        check(NRWorkspaceNav.workspaceMode(mode: .stella, saved: "bogus", twoColumn: true) == .multi, "unknown saved workspace: Multi-Terminal")
        check(NRWorkspaceNav.workspaceMode(mode: .stella, saved: "map", twoColumn: false) == .stella, "folded Stella stays Stella")
        check(NRWorkspaceNav.workspaceMode(mode: .map, saved: "multi", twoColumn: false) == .map, "a chosen workspace stays chosen")

        func sel(_ m: NRMode, _ saved: String, quick: Bool = false, two: Bool, page: Int) -> NRWorkspace {
            NRWorkspaceNav.selected(mode: m, saved: saved, showQuickhack: quick, twoColumn: two, phonePage: page)
        }
        check(sel(.stella, "map", two: true, page: 0) == .cyberdeck, "unfolded: the sidebar marks the workspace beside Stella")
        check(sel(.multi, "multi", two: true, page: 1) == .multi, "unfolded: Multi-Terminal selected")
        check(sel(.multi, "multi", quick: true, two: true, page: 1) == .quickhack, "unfolded: Quickhacks open in the workspace")
        check(sel(.stella, "map", two: false, page: 0) == .stella, "folded: Stella dominant")
        check(sel(.multi, "multi", two: false, page: 0) == .stella, "folded: Stella page shown over a workspace")
        check(sel(.map, "map", two: false, page: 1) == .cyberdeck, "folded: Cyberdeck page")
        check(sel(.map, "map", quick: true, two: false, page: 1) == .quickhack, "folded: Quickhacks cover")

        check(NRWorkspaceNav.onScreen(mode: .stella, saved: "map", showQuickhack: false, twoColumn: true, phonePage: 0)
              == [.stella, .cyberdeck], "unfolded: Stella stays visible beside the workspace")
        check(NRWorkspaceNav.onScreen(mode: .multi, saved: "multi", showQuickhack: false, twoColumn: false, phonePage: 1)
              == [.multi], "folded: one workspace at a time")

        // A workspace chosen folded is the one shown unfolded, and back (the state lives above
        // the layout switch; only the presentation differs).
        for m in [NRMode.multi, .map] {
            for quick in [false, true] {
                check(sel(m, "multi", quick: quick, two: true, page: 1) == sel(m, "multi", quick: quick, two: false, page: 1),
                      "fold/unfold shows the same workspace: \(m) quickhacks=\(quick)")
            }
        }
    }

    // MARK: Sidebar width inside the breakpoints

    static func breakpoints() {
        let rail = NRWorkspaceNav.railWidth
        check(rail >= 44 + 8, "rail keeps a 44 pt touch target")
        let two = NRAdaptiveLayout.twoColumnMinWidth()
        let wide = NRAdaptiveLayout.expandedMinWidth()
        let enter = NRAdaptiveLayout.enterMargin, exit = NRAdaptiveLayout.exitMargin
        func mode(_ w: CGFloat, _ h: CGFloat = 900, prev: NRLayoutMode? = nil, scale: CGFloat = 1,
                  override: NRLayoutOverride = .auto) -> NRLayoutMode {
            NRWorkspaceNav.layoutMode(width: w, height: h, textScale: scale, previous: prev, override: override)
        }
        // The old two-column entry width no longer fits once the rail takes its share.
        check(mode(two + enter) == .compact, "two-column entry counts the rail")
        check(mode(two + enter + rail) == .medium, "two columns once Stella, workspace and rail fit")
        check(mode(two + enter + rail - 1) == .compact, "one point short stays compact")
        check(mode(two - exit + rail, prev: .medium) == .medium, "hysteresis keeps two columns at the exit edge")
        check(mode(two - exit + rail - 1, prev: .medium) == .compact, "below the exit edge: compact")
        check(mode(wide + enter + rail, 900) == .expanded, "expanded workstation counts the rail")
        check(mode(wide + enter + rail - 1, 900) == .medium, "expanded one point short: medium")
        check(mode(two + rail - 1, override: .medium) == .compact && mode(two + rail, override: .medium) == .medium,
              "manual medium needs room for the rail")
        check(mode(two + rail, override: .expanded) == .expanded, "manual expanded needs room for the rail")
        check(mode(5000, override: .compact) == .compact, "manual compact")
        let s: CGFloat = 1.25
        let twoScaled = NRAdaptiveLayout.twoColumnMinWidth(textScale: s)
        check(mode(twoScaled + enter + rail - 1, scale: s) == .compact && mode(twoScaled + enter + rail, scale: s) == .medium,
              "larger text: the breakpoint grows and still counts the rail")
    }

    static func sidebarWidths() {
        let rail = NRWorkspaceNav.railWidth
        let full = NRWorkspaceNav.sidebarExpandedWidth
        check(full > rail, "the open sidebar is wider than the rail")
        func width(_ total: CGFloat, _ m: NRLayoutMode, open: Bool = true, scale: CGFloat = 1) -> CGFloat {
            NRWorkspaceNav.sidebarWidth(total: total, mode: m, textScale: scale, expandedPreferred: open)
        }
        check(width(2000, .compact) == 0, "folded: no permanent sidebar (expandable drawer instead)")
        check(width(1100, .medium) == full, "room to spare: labelled sidebar")
        check(width(1100, .medium, open: false) == rail, "owner collapsed it: rail")
        check(width(800, .medium) == rail, "not enough room for labels: the sidebar collapses to the rail")
        check(width(1100, .expanded) == full, "expanded with room: labelled sidebar")
        check(width(1000, .expanded) == rail, "expanded workstation keeps its minimum: rail")
        // The sidebar never pushes either column under its minimum; only the rail is reserved
        // by the breakpoint, so opening the sidebar never changes the layout.
        var bad: [String] = []
        for total in stride(from: CGFloat(600), through: 1600, by: 7) {
            for prev in [NRLayoutMode?.none, .medium, .expanded] {
                let m = NRWorkspaceNav.layoutMode(width: total, height: 900, textScale: 1, previous: prev, override: .auto)
                for open in [false, true] {
                    let side = width(total, m, open: open)
                    let content = total - side
                    if m == .compact { if side != 0 { bad.append("compact sidebar \(total)") }; continue }
                    if side != rail && side != full { bad.append("sidebar width \(total)") }
                    if content < NRAdaptiveLayout.twoColumnMinWidth() - NRAdaptiveLayout.exitMargin { bad.append("columns \(total)") }
                    let need = m == .expanded ? NRAdaptiveLayout.expandedMinWidth() : NRAdaptiveLayout.twoColumnMinWidth()
                    if side == full && content < need { bad.append("open sidebar squeezes columns \(total)") }
                    if !open && side != rail { bad.append("collapsed is the rail \(total)") }
                }
            }
        }
        check(bad.isEmpty, "600-1600 pt sweep: rail or open sidebar, columns keep their minimum " + bad.prefix(3).joined(separator: ", "))
        check(width(1400, .medium, scale: 1.4) == full * 1.4, "the labelled sidebar grows with the text")
        check(NRWorkspaceNav.contentWidth(total: 1000, sidebar: rail) == 1000 - rail, "content is what the sidebar leaves")
        check(NRWorkspaceNav.contentWidth(total: 10, sidebar: 64) == 0, "content width never negative")
    }

    // MARK: Saved sidebar state

    static func persistence() {
        let suite = "nr.sidebar.tests." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { check(false, "test defaults"); return }
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NRSidebarStore(defaults: defaults)
        check(store.expanded() == true, "first launch: labelled sidebar")
        store.save(expanded: false)
        check(NRSidebarStore(defaults: defaults).expanded() == false, "collapsed rail survives a relaunch")
        store.save(expanded: true)
        check(NRSidebarStore(defaults: defaults).expanded() == true, "open sidebar survives a relaunch")
        defaults.set("garbage", forKey: NRSidebarStore.expandedKey)
        check(NRSidebarStore(defaults: defaults).expanded() == true, "unreadable value: default")
        check(NRSidebarStore.expandedKey.hasPrefix("nr.duo."), "kept with the other Duo layout preferences")
    }

    // MARK: One-handed compact: swipe from the leading edge opens the sidebar

    static func edgeSwipe() {
        check(NRWorkspaceNav.edgeSwipeOpensSidebar(startX: 8, dx: 90, dy: 10, twoColumn: false), "edge swipe opens the compact sidebar")
        check(!NRWorkspaceNav.edgeSwipeOpensSidebar(startX: 80, dx: 90, dy: 10, twoColumn: false), "a swipe away from the edge does not")
        check(!NRWorkspaceNav.edgeSwipeOpensSidebar(startX: 8, dx: 30, dy: 0, twoColumn: false), "a short drag does not")
        check(!NRWorkspaceNav.edgeSwipeOpensSidebar(startX: 8, dx: 90, dy: 80, twoColumn: false), "a vertical scroll does not")
        check(!NRWorkspaceNav.edgeSwipeOpensSidebar(startX: 8, dx: -90, dy: 0, twoColumn: false), "a leftward swipe does not")
        check(!NRWorkspaceNav.edgeSwipeOpensSidebar(startX: 8, dx: 90, dy: 0, twoColumn: true), "unfolded: the sidebar is already there")
    }
}
