import CoreGraphics
import Foundation

/// Navigation model (R-DUO-2, corrected by founder ruling R-DUO-3, 2026-12-08): the four
/// workspaces, what each selection does, which item is on screen, phone navigation vs. the
/// navigation rail, and the content breakpoints after the rail. Compiled with
/// UI/NRAdaptiveLayout.swift and UI/NRWorkspaceNav.swift.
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
        railRule()
        railChrome()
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

    // MARK: Content breakpoints unchanged from 3c50eff (R-DUO-3 applies them after the rail)

    static func breakpoints() {
        check(NRWorkspaceNav.navRailWidth >= 44 + 8, "rail keeps a 44 pt touch target")
        // The layout mode is decided from the full width exactly as before (NRAdaptiveLayout).
        var same = true
        for w in stride(from: CGFloat(300), through: 1600, by: 1) {
            for h: CGFloat in [400, 900] {
                for prev in [NRLayoutMode?.none, .compact, .medium, .expanded] {
                    for o in NRLayoutOverride.allCases {
                        for sc: CGFloat in [1, 1.25] {
                            if NRWorkspaceNav.layoutMode(width: w, height: h, textScale: sc, previous: prev, override: o)
                                != NRAdaptiveLayout.mode(width: w, height: h, textScale: sc, previous: prev, override: o) { same = false }
                        }
                    }
                }
            }
        }
        check(same, "layout mode identical to 3c50eff's rules at every width, height, override and text size")
        func mode(_ w: CGFloat) -> NRLayoutMode { NRWorkspaceNav.layoutMode(width: w, height: 900, previous: nil) }
        check(mode(699) == .compact && mode(700) == .medium, "two columns from 700 pt (unchanged)")
        check(mode(879) == .medium && mode(880) == .expanded, "expanded from 880 pt (unchanged)")
        check(NRWorkspaceNav.layoutMode(width: 660, height: 900, previous: .medium) == .medium
              && NRWorkspaceNav.layoutMode(width: 659, height: 900, previous: .medium) == .compact, "exit at 660 pt (unchanged)")
    }

    // MARK: R-DUO-3: phone navigation below 480 pt of usable width, the navigation rail from 480 pt

    static func railRule() {
        check(NRWorkspaceNav.railMinUsableWidth == 480, "one named threshold: rail from 480 pt of usable width")
        check(NRWorkspaceNav.navRailWidth == 80, "the rail is 80 pt wide")
        func nav(_ window: CGFloat, l: CGFloat = 0, r: CGFloat = 0, h: CGFloat = 900, scale: CGFloat = 1,
                 prev: NRLayoutMode? = nil, o: NRLayoutOverride = .auto) -> NRNavLayout {
            NRWorkspaceNav.resolve(window: window, height: h, leadingInset: l, trailingInset: r,
                                   textScale: scale, previous: prev, override: o)
        }
        // Usable width: the window minus the leading and trailing safe-area insets.
        check(NRWorkspaceNav.usableWidth(window: 540, leadingInset: 30, trailingInset: 30) == 480,
              "usable width subtracts both side insets")
        check(NRWorkspaceNav.usableWidth(window: 20, leadingInset: 30, trailingInset: 30) == 0, "usable width never negative")
        // The 479/480 boundary, with and without insets.
        check(nav(479).chrome == .phone, "479 pt usable: phone navigation")
        check(nav(480).chrome == .rail, "480 pt usable: rail")
        check(nav(539, l: 30, r: 30).chrome == .phone, "539 pt window, 30 + 30 pt insets (479 usable): phone navigation")
        check(nav(540, l: 30, r: 30).chrome == .rail, "540 pt window, 30 + 30 pt insets (480 usable): rail")
        check(nav(520, l: 41).chrome == .phone && nav(520, r: 41).chrome == .phone, "either side inset alone counts")
        check(nav(540, l: 30, r: 30).usable == 480, "the resolved usable width")
        for w: CGFloat in [390, 440] {
            check(nav(w).chrome == .phone, "\(Int(w)) pt (iPhone slab portrait): phone navigation")
        }
        for w: CGFloat in [480, 600, 700, 900] {
            check(nav(w).chrome == .rail, "\(Int(w)) pt: rail")
        }
        // Independent of Dynamic Type, the manual layout override and the previous layout.
        var stable = true
        for w in stride(from: CGFloat(300), through: 1400, by: 1) {
            let want: NRNavChrome = w >= 480 ? .rail : .phone
            for sc: CGFloat in [1, 1.25, 1.6] {
                for o in NRLayoutOverride.allCases {
                    for prev in [NRLayoutMode?.none, .compact, .medium, .expanded] {
                        if nav(w, scale: sc, prev: prev, o: o).chrome != want { stable = false }
                    }
                }
            }
        }
        check(stable, "300-1400 pt: the navigation depends on usable width only (text size, override, history ignored)")

        // Content arrangement: the 3c50eff breakpoints, on the width left after the rail.
        check(nav(440).contentWidth == 440 && nav(440).mode == .compact, "phone: the full width, one column")
        check(nav(480).contentWidth == 400 && nav(480).mode == .compact, "480 pt: rail + 400 pt content, one column")
        check(nav(700).contentWidth == 620 && nav(700).mode == .compact, "700 pt: rail + 620 pt content, one column")
        check(nav(900).contentWidth == 820 && nav(900).mode == .medium, "900 pt: rail + Stella beside the workspace")
        check(nav(779).mode == .compact && nav(780).mode == .medium, "two columns from 780 pt (700 pt + rail)")
        check(nav(959).mode == .medium && nav(960).mode == .expanded, "expanded from 960 pt (880 pt + rail)")
        check(nav(820, prev: .medium).mode == .medium && nav(739, prev: .medium).mode == .compact
              && nav(740, prev: .medium).mode == .medium, "exit at 740 pt (660 pt + rail)")
        var same = true
        for w in stride(from: CGFloat(300), through: 1600, by: 1) {
            for h: CGFloat in [400, 900] {
                for prev in [NRLayoutMode?.none, .compact, .medium, .expanded] {
                    for o in NRLayoutOverride.allCases {
                        for sc: CGFloat in [1, 1.25] {
                            let n = nav(w, h: h, scale: sc, prev: prev, o: o)
                            let content = w - (n.chrome == .rail ? 80 : 0)
                            if n.contentWidth != content
                                || n.mode != NRAdaptiveLayout.mode(width: content, height: h, textScale: sc, previous: prev, override: o) {
                                same = false
                            }
                        }
                    }
                }
            }
        }
        check(same, "content layout = 3c50eff rules on the width after the rail, at every width, height, override and text size")
    }

    static func railChrome() {
        check(NRWorkspaceNav.railItems == [.stella, .multi, .cyberdeck, .quickhack], "rail: exactly the four workspaces")
        check(NRWorkspaceNav.railItems.map(\.symbol) == NRWorkspaceNav.items.map(\.symbol), "rail: the same icons")
        check(NRWorkspaceNav.railItems.map(\.tabID) == ["nav.tab.Stella", "nav.tab.Multi-Terminal", "nav.tab.Cyberdeck", "nav.tab.Quickhacks"],
              "rail item ids (the UI tests' nav.tab ids)")
        check(NRWorkspaceNav.railItemTarget == 48, "rail items: 48 x 48 pt targets")
        check(NRWorkspaceNav.railItemTarget <= NRWorkspaceNav.navRailWidth, "the target fits the rail")
        check(NRWorkspaceNav.railLabelMinScale > 0 && NRWorkspaceNav.railLabelMinScale < 1, "single-line labels shrink to fit")
        // No drawer, no expandable labelled sidebar, no bottom bar, no top tabs beside the rail.
        check(!NRNavChrome.rail.hasDrawer, "wide: no hamburger / drawer")
        check(!NRNavChrome.rail.hasBottomBar, "wide: no bottom bar")
        for m in [NRLayoutMode.compact, .medium, .expanded] {
            check(!NRWorkspaceNav.showsTopTabs(chrome: .rail, mode: m), "wide: no top tabs (\(m))")
        }
        check(NRNavChrome.rail.reservedWidth == 80 && NRNavChrome.phone.reservedWidth == 0, "only the rail reserves width")
        // Phone: the navigation at 3c50eff (drawer from the header button; no bottom bar; the
        // top workspace tabs only when the owner forces two columns with the layout override).
        check(NRNavChrome.phone.hasDrawer, "phone: the 3c50eff drawer")
        check(!NRNavChrome.phone.hasBottomBar, "phone: no bottom bar (3c50eff had none)")
        check(!NRWorkspaceNav.showsTopTabs(chrome: .phone, mode: .compact), "phone, one column: no top tabs")
        check(NRWorkspaceNav.showsTopTabs(chrome: .phone, mode: .medium), "phone, forced two columns: the 3c50eff top tabs")
        check(!NRNavChrome.phone.hasEdgeSwipe && !NRNavChrome.rail.hasEdgeSwipe, "the R-DUO-2 edge-swipe drawer is gone")
        // The selected rail item: the workspace beside Stella with two columns, else the page shown.
        check(NRWorkspaceNav.selected(mode: .stella, saved: "map", showQuickhack: false, twoColumn: false, phonePage: 0) == .stella,
              "rail over one column: Stella page selected")
        // Diagnostics read-out.
        check(NRNavChrome.phone.diagnosticName == "phone" && NRNavChrome.rail.diagnosticName == "rail", "diagnostic names")
        let n = NRWorkspaceNav.resolve(window: 840, height: 600, leadingInset: 20, trailingInset: 20, textScale: 1, previous: nil)
        check(NRWorkspaceNav.diagnosticsLine(n, window: CGSize(width: 840, height: 600), top: 24, leading: 20, bottom: 0, trailing: 20)
              == "window 840×600 · insets T24 L20 B0 R20 · usable 800 · nav: rail", "diagnostics line")
    }
}
