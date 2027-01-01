import CoreGraphics
import Foundation

// MARK: - Adaptive (foldable "Duo") layout model
//
// Pure layout decisions for NetRunner's compact, medium and expanded layouts. No SwiftUI or
// UIKit here: the core test package compiles this file on macOS (Tests/Sources/PhoneClawCore
// symlink), so every rule below has unit tests.
//
// Rules
// - The layout follows the usable size of the app's window (inside the safe areas), the text
//   size and the minimum usable size of each panel; never the device idiom (the foldable iPhone
//   reports itself as an iPhone in both postures) and never a single fixed breakpoint.
// - compact: one panel at a time (phone, folded): Stella first, workspace one swipe away.
// - medium: Stella and one workspace side by side at their minimum sizes (phone landscape,
//   small windows, iPad mini portrait); workspace sub-layouts stay single-column.
// - expanded: the full workstation (unfolded, iPad landscape): Board beside its map, the
//   Quickhack library beside the selected workflow.
// - A fold/unfold or rotation only changes geometry. Everything a user can lose (the
//   conversation, running work, selections, terminal arrangement) lives above the layout switch;
//   this model only holds geometry preferences, never operational state.

enum NRLayoutMode: String, Codable, Equatable, Sendable {
    case compact
    case medium
    case expanded

    /// Stella and the workspace side by side.
    var twoColumn: Bool { self != .compact }
}

/// The owner's manual choice (Duo doc: "retain manual view selection and accessible compact
/// fallback"). `auto` follows the window.
enum NRLayoutOverride: String, Codable, CaseIterable, Sendable {
    case auto
    case compact
    case medium
    case expanded
}

enum NRAdaptiveLayout {
    /// Stella's column beside the workspace: narrow enough to leave the workspace room, wide
    /// enough for the full composer (iPhone mini width). Scaled with the text size.
    static let stellaMinWidth: CGFloat = 340
    static let stellaMaxWidth: CGFloat = 520
    /// The workspace never gets narrower than this beside Stella (medium).
    static let workspaceMinWidth: CGFloat = 340
    /// The expanded workstation's workspace: room for two Board columns or library + detail.
    static let expandedWorkspaceMinWidth: CGFloat = 520
    /// The expanded workstation needs this much height (stacked terminals, Board + map).
    static let expandedMinHeight: CGFloat = 540
    static let dividerWidth: CGFloat = 1
    /// Hysteresis: a layout is entered this far above its minimum and left this far below it,
    /// so a live resize (window drag, slow unfold) never flaps between layouts at the edge.
    static let enterMargin: CGFloat = 19
    static let exitMargin: CGFloat = 21
    static let defaultStellaFraction: CGFloat = 0.38

    /// Text-size factor for minimum panel sizes (1 = default text; larger text needs wider panels).
    static func clampScale(_ s: CGFloat) -> CGFloat { s.isFinite ? min(max(s, 1), 1.6) : 1 }

    /// Width both columns need at their minimum (681 pt at default text size).
    static func twoColumnMinWidth(textScale: CGFloat = 1) -> CGFloat {
        let s = clampScale(textScale)
        return stellaMinWidth * s + dividerWidth + workspaceMinWidth * s
    }

    static func expandedMinWidth(textScale: CGFloat = 1) -> CGFloat {
        let s = clampScale(textScale)
        return stellaMinWidth * s + dividerWidth + expandedWorkspaceMinWidth * s
    }

    /// The layout for the usable window size (inside the safe areas). `previous` gives the
    /// hysteresis its memory; pass nil on first layout.
    static func mode(width: CGFloat, height: CGFloat = .infinity, textScale: CGFloat = 1,
                     previous: NRLayoutMode?, override: NRLayoutOverride = .auto) -> NRLayoutMode {
        let s = clampScale(textScale)
        let two = twoColumnMinWidth(textScale: s)
        switch override {
        case .compact:
            return .compact
        case .medium:
            return width >= two ? .medium : .compact
        case .expanded:
            return width >= two ? .expanded : .compact
        case .auto:
            break
        }
        let prev = previous ?? .compact
        let isTwo = prev == .compact ? width >= two + enterMargin : width >= two - exitMargin
        guard isTwo else { return .compact }
        let wide = expandedMinWidth(textScale: s)
        let tall = expandedMinHeight * s
        let isExpanded = prev == .expanded
            ? width >= wide - exitMargin && height >= tall - 2 * exitMargin
            : width >= wide + enterMargin && height >= tall
        return isExpanded ? .expanded : .medium
    }

    /// Stella's column width for a total width, from the owner's divider position (fraction of
    /// the width). Clamped so neither column drops below its minimum.
    static func stellaWidth(total: CGFloat, fraction: CGFloat, textScale: CGFloat = 1) -> CGFloat {
        let s = clampScale(textScale)
        let f = fraction.isFinite ? fraction : defaultStellaFraction
        let minW = stellaMinWidth * s
        let upper = min(stellaMaxWidth * s, total - dividerWidth - workspaceMinWidth * s)
        guard upper > minW else { return max(0, min(minW, total - dividerWidth)) }
        return min(max(total * f, minW), upper)
    }

    /// The fraction to store after the owner drags the Stella divider to `width`.
    static func stellaFraction(total: CGFloat, width: CGFloat, textScale: CGFloat = 1) -> CGFloat {
        guard total > 0 else { return defaultStellaFraction }
        return stellaWidth(total: total, fraction: width / total, textScale: textScale) / total
    }

    // MARK: Cyberdeck Board

    static let boardColumnMinWidth: CGFloat = 260
    static let boardColumnMaxWidth: CGFloat = 420
    static let boardGap: CGFloat = 12

    /// Width of one Board column when `available` points are free for `count` project columns:
    /// as many columns as fit at the minimum width share the space (up to the maximum), the rest
    /// scroll. Compact keeps the phone's fixed 260 pt column.
    static func boardColumnWidth(available: CGFloat, count: Int) -> CGFloat {
        guard count > 0, available > boardColumnMinWidth else { return boardColumnMinWidth }
        let fit = max(1, Int((available + boardGap) / (boardColumnMinWidth + boardGap)))
        let shown = min(count, fit)
        let width = (available - boardGap * CGFloat(shown - 1)) / CGFloat(shown)
        return min(max(width, boardColumnMinWidth), boardColumnMaxWidth)
    }

    /// Board and Map side by side (master-detail) once the workspace is this wide.
    static let cyberdeckSplitMinWidth: CGFloat = 760

    // MARK: Quickhacks

    /// Tool list and tool detail side by side once the workspace is this wide.
    static let quickhackSplitMinWidth: CGFloat = 620
}

// MARK: - Multi-Terminal arrangement (expanded: 2-4 vertically stacked terminals)

/// How the owner arranged Multi-Terminal: how many terminals, their heights, and which session
/// each slot is pinned to. Owned by the root, above the layout switch, and saved, so a fold,
/// unfold or rotation never resets it.
struct NRTerminalArrangement: Codable, Equatable, Sendable {
    static let countRange = 2...4
    static let minRowHeight: CGFloat = 132
    static let dividerHeight: CGFloat = 12

    private(set) var count: Int = 3
    /// One fraction per terminal; sums to 1. Empty or mismatched = equal heights.
    private(set) var fractions: [Double] = []
    /// Per-slot session pin (pane source id); nil = follow the automatic order.
    private(set) var pins: [String?] = []

    init(count: Int = 3) { setCount(count) }

    /// The stored heights, or equal heights when none are stored for this count.
    var currentFractions: [Double] { fractions.count == count ? fractions : Self.equal(count) }

    mutating func setCount(_ n: Int) {
        let clamped = min(max(n, Self.countRange.lowerBound), Self.countRange.upperBound)
        if clamped != count || fractions.count != clamped {
            count = clamped
            fractions = Self.equal(clamped)
        }
        if pins.count > count { pins = Array(pins.prefix(count)) }
    }

    /// Terminals that fit in `height` at the minimum row height (at least one).
    func visibleCount(height: CGFloat) -> Int {
        let fit = Int((height + Self.dividerHeight) / (Self.minRowHeight + Self.dividerHeight))
        return max(1, min(count, fit))
    }

    /// Fractions for the `visible` terminals actually shown (renormalised when fewer fit).
    func shownFractions(visible: Int) -> [Double] {
        guard visible > 0 else { return [] }
        let base = currentFractions
        let head = Array(base.prefix(visible))
        let sum = head.reduce(0, +)
        guard sum > 0 else { return Self.equal(visible) }
        return head.map { $0 / sum }
    }

    /// Row heights for `visible` terminals in `height` points (dividers excluded).
    func heights(visible: Int, height: CGFloat) -> [CGFloat] {
        let free = max(0, height - Self.dividerHeight * CGFloat(max(0, visible - 1)))
        return shownFractions(visible: visible).map { CGFloat($0) * free }
    }

    /// Moves the divider below terminal `index` by `delta` points, starting from `start`
    /// fractions (the drag's origin), keeping both neighbours at least `minRowHeight` tall.
    /// Other terminals keep their size.
    mutating func resize(divider index: Int, delta: CGFloat, from start: [Double], visible: Int, height: CGFloat) {
        guard visible >= 2, index >= 0, index < visible - 1, start.count >= visible else { return }
        let free = Double(max(1, height - Self.dividerHeight * CGFloat(visible - 1)))
        var shown = Array(start.prefix(visible))
        let sum = shown.reduce(0, +)
        guard sum > 0 else { return }
        shown = shown.map { $0 / sum }
        let pair = shown[index] + shown[index + 1]
        let minF = min(Double(Self.minRowHeight) / free, pair / 2)
        let moved = min(max(shown[index] + Double(delta) / free, minF), pair - minF)
        shown[index] = moved
        shown[index + 1] = pair - moved
        // Hidden terminals (not enough height) keep their stored share.
        var all = currentFractions
        let hiddenShare = all.dropFirst(visible).reduce(0, +)
        let shownShare = max(0, 1 - hiddenShare)
        for i in 0..<visible { all[i] = shown[i] * shownShare }
        fractions = all
    }

    mutating func resetHeights() { fractions = Self.equal(count) }

    func pin(slot: Int) -> String? { slot < pins.count ? pins[slot] : nil }

    mutating func setPin(_ id: String?, slot: Int) {
        guard slot >= 0, slot < Self.countRange.upperBound else { return }
        if pins.count <= slot { pins += Array(repeating: nil, count: slot + 1 - pins.count) }
        // A session shows in one slot only: pinning it here unpins it elsewhere.
        if let id { for i in pins.indices where pins[i] == id { pins[i] = nil } }
        pins[slot] = id
        while let last = pins.last, last == nil { pins.removeLast() }
    }

    /// Which source each slot shows. `automatic` is the unpinned order (exactly today's
    /// behaviour); `pool` is every source a pin may name. A pin whose source is gone falls back
    /// to the automatic order. nil = empty slot.
    static func resolveSlots(count: Int, automatic: [String], pool: [String], pins: [String?]) -> [String?] {
        var out = [String?](repeating: nil, count: count)
        var used = Set<String>()
        for slot in 0..<count {
            if slot < pins.count, let pin = pins[slot], pool.contains(pin), !used.contains(pin) {
                out[slot] = pin
                used.insert(pin)
            }
        }
        var queue = automatic.makeIterator()
        for slot in 0..<count where out[slot] == nil {
            while let next = queue.next() {
                if used.insert(next).inserted { out[slot] = next; break }
            }
        }
        return out
    }

    static func equal(_ n: Int) -> [Double] { n > 0 ? Array(repeating: 1 / Double(n), count: n) : [] }
}

// MARK: - Bounded terminal rendering

/// A terminal renders only its newest output: at most `maxTurns` turns and `maxCharacters`
/// characters. Older output stays in the session store (nothing is deleted); the terminal says
/// how much is hidden. Keeps a long-running stream from growing the view without bound.
enum NRTerminalBuffer {
    static let maxTurns = 200
    static let maxCharacters = 24_000

    struct Window: Equatable, Sendable {
        /// Index of the first turn shown.
        var first: Int
        /// Characters dropped from the start of that first shown turn.
        var cut: Int
        var hiddenTurns: Int { first }
    }

    static func window(lengths: [Int], maxTurns: Int = maxTurns, maxCharacters: Int = maxCharacters) -> Window {
        guard !lengths.isEmpty else { return Window(first: 0, cut: 0) }
        var budget = max(1, maxCharacters)
        var first = lengths.count
        var cut = 0
        for i in stride(from: lengths.count - 1, through: 0, by: -1) {
            guard lengths.count - i <= max(1, maxTurns) else { break }
            let len = max(0, lengths[i])
            first = i
            if len >= budget {
                cut = len - budget
                break
            }
            budget -= len
        }
        return Window(first: first, cut: cut)
    }
}
