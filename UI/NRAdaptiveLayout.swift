import CoreGraphics
import Foundation

// MARK: - Adaptive (foldable "Duo") layout model
//
// Pure layout decisions for NetRunner's compact (phone / folded) and expanded (unfolded /
// landscape / iPad) layouts. No SwiftUI or UIKit here: the core test package compiles this file
// on macOS (Tests/Sources/PhoneClawCore symlink), so every rule below has unit tests.
//
// Rules
// - The layout follows the logical size of the app's window, never the device idiom: the
//   foldable iPhone reports itself as an iPhone in both postures.
// - Expanded = Stella's conversation on the left, the operational workspace on the right.
// - A fold/unfold or rotation only changes geometry. Everything a user can lose (the
//   conversation, running work, selections, terminal arrangement) lives above the layout switch;
//   this model only holds geometry preferences, never operational state.

enum NRLayoutMode: String, Codable, Equatable, Sendable {
    case compact
    case expanded
}

/// The owner's manual choice (Duo doc: "retain manual view selection and accessible compact
/// fallback"). `auto` follows the window width.
enum NRLayoutOverride: String, Codable, CaseIterable, Sendable {
    case auto
    case compact
    case expanded
}

enum NRAdaptiveLayout {
    /// Stella's column in the expanded layout: narrow enough to leave the workspace room, wide
    /// enough for the full composer (iPhone mini width).
    static let stellaMinWidth: CGFloat = 340
    static let stellaMaxWidth: CGFloat = 520
    /// The workspace never gets narrower than this beside Stella.
    static let workspaceMinWidth: CGFloat = 340
    static let dividerWidth: CGFloat = 1
    /// Enter expanded at this window width; leave it below `collapseBelow`. The gap stops a
    /// live resize (Stage Manager, a slow unfold) from flapping between layouts at the edge.
    static let expandAtWidth: CGFloat = 700
    static let collapseBelowWidth: CGFloat = 660
    /// A forced expanded layout still needs room for both columns.
    static var forcedExpandedMinWidth: CGFloat { stellaMinWidth + dividerWidth + 260 }
    static let defaultStellaFraction: CGFloat = 0.38

    /// The layout for a window `width` points wide. `previous` gives the hysteresis band its
    /// memory; pass nil on first layout.
    static func mode(width: CGFloat, previous: NRLayoutMode?, override: NRLayoutOverride = .auto) -> NRLayoutMode {
        switch override {
        case .compact:
            return .compact
        case .expanded:
            return width >= forcedExpandedMinWidth ? .expanded : .compact
        case .auto:
            if width >= expandAtWidth { return .expanded }
            if width < collapseBelowWidth { return .compact }
            return previous ?? .compact
        }
    }

    /// Stella's column width for a total width, from the owner's divider position (fraction of
    /// the width). Clamped so neither column drops below its minimum.
    static func stellaWidth(total: CGFloat, fraction: CGFloat) -> CGFloat {
        let f = fraction.isFinite ? fraction : defaultStellaFraction
        let upper = min(stellaMaxWidth, total - dividerWidth - workspaceMinWidth)
        guard upper > stellaMinWidth else { return max(0, min(stellaMinWidth, total - dividerWidth)) }
        return min(max(total * f, stellaMinWidth), upper)
    }

    /// The fraction to store after the owner drags the Stella divider to `width`.
    static func stellaFraction(total: CGFloat, width: CGFloat) -> CGFloat {
        guard total > 0 else { return defaultStellaFraction }
        return stellaWidth(total: total, fraction: width / total) / total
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
