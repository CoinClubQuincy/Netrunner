import SwiftUI

public struct WearableOutputOptions: Codable, Equatable, Sendable {
    public var capturesVoice: Bool
    public var playsVoice: Bool
    public var showsCaptions: Bool
    public var playsHaptics: Bool

    public init(capturesVoice: Bool = true, playsVoice: Bool = false,
                showsCaptions: Bool = true, playsHaptics: Bool = false) {
        self.capturesVoice = capturesVoice
        self.playsVoice = playsVoice
        self.showsCaptions = showsCaptions
        self.playsHaptics = playsHaptics
    }
}

public struct WearableShortcut: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String

    public init(id: String, title: String, symbol: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
    }
}

public enum NetRunnerWatchAction: Sendable {
    case activateStella
    case selectQuickhack(String)
    case openOnPhone(String)
}

public struct NetRunnerWatchSurface: View {
    private let activity: StellaActivity
    private let caption: String?
    private let handoffID: String?
    private let quickhacks: [WearableShortcut]
    private let updates: [WearableShortcut]
    private let supportsHaptics: Bool
    @Binding private var output: WearableOutputOptions
    private let action: (NetRunnerWatchAction) -> Void

    public init(activity: StellaActivity, caption: String?, handoffID: String? = nil,
                quickhacks: [WearableShortcut] = [], updates: [WearableShortcut] = [],
                supportsHaptics: Bool, output: Binding<WearableOutputOptions>,
                action: @escaping (NetRunnerWatchAction) -> Void) {
        self.activity = activity
        self.caption = caption
        self.handoffID = handoffID
        self.quickhacks = quickhacks
        self.updates = updates
        self.supportsHaptics = supportsHaptics
        self._output = output
        self.action = action
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                home
            }
            .navigationTitle("Stella")
        }
    }

    var home: some View {
        VStack(spacing: 10) {
            stellaControl

            if output.showsCaptions, let caption {
                Text(caption).font(.footnote).lineLimit(4)
            }
            if let handoffID {
                Button("Open on iPhone") { action(.openOnPhone(handoffID)) }
            }
            NavigationLink {
                list(quickhacks, title: "Quickhacks") { action(.selectQuickhack($0)) }
            } label: {
                Label("Quickhacks", systemImage: "bolt")
            }
            NavigationLink {
                list(updates, title: "Updates") { action(.openOnPhone($0)) }
            } label: {
                Label("Updates", systemImage: "bell")
            }
            NavigationLink {
                List {
                    Toggle("Microphone", isOn: $output.capturesVoice)
                    Toggle("Voice", isOn: $output.playsVoice)
                    Toggle("Captions", isOn: $output.showsCaptions)
                    if supportsHaptics { Toggle("Haptics", isOn: $output.playsHaptics) }
                }
                .navigationTitle("Settings")
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
        .padding(.horizontal, 5)
    }

    var stellaControl: some View {
        Button {
            action(.activateStella)
        } label: {
            VStack(spacing: 5) {
                StellaHexagon(activity: activity, size: 54)
                    .accessibilityHidden(true)
                Text(activity == .listening ? "Stop" : "Speak")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!output.capturesVoice && activity != .listening)
        .accessibilityValue(activity.title)
    }

    private func list(_ items: [WearableShortcut], title: String, select: @escaping (String) -> Void) -> some View {
        List {
            if items.isEmpty {
                Text("No \(title.lowercased())").foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                Button {
                    select(item.id)
                } label: {
                    Label(item.title, systemImage: item.symbol)
                }
            }
        }
        .navigationTitle(title)
    }
}

public enum NetRunnerEyesDestination: String, CaseIterable, Identifiable, Sendable {
    case stella, quickhacks, vision, projects, devices, settings

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .stella: "hexagon"
        case .quickhacks: "bolt"
        case .vision: "viewfinder"
        case .projects: "folder"
        case .devices: "desktopcomputer"
        case .settings: "gearshape"
        }
    }
}

public struct NetRunnerEyesOverlay: View {
    private let menuVisible: Bool
    private let activity: StellaActivity
    private let caption: String?
    private let showsCaptions: Bool
    private let monochrome: Bool
    private let select: (NetRunnerEyesDestination) -> Void

    public init(menuVisible: Bool, activity: StellaActivity, caption: String?,
                showsCaptions: Bool, monochrome: Bool = false,
                select: @escaping (NetRunnerEyesDestination) -> Void) {
        self.menuVisible = menuVisible
        self.activity = activity
        self.caption = caption
        self.showsCaptions = showsCaptions
        self.monochrome = monochrome
        self.select = select
    }

    public var body: some View {
        VStack(spacing: 10) {
            if menuVisible {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 58), spacing: 10), count: 3), spacing: 9) {
                    ForEach(NetRunnerEyesDestination.allCases) { target in
                        Button { select(target) } label: {
                            VStack(spacing: 4) {
                                if target == .stella {
                                    StellaHexagon(activity: activity, size: 23, monochrome: monochrome)
                                        .accessibilityHidden(true)
                                } else {
                                    Image(systemName: target.symbol).font(.system(size: 18, weight: .semibold))
                                        .frame(height: 23)
                                        .accessibilityHidden(true)
                                }
                                Text(target.title).font(.caption)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 290)
            } else if activity != .ready {
                StellaHexagon(activity: activity, size: 38, monochrome: monochrome)
            }

            if showsCaptions, let caption, !caption.isEmpty {
                Text(caption)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: 300)
            }
        }
        .padding(10)
    }
}
