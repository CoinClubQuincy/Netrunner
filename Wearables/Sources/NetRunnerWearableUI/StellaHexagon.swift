import SwiftUI

public enum StellaActivity: String, CaseIterable, Codable, Sendable {
    case ready, listening, thinking, speaking, executing, attention

    public var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .ready: "circle.fill"
        case .listening: "mic.fill"
        case .thinking: "ellipsis"
        case .speaking: "speaker.wave.2.fill"
        case .executing: "gearshape.fill"
        case .attention: "exclamationmark"
        }
    }

    /// The Dynamic Island ring's tone for the same moment. The ring in the app and the ring in
    /// the island are one ring: neon pink while Stella is present, listening or speaking, cyan
    /// while she thinks or works. Attention is a warning (something to look at, nothing broken)
    /// and has no island tone of its own; it keeps the app's amber.
    var tone: StellaRingTone? {
        switch self {
        case .ready, .listening, .speaking: .signature
        case .thinking, .executing: .working
        case .attention: nil
        }
    }

    var tint: Color {
        guard let tone else { return Color(red: 0.85, green: 0.67, blue: 0.46) }
        let c = tone.rgb
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}

public struct StellaHexagon: View {
    private let activity: StellaActivity
    private let size: CGFloat
    private let monochrome: Bool
    private let showsGlow: Bool

    public init(activity: StellaActivity, size: CGFloat = 52, monochrome: Bool = false, showsGlow: Bool = true) {
        self.activity = activity
        self.size = size
        self.monochrome = monochrome
        self.showsGlow = showsGlow
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var ink: Color { monochrome ? .primary : activity.tint }

    public var body: some View {
        let acceptsGlow = showsGlow && !monochrome && contrast != .increased
        ZStack {
            StellaHexagonOutline()
                .fill(ink.opacity(monochrome ? 0 : 0.12))
            StellaHexagonOutline()
                .strokeBorder(ink, lineWidth: max(1.5, size * 0.035))
                .shadow(color: acceptsGlow ? ink.opacity(activity == .ready ? 0.12 : 0.27) : .clear,
                        radius: size * 0.09)
            Image(systemName: activity.symbol)
                .font(.system(size: size * (activity == .ready ? 0.14 : 0.33), weight: .semibold))
                .foregroundStyle(ink)
                .id(activity)
                .transition(reduceMotion ? .identity : .opacity)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: activity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stella")
        .accessibilityValue(activity.title)
    }
}

private struct StellaHexagonOutline: InsettableShape {
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let radius = max(0, min(rect.width, rect.height) / 2 - insetAmount)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        for vertex in 0..<6 {
            let angle = Double(vertex) * .pi / 3 - .pi / 2
            let point = CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
            if vertex == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> StellaHexagonOutline {
        StellaHexagonOutline(insetAmount: insetAmount + amount)
    }
}
