import Combine
import Foundation

/// State shared by the NetRunner keyboard demo and the future keyboard extension.
/// It deliberately contains no agent authority or dispatch logic.
@MainActor
final class NetRunnerKeyboardModel: ObservableObject {
    enum Surface: String, CaseIterable, Identifiable {
        case clipboard
        case navigation
        case terminal
        case edit

        var id: String { rawValue }
    }

    @Published var activeSurface: Surface?
    @Published var isDictating = false
    @Published var isKeyboardVisible = false
    @Published var selectedSession = "Stella"
    @Published var clipboardItems: [String] = []

    let sessions = ["Stella", "Bureauify", "NetRunner", "Claude", "Codex", "Logs"]

    func toggle(_ surface: Surface) {
        activeSurface = activeSurface == surface ? nil : surface
    }

    func toggleDictation() {
        isDictating.toggle()
    }

    func toggleKeyboard() {
        isKeyboardVisible.toggle()
        activeSurface = nil
    }

    func selectSession(_ session: String) {
        selectedSession = session
        activeSurface = nil
    }

    func recordClipboard(_ value: String) {
        guard !value.isEmpty else { return }
        clipboardItems.removeAll { $0 == value }
        clipboardItems.insert(value, at: 0)
        clipboardItems = Array(clipboardItems.prefix(12))
    }
}
