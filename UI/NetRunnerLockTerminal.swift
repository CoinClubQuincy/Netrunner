import Foundation
import Network
import SwiftUI
import UIKit

// MARK: - NetRunner lock terminal
//
// Pre-authentication terminal.
// Rule: every status line is a real, local, non-sensitive observation made on
// this device. Nothing here reads conversations, memory, credentials, project
// names or remote systems before Face ID succeeds. Remote and decision feeds are
// labeled as unavailable until an authenticated feed exists.

struct LockStatusLine: Identifiable, Equatable {
    enum Level: String { case ok = " OK ", warn = "WARN", fail = "FAIL", wait = "WAIT", info = " -- " }
    let id: String
    let level: Level
    let label: String
    let value: String

    var isPreUnlockFeed: Bool { ["arc", "sessions", "decisions", "events"].contains(id) }
}

@MainActor
final class LockTerminalProbe: ObservableObject {
    @Published private(set) var lines: [LockStatusLine] = []
    @Published private(set) var networkLine = LockStatusLine(id: "net", level: .wait, label: "NETWORK", value: "CHECKING")
    private var monitor: NWPathMonitor?

    static let lastUnlockKey = "netrunner.lock.lastUnlockAt"

    func start() {
        var result: [LockStatusLine] = []

        result.append(modelStatus())

        if let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = values.volumeAvailableCapacityForImportantUsage {
            let gb = Double(free) / 1_000_000_000
            result.append(.init(id: "disk", level: gb < 5 ? .warn : .ok, label: "STORAGE",
                                value: String(format: "%.1f GB FREE", gb)))
        } else {
            result.append(.init(id: "disk", level: .info, label: "STORAGE", value: "UNAVAILABLE"))
        }

        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryLevel
        if battery >= 0 {
            let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
            result.append(.init(id: "pwr", level: battery < 0.2 && !charging ? .warn : .ok, label: "BATTERY",
                                value: "\(Int(battery * 100))%" + (charging ? " CHARGING" : "")))
        } else {
            result.append(.init(id: "pwr", level: .info, label: "BATTERY", value: "UNAVAILABLE"))
        }

        result.append(profileLine(networkReachable: true))

        if let last = UserDefaults.standard.object(forKey: Self.lastUnlockKey) as? Date {
            result.append(.init(id: "last", level: .info, label: "LAST SESSION", value: Self.ago(last)))
        } else {
            result.append(.init(id: "last", level: .info, label: "LAST SESSION", value: "NO PRIOR UNLOCK"))
        }

        result.append(.init(id: "arc", level: .info, label: "ARC FEED", value: "NOT LINKED"))
        result.append(.init(id: "sessions", level: .info, label: "SESSIONS", value: "NOT LINKED"))
        result.append(.init(id: "decisions", level: .info, label: "DECISIONS", value: "NOT LINKED"))
        result.append(.init(id: "events", level: .info, label: "RECENT EVENTS", value: "NOT LINKED"))

        #if DEBUG && targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "NRTerminusSelfTest") {
            result.append(.init(id: "terminus", level: .wait, label: "TERMINUS", value: "RUNNING"))
            Task { @MainActor [weak self] in
                let outcome = NetRunnerTerminusSelfTest.run()
                guard let self, let i = self.lines.firstIndex(where: { $0.id == "terminus" }) else { return }
                self.lines[i] = .init(id: "terminus",
                                      level: outcome.ok ? .ok : .fail,
                                      label: "TERMINUS",
                                      value: outcome.summary)
            }
        }
        if UserDefaults.standard.bool(forKey: "NRTerminusLoopback") {
            result.append(.init(id: "terminus-e2e", level: .wait, label: "TERMINUS SSH", value: "RUNNING"))
            Task { @MainActor [weak self] in
                let outcome = await NetRunnerTerminusLoopbackTest.run()
                guard let self, let i = self.lines.firstIndex(where: { $0.id == "terminus-e2e" }) else { return }
                self.lines[i] = .init(id: "terminus-e2e",
                                      level: outcome.ok ? .ok : .fail,
                                      label: "TERMINUS SSH",
                                      value: outcome.summary)
            }
        }
        if UserDefaults.standard.bool(forKey: "NRIMLSelfTest") {
            result.append(.init(id: "iml", level: .wait, label: "IML", value: "RUNNING"))
            Task { @MainActor [weak self] in
                let outcome = NetRunnerIMLSelfTest.run()
                guard let self, let i = self.lines.firstIndex(where: { $0.id == "iml" }) else { return }
                self.lines[i] = .init(id: "iml",
                                      level: outcome.ok ? .ok : .fail,
                                      label: "IML",
                                      value: outcome.summary)
            }
        }
        if UserDefaults.standard.bool(forKey: "NRIntelligenceSelfTest") {
            result.append(.init(id: "intel", level: .wait, label: "INTEL", value: "RUNNING"))
            Task { @MainActor [weak self] in
                let outcome = await NetRunnerIntelligenceSelfTest.run()
                guard let self, let i = self.lines.firstIndex(where: { $0.id == "intel" }) else { return }
                self.lines[i] = .init(id: "intel",
                                      level: outcome.ok ? .ok : .fail,
                                      label: "INTEL",
                                      value: outcome.summary)
            }
        }
        if UserDefaults.standard.bool(forKey: "NRIntelligenceObjectsSelfTest") {
            result.append(.init(id: "io-objects", level: .wait, label: "IO OBJ", value: "RUNNING"))
            Task { @MainActor [weak self] in
                let outcome = await NetRunnerIntelligenceObjectsSelfTest.run()
                guard let self, let i = self.lines.firstIndex(where: { $0.id == "io-objects" }) else { return }
                self.lines[i] = .init(id: "io-objects",
                                      level: outcome.ok ? .ok : .fail,
                                      label: "IO OBJ",
                                      value: outcome.summary)
            }
        }
        if UserDefaults.standard.bool(forKey: "NRPersonaSelfTest") {
            result.append(.init(id: "persona", level: .wait, label: "PERSONA", value: "RUNNING"))
            Task { @MainActor [weak self] in
                let outcome = await NetRunnerPersonaSelfTest.run()
                guard let self, let i = self.lines.firstIndex(where: { $0.id == "persona" }) else { return }
                self.lines[i] = .init(id: "persona",
                                      level: outcome.ok ? .ok : .fail,
                                      label: "PERSONA",
                                      value: outcome.summary)
            }
        }
        if UserDefaults.standard.bool(forKey: "NRAttentionSelfTest") {
            let outcome = NetRunnerAttentionSelfTest.run()
            result.append(.init(id: "attention",
                                level: outcome.ok ? .ok : .fail,
                                label: "ATTENTION", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRAuthHandoffSelfTest") {
            let outcome = NetRunnerAuthHandoffSelfTest.run()
            result.append(.init(id: "auth-handoff",
                                level: outcome.ok ? .ok : .fail,
                                label: "AUTH HO", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NROperationalIntelligenceSelfTest") {
            let outcome = NetRunnerOperationalIntelligenceSelfTest.run()
            result.append(.init(id: "ops-intel",
                                level: outcome.ok ? .ok : .fail,
                                label: "OPS", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NREpistemicsSelfTest") {
            let outcome = NetRunnerEpistemicsSelfTest.run()
            result.append(.init(id: "epistemics",
                                level: outcome.ok ? .ok : .fail,
                                label: "EPISTEMIC", value: outcome.summary))
        }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "NRVoiceBenchmark") {
            result.append(.init(id: "voice-bench", level: .wait, label: "VOICE", value: "RUNNING"))
            Task { @MainActor [weak self] in
                let outcome = await StellaVoiceBenchmark.run()
                guard let self, let i = self.lines.firstIndex(where: { $0.id == "voice-bench" }) else { return }
                self.lines[i] = .init(id: "voice-bench", level: outcome.ok ? .ok : .fail, label: "VOICE", value: outcome.summary)
            }
        }
        #endif
        if UserDefaults.standard.bool(forKey: "NRVaultBridgeSelfTest") {
            let outcome = NetRunnerVaultBridgeSelfTest.run()
            result.append(.init(id: "vault-bridge",
                                level: outcome.ok ? .ok : .fail,
                                label: "VAULT", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRVaultConnectSelfTest") {
            result.append(.init(id: "vault-connect", level: .wait, label: "VAULT SSH", value: "RUNNING"))
            Task { @MainActor [weak self] in
                let outcome = await NetRunnerTerminusVaultConnectSelfTest.run()
                guard let self, let i = self.lines.firstIndex(where: { $0.id == "vault-connect" }) else { return }
                self.lines[i] = .init(id: "vault-connect",
                                      level: outcome.ok ? .ok : .fail,
                                      label: "VAULT SSH", value: outcome.summary)
            }
        }
        if UserDefaults.standard.bool(forKey: "NRIMLExecSelfTest") {
            result.append(.init(id: "iml-exec", level: .wait, label: "IML EXEC", value: "RUNNING"))
            Task { @MainActor [weak self] in
                let outcome = await NetRunnerIMLExecutionSelfTest.run()
                guard let self, let i = self.lines.firstIndex(where: { $0.id == "iml-exec" }) else { return }
                self.lines[i] = .init(id: "iml-exec",
                                      level: outcome.ok ? .ok : .fail,
                                      label: "IML EXEC", value: outcome.summary)
            }
        }
        if UserDefaults.standard.bool(forKey: "NRDeviceSelfTest") {
            let outcome = NetRunnerDeviceAwarenessSelfTest.run()
            result.append(.init(id: "device",
                                level: outcome.ok ? .ok : .fail,
                                label: "DEVICE", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRAgentSelfTest") {
            let outcome = NetRunnerAgentDelegationSelfTest.run()
            result.append(.init(id: "agent",
                                level: outcome.ok ? .ok : .fail,
                                label: "AGENT", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRControlSelfTest") {
            let outcome = NetRunnerControlPolicySelfTest.run()
            result.append(.init(id: "control",
                                level: outcome.ok ? .ok : .fail,
                                label: "CONTROL", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRAutomationsSelfTest") {
            let outcome = NetRunnerAutomationsSelfTest.run()
            result.append(.init(id: "auto",
                                level: outcome.ok ? .ok : .fail,
                                label: "AUTO", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRIMLConformanceSelfTest") {
            let outcome = NetRunnerIMLConformanceSelfTest.run()
            result.append(.init(id: "iml-conf",
                                level: outcome.ok ? .ok : .fail,
                                label: "IML CONF", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRQuickhackCyberdeckSelfTest") {
            let outcome = NetRunnerQuickhackCyberdeckSelfTest.run()
            result.append(.init(id: "qhcd",
                                level: outcome.ok ? .ok : .fail,
                                label: "QHCD", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRTOFUSelfTest") {
            let outcome = NetRunnerKnownHostsTOFUSelfTest.run()
            result.append(.init(id: "tofu",
                                level: outcome.ok ? .ok : .fail,
                                label: "TOFU", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRIMLCanonicalSelfTest") {
            let outcome = NetRunnerIMLCanonicalSelfTest.run()
            result.append(.init(id: "jcs",
                                level: outcome.ok ? .ok : .fail,
                                label: "JCS", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRTOTPSelfTest") {
            let outcome = NetRunnerTOTPSelfTest.run()
            result.append(.init(id: "totp",
                                level: outcome.ok ? .ok : .fail,
                                label: "TOTP", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRLedgerSelfTest") {
            let outcome = NetRunnerAutonomyLedgerSelfTest.run()
            result.append(.init(id: "ledger",
                                level: outcome.ok ? .ok : .fail,
                                label: "LEDGER", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRRemoteModelSelfTest") {
            let outcome = NetRunnerRemoteModelSelfTest.run()
            result.append(.init(id: "remote",
                                level: outcome.ok ? .ok : .fail,
                                label: "REMOTE", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRVoiceSelfTest") {
            let outcome = NetRunnerVoiceSessionSelfTest.run()
            result.append(.init(id: "voice",
                                level: outcome.ok ? .ok : .fail,
                                label: "VOICE", value: outcome.summary))
        }
        if UserDefaults.standard.bool(forKey: "NRArcDelegationSelfTest") {
            let outcome = NetRunnerArcDelegationSelfTest.run()
            result.append(.init(id: "aip",
                                level: outcome.ok ? .ok : .fail,
                                label: "AIP", value: outcome.summary))
        }
        #endif

        lines = result

        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let line: LockStatusLine
            if path.status == .requiresConnection {
                line = .init(id: "net", level: .wait, label: "NETWORK", value: "CONNECTION REQUIRED")
            } else if path.status != .satisfied {
                line = .init(id: "net", level: .info, label: "NETWORK", value: "NO ACTIVE PATH")
            } else if path.usesInterfaceType(.wifi) {
                line = .init(id: "net", level: .ok, label: "NETWORK", value: "WI-FI LINK")
            } else if path.usesInterfaceType(.cellular) {
                line = .init(id: "net", level: .ok, label: "NETWORK", value: "CELLULAR LINK")
            } else {
                line = .init(id: "net", level: .ok, label: "NETWORK", value: "WIRED/OTHER LINK")
            }
            let reachable = path.status == .satisfied
            Task { @MainActor in self?.networkLine = line; self?.updateProfileLine(networkReachable: reachable) }
        }
        monitor.start(queue: DispatchQueue(label: "netrunner.lock.path"))
        self.monitor = monitor
    }

    func refreshModelStatus() {
        guard let index = lines.firstIndex(where: { $0.id == "model" }) else { return }
        let status = modelStatus()
        guard lines[index].value != status.value else { return }
        lines[index] = status
    }

    private func modelStatus() -> LockStatusLine {
        if let model = ModelDescriptor.allModels.first(where: { LiteRTModelStore.localArtifactPath(for: $0) != nil }) {
            return .init(id: "model", level: .ok, label: "MODEL", value: model.displayName.uppercased() + " ON DISK")
        }
        return .init(id: "model", level: .warn, label: "MODEL", value: "LOCAL MODEL UNAVAILABLE")
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }

    // Pillar: operating-profile selection — wire the hardened NetRunnerPowerProfile core to live
    // device signals (thermal/battery/LPM/network) and surface the result. The signals here are
    // simulator-available; the remote-desktop stream-cap consumer (ScreenStreamParameters) is
    // hardware-gated and remains outstanding.
    private func deviceConditions(networkReachable: Bool) -> DeviceConditions {
        let thermal: ThermalState
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .fair
        }
        return DeviceConditions(
            batteryFraction: Double(max(0, UIDevice.current.batteryLevel)),
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermal: thermal, networkReachable: networkReachable,
            pocketed: false, userInteracting: true)
    }

    private func profileLine(networkReachable: Bool) -> LockStatusLine {
        let profile = NetRunnerPowerProfile.profile(for: deviceConditions(networkReachable: networkReachable))
        let level: LockStatusLine.Level
        let value: String
        switch profile {
        case .performance: level = .ok;   value = "PERFORMANCE"
        case .balanced:    level = .ok;   value = "BALANCED"
        case .efficiency:  level = .warn; value = "EFFICIENCY"
        case .pocket:      level = .info; value = "POCKET"
        case .offline:     level = .warn; value = "OFFLINE"
        }
        return .init(id: "profile", level: level, label: "OPERATING PROFILE", value: value)
    }

    private func updateProfileLine(networkReachable: Bool) {
        let line = profileLine(networkReachable: networkReachable)
        if let i = lines.firstIndex(where: { $0.id == "profile" }) { lines[i] = line }
    }

    static func ago(_ date: Date) -> String {
        let s = max(0, Int(Date().timeIntervalSince(date)))
        if s < 60 { return "\(s)S AGO" }
        if s < 3600 { return "\(s / 60)M AGO" }
        if s < 86_400 { return "\(s / 3600)H \((s % 3600) / 60)M AGO" }
        return "\(s / 86_400)D AGO"
    }
}

struct NetRunnerLockTerminal: View {
    @ObservedObject var lock: StellaAppLock
    var interactive: Bool

    @Environment(\.dynamicTypeSize) private var textSize
    @StateObject private var probe = LockTerminalProbe()

    private var allLines: [LockStatusLine] {
        var l = probe.lines
        if !l.isEmpty { l.insert(probe.networkLine, at: min(1, l.count)) }
        return l
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            rule.padding(.vertical, 14)

            ScrollView {
                if textSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 18) {
                        if !lock.message.isEmpty {
                            authenticationMessage(font: .system(.caption, design: .monospaced))
                        }
                        statusRows
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                        statusRows
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Spacer(minLength: 24)

            rule.padding(.bottom, 16)
            HStack(spacing: 0) {
                Text(lock.authenticating ? "verifying operator" : "awaiting operator")
                    .foregroundStyle(Theme.textSecondary)
                Text("_").foregroundStyle(Theme.accent).accessibilityHidden(true)
            }
            .font(Theme.mono(13))
            .padding(.bottom, 14)

            if !textSize.isAccessibilitySize && !lock.message.isEmpty {
                authenticationMessage(font: Theme.mono(11))
                    .padding(.bottom, 12)
            }

            Button {
                Task { await lock.unlock() }
            } label: {
                HStack {
                    Image(systemName: lock.symbol)
                        .font(.system(size: 17, weight: .regular))
                    if textSize.isAccessibilitySize {
                        Text("UNLOCK").font(.system(.caption, design: .monospaced).weight(.semibold))
                        Spacer(minLength: 0)
                    } else {
                        Text("AUTHENTICATE")
                            .font(Theme.mono(14, weight: .semibold)).tracking(3)
                        Spacer()
                        Text(lock.method.uppercased())
                            .font(Theme.mono(10, weight: .medium)).tracking(1.5)
                            .foregroundStyle(Theme.accent.opacity(0.7))
                    }
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 18)
                .frame(minHeight: 54)
                .background(Theme.accent.opacity(0.08))
                .overlay(Rectangle().strokeBorder(Theme.accent.opacity(0.85), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(lock.authenticating || !interactive)
            .opacity(lock.authenticating ? 0.5 : 1)
            .accessibilityLabel("Authenticate with \(lock.method)")
            .accessibilityIdentifier("lock.authenticate")

            NetRunnerAttributionFooter()
                .padding(.top, 14)
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg.ignoresSafeArea())
        .task(id: interactive) {
            guard interactive else { return }
            probe.start()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                probe.refreshModelStatus()
            }
        }
        .onDisappear { probe.stop() }
    }

    private func authenticationMessage(font: Font) -> some View {
        Text("[FAIL] " + lock.message)
            .font(font)
            .foregroundStyle(Theme.accent)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            HStack(spacing: 2) {
                Text("NETRUNNER").foregroundStyle(Theme.textPrimary)
                Text("_").foregroundStyle(Theme.accent).accessibilityHidden(true)
            }
            .font(Theme.mono(17, weight: .bold)).tracking(3)
            Spacer()
            HStack(spacing: 6) {
                Rectangle().fill(Theme.accent).frame(width: 6, height: 6)
                Text("LOCKED").font(Theme.mono(11, weight: .semibold)).tracking(2)
                    .foregroundStyle(Theme.accent)
            }
        }
    }

    private var rule: some View {
        Rectangle().fill(Theme.border).frame(height: 1)
    }

    @ViewBuilder private var statusRows: some View {
        ForEach(allLines.filter { !$0.isPreUnlockFeed }) { statusRow($0) }
        let feeds = allLines.filter(\.isPreUnlockFeed)
        if !feeds.isEmpty {
            feedHeading.gridCellColumns(2)
            ForEach(feeds) { statusRow($0) }
        }
    }

    private var feedHeading: some View {
        Text("LOCK-SCREEN FEED")
            .font(.system(.caption2, design: .monospaced).weight(.semibold))
            .foregroundStyle(Theme.textSecondary)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func statusRow(_ line: LockStatusLine) -> some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 5) { statusTexts(line) }
                .font(.system(.footnote, design: .monospaced))
                .accessibilityElement(children: .combine)
        } else {
            GridRow(alignment: .top) { statusTexts(line) }
                .font(.system(.footnote, design: .monospaced))
                .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func statusTexts(_ line: LockStatusLine) -> some View {
        Text(line.label)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        Text(line.value)
            .foregroundStyle(color(for: line.level))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func color(for level: LockStatusLine.Level) -> Color {
        switch level {
        case .ok: return Theme.textPrimary
        // A warning and a failure are states, not text and not brand: amber and red.
        case .warn: return NRState.warning.color
        case .fail: return NRState.failed.color
        case .wait: return Theme.textSecondary
        case .info: return Theme.textSecondary
        }
    }
}

/// Attribution Information required by Exhibit B of the CPAL-1.0 license that covers
/// NetRunner's original files (LICENSES/CPAL-1.0.txt). Section 14 requires a prominent display
/// when the app launches or a session starts, so it sits on the lock screen, which appears at
/// every launch and every return from the background. Keep it identical to Exhibit B;
/// Scripts/netrunner_license_map.py checks it. PhoneClaw is credited alongside.
enum NetRunnerAttribution {
    static let phrase = "NetRunner — Developed by R. Quincy Jones."
    static let copyright = "Copyright (c) 2026 R. Quincy Jones"
    static let url = "https://github.com/CoinClubQuincy/Netrunner"
    static let upstream = "Based on PhoneClaw by kellyvv (Apache-2.0)"
}

struct NetRunnerAttributionFooter: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(NetRunnerAttribution.phrase)
                .foregroundStyle(Theme.textPrimary)
            Text(NetRunnerAttribution.copyright + " · CPAL-1.0")
            Text(NetRunnerAttribution.url)
            Text(NetRunnerAttribution.upstream)
        }
        .font(Theme.mono(10))
        .foregroundStyle(Theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("netrunner.attribution")
    }
}
