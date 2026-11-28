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
//   canvas #08090B · surface #141519 · elevated #23252A
//   text #F2F2F3 / #A1A1AA / #63636B
//   signature accent quickhack red #EE305A · restrained cyan #2BD9E8

struct Theme {
    // MARK: Background
    static let bg = Color(light: "08090B", dark: "08090B")
    static let bgElevated = Color(light: "141519", dark: "141519")
    static let bgHover = Color(light: "23252A", dark: "23252A")

    // MARK: Text
    static let textPrimary = Color(light: "F2F2F3", dark: "F2F2F3")
    static let textSecondary = Color(light: "A1A1AA", dark: "A1A1AA")
    static let textTertiary = Color(light: "63636B", dark: "63636B")
    static let assistantText = Color(light: "E4E4E7", dark: "E4E4E7")

    // MARK: Accent
    static let accent = Color(light: "EE305A", dark: "EE305A")
    static let accentSubtle = Color(light: "EE305A", dark: "EE305A").opacity(0.14)
    static let accentMuted = Color(light: "B8284A", dark: "B8284A")
    static let accentGreen = Color(light: "34D399", dark: "34D399")
    static let cyan = Color(light: "2BD9E8", dark: "2BD9E8")
    static let danger = Color(light: "FF4D4F", dark: "FF4D4F")

    // MARK: Conversation
    static let userBubble = Color(light: "141519", dark: "141519")
    static let userBubbleStroke = Color(light: "23252A", dark: "23252A")
    static let userText = Color(light: "F2F2F3", dark: "F2F2F3")
    static let quietAction = Color(light: "63636B", dark: "63636B").opacity(0.7)

    // MARK: Borders
    static let border = Color(light: "23252A", dark: "23252A")
    static let borderSubtle = Color(light: "17181C", dark: "17181C")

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
