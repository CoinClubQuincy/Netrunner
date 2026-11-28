import SwiftUI

// MARK: - BrandMarkView
//
// NetRunner home mark (v3, 2026-11-29): a typographic quickhack prompt drawn in
// SF Mono, not a raster asset. Red ">" + blinking "_" cursor, a faint cyan
// channel offset, and a brief glitch jitter every few seconds. Original mark;
// it uses no third-party game artwork.
struct BrandMarkView: View {
    var size: CGFloat = 90

    @State private var cursorOn = true
    @State private var glitch: CGFloat = 0

    private var glyphSize: CGFloat { size * 0.42 }

    var body: some View {
        VStack(spacing: size * 0.14) {
            ZStack {
                prompt(color: Theme.cyan.opacity(0.55))
                    .offset(x: -2 - glitch, y: glitch * 0.3)
                    .blendMode(.screen)
                prompt(color: Theme.accent)
                    .offset(x: glitch, y: 0)
                    .shadow(color: Theme.accent.opacity(0.55), radius: size * 0.08)
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("NETRUNNER")
                    .font(Theme.mono(13, weight: .semibold))
                    .tracking(4)
                    .foregroundStyle(Theme.textPrimary)
                Text("STELLA · ON-DEVICE")
                    .font(Theme.mono(10, weight: .medium))
                    .tracking(2)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(width: size * 1.6)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 530_000_000)
                cursorOn.toggle()
                if Int.random(in: 0..<9) == 0 {
                    glitch = CGFloat([-3, 3, -5, 4].randomElement()!)
                    try? await Task.sleep(nanoseconds: 70_000_000)
                    glitch = 0
                }
            }
        }
    }

    private func prompt(color: Color) -> some View {
        HStack(spacing: glyphSize * 0.08) {
            Text(">")
            Text("_").opacity(cursorOn ? 1 : 0)
        }
        .font(.system(size: glyphSize, weight: .heavy, design: .monospaced))
        .foregroundStyle(color)
    }
}

#Preview("BrandMark") {
    ZStack {
        Theme.bg
            .ignoresSafeArea()
        BrandMarkView()
    }
}
