import ActivityKit
import SwiftUI
import WidgetKit

// Stella's ring on the Dynamic Island and the Lock Screen: the smallest sign of what she is
// doing. State only. It has no buttons; tapping it opens NetRunner.
//
// A Live Activity is drawn from snapshots, so the ring is a set of still shapes, one per
// state, and the system animates the change between them. Each state differs in shape as
// well as color, and every surface carries the same spoken label.

/// Opens the app and nothing else: the app's URL router ignores routes it does not know.
let stellaRingLaunchURL = URL(string: "netrunner://stella")!

private enum StellaRingLook {
    static let surface = Color(red: 0.035, green: 0.030, blue: 0.055)
    static let primaryText = Color.white.opacity(0.94)
    static let secondaryText = Color.white.opacity(0.62)
    static let caption = Color.white.opacity(0.42)
    /// A reading that is out of date is drawn without color.
    static let stale = Color.white.opacity(0.45)

    static func color(_ reading: StellaRingReading) -> Color {
        guard let tone = reading.tone else { return stale }
        let c = tone.rgb
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}

struct StellaRingLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StellaRingActivityAttributes.self) { context in
            StellaRingLockScreenView(reading: StellaRingReading(context.state, isStale: context.isStale))
                .activityBackgroundTint(StellaRingLook.surface)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(stellaRingLaunchURL)
        } dynamicIsland: { context in
            let reading = StellaRingReading(context.state, isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StellaRingGlyph(reading: reading, diameter: 44)
                        .padding(.leading, 6)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("STELLA")
                            .font(.system(size: 10, weight: .semibold))
                            .kerning(1.2)
                            .foregroundStyle(StellaRingLook.caption)
                        Text(reading.label)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(StellaRingLook.color(reading))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StellaRingCount(reading: reading, size: 20)
                        .padding(.trailing, 8)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(reading.detail)
                        .font(.system(size: 13))
                        .foregroundStyle(StellaRingLook.secondaryText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(reading.accessibilityLabel))
                }
            } compactLeading: {
                StellaRingGlyph(reading: reading, diameter: 22)
                    .accessibilityLabel(Text(reading.accessibilityLabel))
            } compactTrailing: {
                StellaRingCompactTrailing(reading: reading)
                    .accessibilityHidden(true)
            } minimal: {
                StellaRingGlyph(reading: reading, diameter: 20)
                    .accessibilityLabel(Text(reading.accessibilityLabel))
            }
            .keylineTint(StellaRingLook.color(reading))
            .widgetURL(stellaRingLaunchURL)
        }
    }
}

// MARK: - Lock Screen

private struct StellaRingLockScreenView: View {
    let reading: StellaRingReading

    var body: some View {
        HStack(spacing: 14) {
            StellaRingGlyph(reading: reading, diameter: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text("STELLA")
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(1.2)
                    .foregroundStyle(StellaRingLook.caption)
                Text(reading.label)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(StellaRingLook.color(reading))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(reading.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(StellaRingLook.secondaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            StellaRingCount(reading: reading, size: 22)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(reading.accessibilityLabel))
    }
}

// MARK: - The ring

/// One still drawing per state. Under 30 points the inner mark is a plain shape, because a
/// symbol is unreadable at the size of the compact island.
struct StellaRingGlyph: View {
    let reading: StellaRingReading
    let diameter: CGFloat

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var color: Color { StellaRingLook.color(reading) }
    private var line: CGFloat { max(2, diameter * 0.12) }
    private var glows: Bool {
        !reading.isStale && !isLuminanceReduced && reading.phase != .idle
    }

    var body: some View {
        ZStack {
            ring
            mark
                .id(reading.symbol)
                .transition(reduceMotion ? .identity : .opacity)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: glows ? color.opacity(0.55) : .clear, radius: diameter * 0.14)
        .accessibilityElement(children: .ignore)
    }

    @ViewBuilder private var ring: some View {
        let inset = line / 2
        if reading.isStale {
            Circle()
                .inset(by: inset)
                .stroke(color, style: StrokeStyle(lineWidth: line * 0.7, dash: [line * 0.9, line * 0.9]))
        } else {
            switch reading.phase {
            case .idle:
                Circle().inset(by: inset).stroke(color.opacity(0.6), lineWidth: line * 0.6)
            case .listening, .speaking, .completed, .waitingForApproval, .error:
                Circle().inset(by: inset).stroke(color, lineWidth: line)
            case .processing:
                // Three arcs: the orbit the in-app ring draws while Stella thinks.
                ZStack {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .inset(by: inset)
                            .trim(from: 0, to: 0.22)
                            .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                            .rotationEffect(.degrees(Double(index) * 120 - 90))
                    }
                }
            case .agentWorking:
                Circle()
                    .inset(by: inset)
                    .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round, dash: [line * 0.2, line * 1.9]))
            case .interrupted:
                // A ring with a gap: cut short.
                Circle()
                    .inset(by: inset)
                    .trim(from: 0.08, to: 0.92)
                    .stroke(color.opacity(0.75), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }

    @ViewBuilder private var mark: some View {
        if diameter >= 30 {
            if reading.phase != .idle || reading.isStale {
                Image(systemName: reading.symbol)
                    .font(.system(size: diameter * 0.34, weight: .semibold))
                    .foregroundStyle(color)
            }
        } else if !reading.isStale {
            switch reading.phase {
            case .listening:
                Circle().fill(color).frame(width: diameter * 0.30, height: diameter * 0.30)
            case .speaking:
                Circle().stroke(color, lineWidth: max(1.5, line * 0.6))
                    .frame(width: diameter * 0.36, height: diameter * 0.36)
            case .completed:
                StellaRingCheck()
                    .stroke(color, style: StrokeStyle(lineWidth: max(1.5, line * 0.75), lineCap: .round, lineJoin: .round))
                    .frame(width: diameter * 0.40, height: diameter * 0.32)
            case .waitingForApproval, .error:
                VStack(spacing: diameter * 0.05) {
                    Capsule().fill(color).frame(width: max(2, line * 0.8), height: diameter * 0.24)
                    Circle().fill(color).frame(width: max(2, line * 0.8), height: max(2, line * 0.8))
                }
            case .interrupted:
                HStack(spacing: diameter * 0.09) {
                    Capsule().fill(color).frame(width: max(2, line * 0.7), height: diameter * 0.28)
                    Capsule().fill(color).frame(width: max(2, line * 0.7), height: diameter * 0.28)
                }
            case .idle, .processing, .agentWorking:
                EmptyView()
            }
        }
    }
}

private struct StellaRingCheck: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

// MARK: - Beside the ring

/// How many tasks are running or approvals are waiting, when that is the state shown.
private struct StellaRingCount: View {
    let reading: StellaRingReading
    let size: CGFloat

    var body: some View {
        if let count = reading.count {
            Text("\(count)")
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(StellaRingLook.color(reading))
                .contentTransition(.numericText())
        }
    }
}

/// The compact island's right side: the state's symbol, with the count when there is one.
private struct StellaRingCompactTrailing: View {
    let reading: StellaRingReading

    var body: some View {
        HStack(spacing: 3) {
            if let count = reading.count {
                Text("\(count)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            if reading.phase != .idle || reading.isStale {
                Image(systemName: reading.symbol)
                    .font(.system(size: 12, weight: .semibold))
            }
        }
        .foregroundStyle(StellaRingLook.color(reading))
        .padding(.trailing, 2)
    }
}
