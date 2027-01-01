import CoreGraphics
import XCTest
@testable import PhoneClawCore

/// Foldable ("Duo") layout rules: the layout follows the window size, not the device idiom, and
/// the arrangement the owner made survives any number of fold/unfold or rotation cycles.
final class NRAdaptiveLayoutTests: XCTestCase {
    // MARK: Mode

    func testModeFollowsAvailableSizeNotDevice() {
        // Folded / phone portrait (iPhone 17 Pro Max 440 pt) is compact.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 440, height: 874, previous: nil), .compact)
        // Phone landscape inside the safe areas (~832 x 419): side by side, but too short for the
        // full workstation -> medium.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 832, height: 419, previous: nil), .medium)
        // iPad mini portrait (744 x 1113): both columns fit at their minimum -> medium.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 744, height: 1113, previous: nil), .medium)
        // Unfolded / iPad landscape: the full workstation.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 904, height: 640, previous: nil), .expanded)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 1133, height: 724, previous: .compact), .expanded)
        XCTAssertTrue(NRLayoutMode.medium.twoColumn)
        XCTAssertFalse(NRLayoutMode.compact.twoColumn)
    }

    func testLargerTextNeedsMoreRoom() {
        // Default text: 744 pt is two columns. Accessibility text (x1.35): both minimums no longer
        // fit, so the same window stays compact instead of squeezing the panels.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 744, height: 1000, previous: nil), .medium)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 744, height: 1000, textScale: 1.35, previous: nil), .compact)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 904, height: 640, textScale: 1.2, previous: nil), .medium)
        // Stella's minimum grows with the text.
        XCTAssertEqual(NRAdaptiveLayout.stellaWidth(total: 1100, fraction: 0.1, textScale: 1.2), 408, accuracy: 0.5)
    }

    func testHysteresisStopsFlappingAtTheEdge() {
        // Inside the band the previous layout holds.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 680, previous: .medium), .medium)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 680, previous: .compact), .compact)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 680, previous: nil), .compact)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 870, height: 700, previous: .expanded), .expanded)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 870, height: 700, previous: .medium), .medium)
        // A live resize that wobbles inside a band produces no switches.
        for (start, range) in [(NRLayoutMode.medium, Array(stride(from: 700.0, through: 662.0, by: -2))),
                               (NRLayoutMode.expanded, Array(stride(from: 880.0, through: 842.0, by: -2)))] {
            var mode = start
            var switches = 0
            for w in range + range.reversed() {
                let next = NRAdaptiveLayout.mode(width: CGFloat(w), height: 700, previous: mode)
                if next != mode { switches += 1 }
                mode = next
            }
            XCTAssertEqual(switches, 0, "band at \(range[0])")
        }
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 659, previous: .medium), .compact)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 839, height: 700, previous: .expanded), .medium)
    }

    func testManualOverride() {
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 1200, height: 800, previous: .expanded, override: .compact), .compact)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 690, previous: .compact, override: .expanded), .expanded)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 1200, height: 800, previous: .expanded, override: .medium), .medium)
        // A forced two-column layout still needs room for both columns.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 420, previous: .compact, override: .expanded), .compact)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 420, previous: .compact, override: .medium), .compact)
    }

    // MARK: Stella column

    func testStellaWidthIsClampedSoBothColumnsStayUsable() {
        let total: CGFloat = 900
        let w = NRAdaptiveLayout.stellaWidth(total: total, fraction: 0.38)
        XCTAssertEqual(w, 342, accuracy: 0.5)
        // Dragged too far either way: both columns keep their minimum.
        XCTAssertEqual(NRAdaptiveLayout.stellaWidth(total: total, fraction: 0.05), NRAdaptiveLayout.stellaMinWidth)
        let wide = NRAdaptiveLayout.stellaWidth(total: total, fraction: 0.95)
        XCTAssertLessThanOrEqual(wide, NRAdaptiveLayout.stellaMaxWidth)
        XCTAssertGreaterThanOrEqual(total - wide - 1, NRAdaptiveLayout.workspaceMinWidth)
        XCTAssertEqual(NRAdaptiveLayout.stellaWidth(total: total, fraction: .nan), w, accuracy: 0.5)
        // Round trip: a stored fraction reproduces the dragged width.
        let f = NRAdaptiveLayout.stellaFraction(total: total, width: 400)
        XCTAssertEqual(NRAdaptiveLayout.stellaWidth(total: total, fraction: f), 400, accuracy: 0.01)
    }

    // MARK: Board

    func testBoardColumnsUseTheExpandedWidth() {
        // Compact-sized area: one phone column.
        XCTAssertEqual(NRAdaptiveLayout.boardColumnWidth(available: 240, count: 3), 260)
        // 560 pt workspace, 3 plans: two columns share the width.
        XCTAssertEqual(NRAdaptiveLayout.boardColumnWidth(available: 560, count: 3), 274, accuracy: 0.5)
        // One plan in a wide area is capped, not stretched.
        XCTAssertEqual(NRAdaptiveLayout.boardColumnWidth(available: 1000, count: 1), NRAdaptiveLayout.boardColumnMaxWidth)
    }

    // MARK: Terminal arrangement

    func testCountIsClampedAndHeightsStartEqual() {
        var a = NRTerminalArrangement(count: 9)
        XCTAssertEqual(a.count, 4)
        a.setCount(1)
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(a.fractions, [0.5, 0.5])
    }

    func testVisibleCountFollowsHeight() {
        let a = NRTerminalArrangement(count: 4)
        XCTAssertEqual(a.visibleCount(height: 900), 4)
        XCTAssertEqual(a.visibleCount(height: 371), 2)   // phone landscape workspace
        XCTAssertEqual(a.visibleCount(height: 60), 1)
    }

    func testDividerDragResizesOnlyItsNeighboursAndRespectsMinimum() {
        var a = NRTerminalArrangement(count: 3)
        let start = a.fractions
        let height: CGFloat = 624   // 600 free after two 12 pt dividers
        a.resize(divider: 0, delta: 50, from: start, visible: 3, height: height)
        let h = a.heights(visible: 3, height: height)
        XCTAssertEqual(h[0], 250, accuracy: 0.5)
        XCTAssertEqual(h[1], 150, accuracy: 0.5)
        XCTAssertEqual(h[2], 200, accuracy: 0.5)   // not a neighbour: unchanged
        XCTAssertEqual(a.fractions.reduce(0, +), 1, accuracy: 1e-9)
        // Dragging far past the edge stops at the minimum height.
        a.resize(divider: 1, delta: -10_000, from: a.fractions, visible: 3, height: height)
        let h2 = a.heights(visible: 3, height: height)
        XCTAssertEqual(h2[1], NRTerminalArrangement.minRowHeight, accuracy: 0.5)
        XCTAssertEqual(h2[2], 600 - 250 - NRTerminalArrangement.minRowHeight, accuracy: 0.5)
        XCTAssertEqual(h2[0], 250, accuracy: 0.5)
        // From the original start, a drag that would squeeze the lower neighbour is clamped.
        var b = NRTerminalArrangement(count: 3)
        b.resize(divider: 0, delta: 100, from: start, visible: 3, height: height)
        XCTAssertEqual(b.heights(visible: 3, height: height)[1], NRTerminalArrangement.minRowHeight, accuracy: 0.5)
    }

    func testResizeWithHiddenTerminalsKeepsTheirShare() {
        var a = NRTerminalArrangement(count: 4)
        a.resize(divider: 0, delta: 40, from: a.fractions, visible: 2, height: 300)
        XCTAssertEqual(a.fractions[2], 0.25, accuracy: 1e-9)
        XCTAssertEqual(a.fractions[3], 0.25, accuracy: 1e-9)
        XCTAssertEqual(a.fractions.reduce(0, +), 1, accuracy: 1e-9)
    }

    func testPinsResolveIndependentlyPerSlot() {
        let auto = ["agent-1", "session-2", "plan-3"]
        let pool = auto + ["plan-4", "device"]
        // No pins: exactly the automatic order (compact behaviour unchanged).
        XCTAssertEqual(NRTerminalArrangement.resolveSlots(count: 3, automatic: auto, pool: pool, pins: []),
                       ["agent-1", "session-2", "plan-3"])
        // Slot 2 pinned to plan-4: the other slots keep following the automatic order.
        var a = NRTerminalArrangement(count: 3)
        a.setPin("plan-4", slot: 1)
        XCTAssertEqual(NRTerminalArrangement.resolveSlots(count: 3, automatic: auto, pool: pool, pins: a.pins),
                       ["agent-1", "plan-4", "session-2"])
        // Pinning the same session elsewhere moves it (never shown twice).
        a.setPin("plan-4", slot: 0)
        XCTAssertEqual(a.pin(slot: 1), nil)
        XCTAssertEqual(NRTerminalArrangement.resolveSlots(count: 3, automatic: auto, pool: pool, pins: a.pins),
                       ["plan-4", "agent-1", "session-2"])
        // A pin whose session is gone falls back to the automatic order.
        XCTAssertEqual(NRTerminalArrangement.resolveSlots(count: 2, automatic: auto, pool: auto, pins: a.pins),
                       ["agent-1", "session-2"])
        // Unpinning.
        a.setPin(nil, slot: 0)
        XCTAssertTrue(a.pins.isEmpty)
    }

    /// The core continuity property: folding/unfolding (mode switches and size changes) is pure
    /// geometry. The arrangement the owner made is identical after any number of cycles.
    func testArrangementSurvivesRepeatedFoldUnfold() throws {
        var a = NRTerminalArrangement(count: 4)
        a.resize(divider: 1, delta: 60, from: a.fractions, visible: 4, height: 700)
        a.setPin("agent-7", slot: 2)
        let saved = try JSONEncoder().encode(a)
        let before = a
        var mode = NRLayoutMode.compact
        var switches = 0
        let postures: [(CGFloat, CGFloat)] = [(440, 900), (904, 640), (402, 874), (832, 419), (440, 956), (1133, 724)]
        for cycle in 0..<25 {
            let (w, h) = postures[cycle % postures.count]
            let next = NRAdaptiveLayout.mode(width: w, height: h, previous: mode)
            if next != mode { switches += 1 }
            mode = next
            // Layout queries are reads; none of them mutates the arrangement.
            _ = a.visibleCount(height: h)
            _ = a.heights(visible: a.visibleCount(height: h), height: h)
        }
        XCTAssertGreaterThan(switches, 10)
        XCTAssertEqual(a, before)
        XCTAssertEqual(try JSONDecoder().decode(NRTerminalArrangement.self, from: saved), before)
    }
}

/// Terminal output is rendered from a bounded window of the newest turns.
final class NRTerminalBufferTests: XCTestCase {
    func testShortSessionsShowEverything() {
        XCTAssertEqual(NRTerminalBuffer.window(lengths: []), .init(first: 0, cut: 0))
        XCTAssertEqual(NRTerminalBuffer.window(lengths: [10, 20, 30]), .init(first: 0, cut: 0))
    }

    func testTurnCountIsBounded() {
        let w = NRTerminalBuffer.window(lengths: Array(repeating: 5, count: 1000), maxTurns: 200)
        XCTAssertEqual(w.first, 800)
        XCTAssertEqual(w.hiddenTurns, 800)
        XCTAssertEqual(w.cut, 0)
    }

    func testCharacterBudgetCutsTheOldestShownTurn() {
        // Budget 100: newest 40 + 50 fit, the turn before keeps only its last 10 characters.
        let w = NRTerminalBuffer.window(lengths: [500, 300, 50, 40], maxTurns: 10, maxCharacters: 100)
        XCTAssertEqual(w, .init(first: 1, cut: 290))
        // One huge streaming turn shows its newest characters only.
        XCTAssertEqual(NRTerminalBuffer.window(lengths: [1_000_000], maxCharacters: 24_000),
                       .init(first: 0, cut: 976_000))
    }
}
