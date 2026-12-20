import SwiftUI

/// How Commentary Stella looks while she converses. One Stella, three looks; the owner picks
/// one and every surface keeps the same states, voice and conversation.
public enum StellaRingStyle: String, CaseIterable, Codable, Sendable {
    /// Luminous ring: expands while listening, orbits while thinking, ripples while speaking.
    case orbital
    /// Translucent sphere with a moving waveform inside.
    case waveformSphere
    /// Thin halo that is nearly invisible until Stella listens or speaks (watch, small surfaces).
    case halo

    public var title: String {
        switch self {
        case .orbital: "Orbital ring"
        case .waveformSphere: "Waveform sphere"
        case .halo: "Minimal halo"
        }
    }
}

/// The motion each state asks for. Pure and testable; the view only renders it.
public struct StellaRingMotion: Equatable, Sendable {
    /// Slow radius breathing, as a fraction of the radius.
    public var breathe: Double
    /// Rotation speed of the orbiting arcs, radians per second (0 = none).
    public var spin: Double
    /// Edge ripple amplitude, as a fraction of the radius (0 = smooth circle).
    public var ripple: Double
    /// Number of ripple lobes around the circumference.
    public var lobes: Int
    /// Overall scale relative to the resting ring.
    public var scale: Double
    /// Glow strength 0...1.
    public var glow: Double

    public static let still = StellaRingMotion(breathe: 0, spin: 0, ripple: 0, lobes: 0, scale: 1, glow: 0.15)

    /// `level` is the live audio level 0...1 (the owner's voice while listening, Stella's while
    /// speaking). With Reduce Motion everything is still; state is carried by color and label.
    public static func motion(for activity: StellaActivity, level: Double, reduceMotion: Bool) -> StellaRingMotion {
        if reduceMotion { return .still }
        let l = min(max(level.isFinite ? level : 0, 0), 1)
        switch activity {
        case .ready:
            return StellaRingMotion(breathe: 0.025, spin: 0, ripple: 0, lobes: 0, scale: 1, glow: 0.18)
        case .listening:
            return StellaRingMotion(breathe: 0.02, spin: 0, ripple: 0.015 + 0.05 * l, lobes: 3,
                                    scale: 1.06 + 0.10 * l, glow: 0.35 + 0.4 * l)
        case .thinking:
            return StellaRingMotion(breathe: 0.01, spin: 2.4, ripple: 0, lobes: 0, scale: 0.97, glow: 0.3)
        case .speaking:
            return StellaRingMotion(breathe: 0.01, spin: 0.4, ripple: 0.03 + 0.09 * l, lobes: 6,
                                    scale: 1.02 + 0.05 * l, glow: 0.4 + 0.4 * l)
        case .executing:
            return StellaRingMotion(breathe: 0.015, spin: 1.1, ripple: 0, lobes: 0, scale: 1, glow: 0.3)
        case .attention:
            return StellaRingMotion(breathe: 0.06, spin: 0, ripple: 0, lobes: 0, scale: 1, glow: 0.45)
        }
    }
}

/// Commentary Stella's presence: a native ring (no web view), driven by `StellaActivity` and
/// an optional live audio level. Accessible as "Stella, <state>".
public struct StellaPresenceRing: View {
    private let activity: StellaActivity
    private let style: StellaRingStyle
    private let level: Double
    private let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    public init(activity: StellaActivity, style: StellaRingStyle = .orbital, level: Double = 0, size: CGFloat = 160) {
        self.activity = activity
        self.style = style
        self.level = level
        self.size = size
    }

    public var body: some View {
        let motion = StellaRingMotion.motion(for: activity, level: level, reduceMotion: reduceMotion)
        Group {
            if reduceMotion {
                canvas(motion: motion, time: 0)
            } else {
                TimelineView(.animation) { timeline in
                    canvas(motion: motion, time: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: activity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stella")
        .accessibilityValue(activity.title)
        .accessibilityIdentifier("stella.ring")
    }

    private func canvas(motion: StellaRingMotion, time: Double) -> some View {
        let tint = activity.tint
        let glow = contrast == .increased ? 0 : motion.glow
        return Canvas { ctx, canvasSize in
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let rest = min(canvasSize.width, canvasSize.height) * 0.34
            let breathing = 1 + motion.breathe * sin(time * 1.6)
            let radius = rest * motion.scale * breathing
            let line = max(1.5, rest * (style == .halo ? 0.025 : 0.055))

            switch style {
            case .orbital:
                if glow > 0 {
                    var halo = ctx          // copy: the blur applies only to the glow layer
                    halo.addFilter(.blur(radius: rest * 0.12))
                    halo.stroke(Self.ring(center, radius, motion, time), with: .color(tint.opacity(glow)), lineWidth: line * 3)
                }
                ctx.stroke(Self.ring(center, radius, motion, time), with: .color(tint), lineWidth: line)
                if motion.spin > 0 { Self.orbiters(&ctx, center, radius, motion, time, tint, line) }
            case .waveformSphere:
                let sphere = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                ctx.fill(sphere, with: .radialGradient(Gradient(colors: [tint.opacity(0.28), tint.opacity(0.05)]),
                                                       center: center, startRadius: 0, endRadius: radius))
                ctx.stroke(sphere, with: .color(tint.opacity(0.55)), lineWidth: line * 0.6)
                var inner = ctx
                inner.clip(to: sphere)
                for band in 0..<3 {
                    inner.stroke(Self.wave(center, radius, motion, time, band: band), with: .color(tint.opacity(0.9 - Double(band) * 0.25)),
                                 lineWidth: line * 0.7)
                }
                if motion.spin > 0 { Self.orbiters(&ctx, center, radius, motion, time, tint, line * 0.6) }
            case .halo:
                let visible = activity == .ready ? 0.35 : 1
                ctx.stroke(Self.ring(center, radius, motion, time), with: .color(tint.opacity(visible)), lineWidth: line)
                if motion.spin > 0 { Self.orbiters(&ctx, center, radius, motion, time, tint, line) }
            }
        }
    }

    /// Ring outline, rippled around the circumference when the motion asks for it.
    static func ring(_ c: CGPoint, _ r: Double, _ m: StellaRingMotion, _ t: Double) -> Path {
        guard m.ripple > 0, m.lobes > 0 else {
            return Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        }
        var p = Path()
        let steps = 120
        for i in 0...steps {
            let a = Double(i) / Double(steps) * 2 * .pi
            let rr = r * (1 + m.ripple * sin(Double(m.lobes) * a + t * 5) * (0.6 + 0.4 * sin(a * 2 - t * 3)))
            let pt = CGPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a))
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        p.closeSubpath()
        return p
    }

    /// Two short arcs orbiting the ring (thinking / executing).
    static func orbiters(_ ctx: inout GraphicsContext, _ c: CGPoint, _ r: Double, _ m: StellaRingMotion,
                         _ t: Double, _ tint: Color, _ line: CGFloat) {
        for k in 0..<2 {
            let start = t * m.spin + Double(k) * .pi
            var arc = Path()
            arc.addArc(center: c, radius: r * 1.16, startAngle: .radians(start), endAngle: .radians(start + 0.7), clockwise: false)
            ctx.stroke(arc, with: .color(tint.opacity(0.85)), style: StrokeStyle(lineWidth: line * 0.8, lineCap: .round))
        }
    }

    /// Horizontal waveform band inside the sphere.
    static func wave(_ c: CGPoint, _ r: Double, _ m: StellaRingMotion, _ t: Double, band: Int) -> Path {
        var p = Path()
        let amp = r * (0.04 + m.ripple * 2.2) * (1 - Double(band) * 0.25)
        let steps = 60
        for i in 0...steps {
            let x = c.x - r + Double(i) / Double(steps) * 2 * r
            let u = Double(i) / Double(steps)
            let envelope = sin(u * .pi)
            let y = c.y + amp * envelope * sin(u * 2 * .pi * (2 + Double(band)) + t * (3 + Double(band)))
            i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
        }
        return p
    }
}
