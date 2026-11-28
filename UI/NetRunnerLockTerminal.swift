import Foundation
import Network
import SwiftUI
import UIKit

// MARK: - NetRunner lock terminal
//
// Pre-authentication screen styled as a secure cyberdeck boot terminal.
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
}

@MainActor
final class LockTerminalProbe: ObservableObject {
    @Published private(set) var lines: [LockStatusLine] = []
    @Published private(set) var networkLine = LockStatusLine(id: "net", level: .wait, label: "NETWORK", value: "PROBING")
    private var monitor: NWPathMonitor?

    static let lastUnlockKey = "netrunner.lock.lastUnlockAt"

    func start(biometryMethod: String, biometryMessage: String) {
        var result: [LockStatusLine] = []

        let modelURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent("gemma-4-E2B-it.litertlm")
        if FileManager.default.fileExists(atPath: modelURL.path) {
            result.append(.init(id: "model", level: .ok, label: "LOCAL RUNTIME", value: "GEMMA 4 E2B ON DISK"))
        } else {
            result.append(.init(id: "model", level: .warn, label: "LOCAL RUNTIME", value: "MODEL NOT INSTALLED"))
        }

        result.append(.init(
            id: "bio",
            level: biometryMessage.isEmpty ? .ok : .fail,
            label: "AUTH GATE",
            value: biometryMessage.isEmpty ? biometryMethod.uppercased() + " ARMED" : "BIOMETRICS UNAVAILABLE"
        ))

        if let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = values.volumeAvailableCapacityForImportantUsage {
            let gb = Double(free) / 1_000_000_000
            result.append(.init(id: "disk", level: gb < 5 ? .warn : .ok, label: "STORAGE",
                                value: String(format: "%.1f GB FREE", gb)))
        }

        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryLevel
        if battery >= 0 {
            let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
            result.append(.init(id: "pwr", level: battery < 0.2 && !charging ? .warn : .ok, label: "POWER",
                                value: "\(Int(battery * 100))%" + (charging ? " CHARGING" : "")))
        }

        if let last = UserDefaults.standard.object(forKey: Self.lastUnlockKey) as? Date {
            result.append(.init(id: "last", level: .info, label: "LAST SESSION", value: Self.ago(last)))
        } else {
            result.append(.init(id: "last", level: .info, label: "LAST SESSION", value: "FIRST BOOT"))
        }

        result.append(.init(id: "arc", level: .info, label: "ARC LINK", value: "STATUS AFTER AUTH"))
        result.append(.init(id: "feed", level: .info, label: "OPERATOR FEED", value: "NO FEED INSTALLED"))
        lines = result

        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let line: LockStatusLine
            if path.status != .satisfied {
                line = .init(id: "net", level: .info, label: "NETWORK", value: "OFFLINE · AIR-GAPPED")
            } else if path.usesInterfaceType(.wifi) {
                line = .init(id: "net", level: .ok, label: "NETWORK", value: "WI-FI LINK")
            } else if path.usesInterfaceType(.cellular) {
                line = .init(id: "net", level: .ok, label: "NETWORK", value: "CELLULAR LINK")
            } else {
                line = .init(id: "net", level: .ok, label: "NETWORK", value: "WIRED/OTHER LINK")
            }
            Task { @MainActor in self?.networkLine = line }
        }
        monitor.start(queue: DispatchQueue(label: "netrunner.lock.path"))
        self.monitor = monitor
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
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

    @StateObject private var probe = LockTerminalProbe()
    @State private var revealed = 0
    @State private var cursorOn = true
    @State private var bootStamp = Date()

    private var allLines: [LockStatusLine] {
        var l = probe.lines
        if !l.isEmpty { l.insert(probe.networkLine, at: min(1, l.count)) }
        return l
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            rule.padding(.vertical, 14)

            Text("SYSTEM CHECK · \(Self.clock(bootStamp))")
                .font(Theme.mono(10, weight: .medium)).tracking(1.5)
                .foregroundStyle(Theme.textTertiary)
                .padding(.bottom, 10)

            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(allLines.enumerated()), id: \.element.id) { index, line in
                    if index < revealed { statusRow(line).transition(.opacity) }
                }
            }

            Spacer(minLength: 24)

            rule.padding(.bottom, 16)
            HStack(spacing: 0) {
                Text(lock.authenticating ? "verifying operator" : "awaiting operator")
                    .foregroundStyle(Theme.textSecondary)
                Text("_").foregroundStyle(Theme.accent).opacity(cursorOn ? 1 : 0)
            }
            .font(Theme.mono(13))
            .padding(.bottom, 14)

            if !lock.message.isEmpty {
                Text("[FAIL] " + lock.message)
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
            }

            Button {
                Task { await lock.unlock() }
            } label: {
                HStack {
                    Image(systemName: lock.method == "Touch ID" ? "touchid" : "faceid")
                        .font(.system(size: 17, weight: .regular))
                    Text("AUTHENTICATE")
                        .font(Theme.mono(14, weight: .semibold)).tracking(3)
                    Spacer()
                    Text(lock.method.uppercased())
                        .font(Theme.mono(10, weight: .medium)).tracking(1.5)
                        .foregroundStyle(Theme.accent.opacity(0.7))
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 18)
                .frame(height: 54)
                .background(Theme.accent.opacity(0.08))
                .overlay(Rectangle().strokeBorder(Theme.accent.opacity(0.85), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(lock.authenticating || !interactive)
            .opacity(lock.authenticating ? 0.5 : 1)
            .accessibilityLabel("Authenticate with \(lock.method)")

            Text("HUMAN NODE // STELLA LOCAL HARNESS")
                .font(Theme.mono(9, weight: .medium)).tracking(1.5)
                .foregroundStyle(Theme.textTertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 14)
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg.ignoresSafeArea())
        .overlay(scanlines.allowsHitTesting(false).ignoresSafeArea())
        .task {
            bootStamp = Date()
            probe.start(biometryMethod: lock.method, biometryMessage: lock.message)
            revealed = 0
            for i in 1...12 {
                try? await Task.sleep(nanoseconds: 90_000_000)
                withAnimation(.easeOut(duration: 0.12)) { revealed = i }
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 530_000_000)
                cursorOn.toggle()
            }
        }
        .onDisappear { probe.stop() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            HStack(spacing: 2) {
                Text("NETRUNNER").foregroundStyle(Theme.textPrimary)
                Text("_").foregroundStyle(Theme.accent).opacity(cursorOn ? 1 : 0.15)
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

    private func statusRow(_ line: LockStatusLine) -> some View {
        HStack(spacing: 10) {
            Text("[\(line.level.rawValue)]")
                .foregroundStyle(color(for: line.level))
            Text(line.label)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 118, alignment: .leading)
            Text(line.value)
                .foregroundStyle(line.level == .info ? Theme.textTertiary : Theme.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(Theme.mono(12))
        .accessibilityElement(children: .combine)
    }

    private func color(for level: LockStatusLine.Level) -> Color {
        switch level {
        case .ok: return Theme.accentGreen
        case .warn: return Color(hex: "F5B83D")
        case .fail: return Theme.accent
        case .wait: return Theme.cyan
        case .info: return Theme.textTertiary
        }
    }

    private var scanlines: some View {
        Canvas { ctx, size in
            var y: CGFloat = 0
            while y < size.height {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                         with: .color(.white.opacity(0.018)))
                y += 3
            }
        }
    }

    private static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: d)
    }
}
