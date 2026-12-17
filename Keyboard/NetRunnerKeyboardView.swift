import SwiftUI

/// Compact, voice-first control surface for NetRunner.
/// The center microphone is intentional: every other function is secondary.
struct NetRunnerKeyboardView: View {
    @ObservedObject var model: NetRunnerKeyboardModel

    var onCopy: () -> Void = {}
    var onPaste: (String?) -> Void = { _ in }
    var onNavigation: (NavigationCommand) -> Void = { _ in }
    var onTerminal: (TerminalCommand) -> Void = { _ in }
    var onKeyboard: () -> Void = {}

    enum NavigationCommand {
        case up, down, left, right
    }

    enum TerminalCommand {
        case escape, tab, control, interrupt, run
    }

    var body: some View {
        VStack(spacing: 10) {
            if let surface = model.activeSurface {
                expansion(for: surface)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(spacing: 8) {
                railButton("doc.on.clipboard", title: "Clipboard", active: model.activeSurface == .clipboard) {
                    model.toggle(.clipboard)
                }

                railButton("doc.on.doc", title: "Copy") {
                    onCopy()
                }

                railButton("arrow.down.doc", title: "Paste") {
                    onPaste(model.clipboardItems.first)
                }

                Spacer(minLength: 2)

                Button {
                    model.toggleDictation()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: model.isDictating ? "waveform" : "mic.fill")
                            .font(.system(size: 21, weight: .semibold))
                        Text(model.isDictating ? "Stop" : "Dictate")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 58)
                    .background(model.isDictating ? Color.red : Color.indigo, in: RoundedRectangle(cornerRadius: 18))
                    .shadow(color: .indigo.opacity(0.45), radius: 10)
                }
                .accessibilityLabel(model.isDictating ? "Stop dictation" : "Start dictation")

                Spacer(minLength: 2)

                railButton("arrow.up.left.and.arrow.down.right", title: "Nav", active: model.activeSurface == .navigation) {
                    model.toggle(.navigation)
                }

                railButton("rectangle.3.group", title: "Terminal", active: model.activeSurface == .terminal) {
                    model.toggle(.terminal)
                }

                railButton("keyboard", title: "Keyboard") {
                    model.toggleKeyboard()
                    onKeyboard()
                }
            }
            .padding(.horizontal, 10)
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(.ultraThinMaterial)
        .animation(.easeOut(duration: 0.16), value: model.activeSurface)
    }

    @ViewBuilder
    private func expansion(for surface: NetRunnerKeyboardModel.Surface) -> some View {
        switch surface {
        case .clipboard:
            clipboardPanel
        case .navigation:
            navigationPanel
        case .terminal:
            terminalPanel
        case .edit:
            editPanel
        }
    }

    private var clipboardPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Clipboard")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if model.clipboardItems.isEmpty {
                Text("Copied items will appear here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.clipboardItems, id: \.self) { item in
                            Button {
                                onPaste(item)
                            } label: {
                                Text(item)
                                    .lineLimit(2)
                                    .font(.footnote)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 8)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private var navigationPanel: some View {
        VStack(spacing: 4) {
            directionButton("chevron.up", command: .up)
            HStack(spacing: 4) {
                directionButton("chevron.left", command: .left)
                directionButton("chevron.down", command: .down)
                directionButton("chevron.right", command: .right)
            }
            Text("Hold to repeat • swipe for continuous movement")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var terminalPanel: some View {
        HStack(spacing: 8) {
            ForEach(["Esc", "Tab", "Ctrl", "Interrupt", "Run"], id: \.self) { label in
                Button(label) {
                    switch label {
                    case "Esc": onTerminal(.escape)
                    case "Tab": onTerminal(.tab)
                    case "Ctrl": onTerminal(.control)
                    case "Interrupt": onTerminal(.interrupt)
                    default: onTerminal(.run)
                    }
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(label == "Interrupt" ? Color.red.opacity(0.16) : Color.primary.opacity(0.08), in: Capsule())
            }
        }
    }

    private var editPanel: some View {
        HStack(spacing: 12) {
            Text("Undo")
            Text("Redo")
            Text("Select")
            Text("Delete")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
    }

    private func railButton(
        _ systemName: String,
        title: String,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemName)
                    .font(.system(size: 17, weight: .medium))
                Text(title)
                    .font(.system(size: 9, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? Color.accentColor : .primary)
            .frame(minWidth: 42, minHeight: 54)
            .background(active ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        }
        .accessibilityLabel(title)
    }

    private func directionButton(
        _ systemName: String,
        command: NavigationCommand
    ) -> some View {
        Button {
            onNavigation(command)
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .bold))
                .frame(width: 54, height: 36)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}
