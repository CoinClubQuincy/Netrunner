import CoreGraphics
import XCTest
@testable import PhoneClawCore

/// Foldable ("Duo") layout rules: the layout follows the window size, not the device idiom, and
/// the arrangement the owner made survives any number of fold/unfold or rotation cycles.
final class NRAdaptiveLayoutTests: XCTestCase {
    // MARK: Mode

    func testModeFollowsWidthNotDevice() {
        // Folded / phone portrait (iPhone 17 Pro Max 440 pt) is compact.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 440, previous: nil), .compact)
        // Phone landscape after safe areas (~832 pt), unfolded, iPad: expanded.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 832, previous: nil), .expanded)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 744, previous: nil), .expanded)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 1133, previous: .compact), .expanded)
    }

    func testHysteresisStopsFlappingAtTheEdge() {
        // Inside the band the previous layout holds.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 680, previous: .expanded), .expanded)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 680, previous: .compact), .compact)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 680, previous: nil), .compact)
        // A live resize that wobbles inside the band produces no switches.
        var mode = NRLayoutMode.expanded
        var switches = 0
        for w in Array(stride(from: 700.0, through: 662.0, by: -2)) + Array(stride(from: 662.0, through: 698.0, by: 2)) {
            let next = NRAdaptiveLayout.mode(width: CGFloat(w), previous: mode)
            if next != mode { switches += 1 }
            mode = next
        }
        XCTAssertEqual(switches, 0)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 659, previous: .expanded), .compact)
    }

    func testManualOverride() {
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 1200, previous: .expanded, override: .compact), .compact)
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 640, previous: .compact, override: .expanded), .expanded)
        // Forced expanded still needs room for both columns.
        XCTAssertEqual(NRAdaptiveLayout.mode(width: 420, previous: .compact, override: .expanded), .compact)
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
        let postures: [(CGFloat, CGFloat)] = [(440, 900), (900, 640), (402, 874), (956, 440), (440, 956), (744, 1133)]
        for cycle in 0..<25 {
            let (w, h) = postures[cycle % postures.count]
            let next = NRAdaptiveLayout.mode(width: w, previous: mode)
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
