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

    var tint: Color {
        switch self {
        case .ready: Color(red: 0.65, green: 0.79, blue: 0.87)
        case .listening: Color(red: 0.40, green: 0.85, blue: 0.93)
        case .thinking: Color(red: 0.70, green: 0.65, blue: 0.93)
        case .speaking: Color(red: 0.53, green: 0.83, blue: 0.71)
        case .executing: Color(red: 0.98, green: 0.37, blue: 0.47)
        case .attention: Color(red: 0.95, green: 0.74, blue: 0.46)
        }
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
