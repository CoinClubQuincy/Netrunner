import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - NetRunner design system (v3, 2026-11-29)
//
// One black theme in every appearance: the app forces .dark at its root, and the
// light and dark values are identical so system sheets cannot flip it.
// Direction: premium intelligence product, quickhack accent used sparingly.
//   canvas #08090B · surface #111216 · elevated #191B20 · border #292B31
//   text #EEEEEF / #A0A2AB / #63636B · success #80BBA4 · warning #D8AC75
//   brand accent #F34B65 · restrained cyan #2BD9E8 (UX reference v1)

struct Theme {
    // MARK: Background
    static let bg = Color(light: "08090B", dark: "08090B")
    static let bgElevated = Color(light: "111216", dark: "111216")
    static let bgHover = Color(light: "191B20", dark: "191B20")

    // MARK: Text
    static let textPrimary = Color(light: "EEEEEF", dark: "EEEEEF")
    static let textSecondary = Color(light: "A0A2AB", dark: "A0A2AB")
    static let textTertiary = Color(light: "63636B", dark: "63636B")
    static let assistantText = Color(light: "E2E3E6", dark: "E2E3E6")

    // MARK: Accent
    static let accent = Color(light: "F34B65", dark: "F34B65")
    static let accentSubtle = Color(light: "F34B65", dark: "F34B65").opacity(0.14)
    static let accentMuted = Color(light: "B83A50", dark: "B83A50")
    static let accentGreen = Color(light: "80BBA4", dark: "80BBA4")
    static let cyan = Color(light: "2BD9E8", dark: "2BD9E8")
    static let danger = Color(light: "FF4D4F", dark: "FF4D4F")
    static let warning = Color(light: "D8AC75", dark: "D8AC75")

    // MARK: Conversation
    static let userBubble = Color(light: "111216", dark: "111216")
    static let userBubbleStroke = Color(light: "292B31", dark: "292B31")
    static let userText = Color(light: "EEEEEF", dark: "EEEEEF")
    static let quietAction = Color(light: "63636B", dark: "63636B").opacity(0.7)

    // MARK: Borders
    static let border = Color(light: "292B31", dark: "292B31")
    static let borderSubtle = Color(light: "1C1E23", dark: "1C1E23")

    // MARK: Type (SF Pro for prose, SF Mono for technical output and labels)
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    // MARK: 响应式间距
    #if os(macOS)
    static let chatPadH: CGFloat = 24
    static let chatSpacing: CGFloat = 28
    static let inputPadH: CGFloat = 20
    static let bubbleMinSpacer: CGFloat = 80
    static let aiMinSpacer: CGFloat = 40
    #else
    static let chatPadH: CGFloat = 16
    static let chatSpacing: CGFloat = 24
    static let inputPadH: CGFloat = 16
    static let bubbleMinSpacer: CGFloat = 60
    static let aiMinSpacer: CGFloat = 0
    #endif
}

// MARK: - State language
//
// Seven states, the same seven on every NetRunner surface and in its sibling products. Each has its
// own colour, glyph and word, so a state never rests on colour alone.
//
//   working       something is executing now              cyan    gears
//   approval      the owner must decide                   violet  raised hand
//   warning       look at this; nothing has broken yet    amber   triangle
//   failed        it broke, or it was refused             red     octagon
//   complete      finished and checked                    green   tick
//   live          a real source, flowing now              green   radio waves
//   notVerified   nobody has checked this                 grey    dashed
//
// The brand accent (Theme.accent) marks what is NetRunner's own and what can be tapped. It is never
// a state. Approval takes the Dynamic Island ring's own colour (StellaRingTone.approval), so the app
// and the ring cannot drift apart; working and failed already match the ring's cyan and red.
enum NRState: String, CaseIterable {
    case working, approval, warning, failed, complete, live, notVerified

    var color: Color {
        switch self {
        case .working: return Theme.cyan
        case .approval:
            let c = StellaRingTone.approval.rgb
            return Color(red: c.red, green: c.green, blue: c.blue)
        case .warning: return Theme.warning
        case .failed: return Theme.danger
        case .complete, .live: return Theme.accentGreen
        case .notVerified: return Theme.textSecondary
        }
    }

    /// SF Symbol.
    var symbol: String {
        switch self {
        case .working: return "gearshape.2.fill"
        case .approval: return "hand.raised.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        case .complete: return "checkmark.circle.fill"
        case .live: return "dot.radiowaves.left.and.right"
        case .notVerified: return "questionmark.circle"
        }
    }

    /// The word shown, and read aloud, when the caller has no better one.
    var label: String {
        switch self {
        case .working: return "Working"
        case .approval: return "Approval needed"
        case .warning: return "Warning"
        case .failed: return "Failed"
        case .complete: return "Done"
        case .live: return "Live"
        case .notVerified: return "Not verified"
        }
    }
}

/// A state as glyph + words in the state's colour.
struct NRStateLabel: View {
    let state: NRState
    var text: String? = nil
    var font: Font = .caption

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: state.symbol).accessibilityHidden(true)
            Text(text ?? state.label)
        }
        .font(font)
        .foregroundStyle(state.color)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Hex Color（跨平台）

extension Color {
    init(light: String, dark: String) {
        #if canImport(UIKit)
        self.init(UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
        #elseif canImport(AppKit)
        self.init(NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
        #else
        self.init(hex: light)
        #endif
    }

    init(hex: String) {
        let (a, r, g, b) = rgbaComponents(from: hex)
        self.init(.sRGB, red: Double(r)/255, green: Double(g)/255, blue: Double(b)/255, opacity: Double(a)/255)
    }
}

private func rgbaComponents(from hexString: String) -> (UInt64, UInt64, UInt64, UInt64) {
    let hex = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    var int: UInt64 = 0
    Scanner(string: hex).scanHexInt64(&int)
    switch hex.count {
    case 6:
        return (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
    case 8:
        return (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
    default:
        return (255, 0, 0, 0)
    }
}

#if canImport(UIKit)
private extension UIColor {
    convenience init(hex: String) {
        let (a, r, g, b) = rgbaComponents(from: hex)
        self.init(
            red: CGFloat(r) / 255,
            green: CGFloat(g) / 255,
            blue: CGFloat(b) / 255,
            alpha: CGFloat(a) / 255
        )
    }
}
#elseif canImport(AppKit)
private extension NSColor {
    convenience init(hex: String) {
        let (a, r, g, b) = rgbaComponents(from: hex)
        self.init(
            srgbRed: CGFloat(r) / 255,
            green: CGFloat(g) / 255,
            blue: CGFloat(b) / 255,
            alpha: CGFloat(a) / 255
        )
    }
}
#endif
