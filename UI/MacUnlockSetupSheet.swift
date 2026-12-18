import SwiftUI

// MARK: - Mac unlock setup (sealed pairing + enrollment)
//
// Lights up the whole sealed stack for a Mac that is paired for Claude Code sessions: it runs the
// HPKE comparison-code pairing (GatewayPairingCoordinator → GatewayCredentialVault), then enrolls
// biometric unlock (owner enters the Mac password ONCE → DeviceMacUnlock.enroll, which stores the
// phone key biometric-gated and sends the Mac its encrypted blob). After this, sealed inference and
// `stella-mac-unlock` can actually run for this Mac.
//
// Security: the comparison code is the man-in-the-middle defense — the owner confirms the phone's
// code matches the Mac's before approving on the Mac. The Mac password is entered in a SecureField,
// consumed by enrollment, never logged or shown to Stella/agents. The biometric match, the live
// sends and the Mac-side typing are hardware-gated; physical acceptance remains outstanding.
// ⚠️ iOS UI — verify with Xcode ⌘R on device; cannot be functionally verified on this machine.

struct MacUnlockSetupSheet: View {
    @Bindable var engine: AgentEngine
    let macID: String
    let macName: String
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case intro, starting, compare(code: String), needPassword, enrolling, done, failed(String)
    }
    @State private var phase: Phase = .intro
    @State private var password: String = ""

    var body: some View {
        ZStack(alignment: .top) {
            Theme.bg.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 20) {
                header
                content
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
        }
    }

    private var header: some View {
        ZStack {
            Text("Mac Unlock").font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.textSecondary).opacity(0.72)
            HStack {
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.textSecondary).opacity(0.7).padding(8).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(.top, 10).padding(.bottom, 6)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .intro:
            line("Set up secure unlock for \(macName). Your Mac will show a code to confirm, then you'll enter its password once.")
            primaryButton("Begin") { start() }
        case .starting:
            progress("Reaching \(macName)…")
        case .compare(let code):
            line("Confirm this code matches the one on your Mac, then approve there:")
            Text(code)
                .font(.system(size: 34, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.textPrimary).tracking(6).padding(.vertical, 4)
            progress("Waiting for approval on \(macName)…")
        case .needPassword:
            line("Paired securely. Enter your \(macName) login password once — it is stored encrypted on the Mac and never shown to Stella.")
            SecureField("Mac password", text: $password)
                .textFieldStyle(.plain)
                .padding(.vertical, 10)
                .overlay(Rectangle().fill(Theme.borderSubtle).frame(height: 1).opacity(0.9), alignment: .bottom)
            primaryButton("Enroll") { enroll() }.disabled(password.isEmpty)
        case .enrolling:
            progress("Enrolling…")
        case .done:
            line("Unlock is set up. Ask Stella to unlock \(macName) and approve with \(NetRunnerBiometricModality.currentName).")
            primaryButton("Done") { dismiss() }
        case .failed(let message):
            line(message)
            primaryButton("Try again") { phase = .intro }
        }
    }

    // MARK: Steps

    private func start() {
        phase = .starting
        Task {
            guard let binding = engine.lan.bindings.binding(macID: macID),
                  let root = await engine.lan.liveRoot(for: binding) else {
                phase = .failed("\(macName) is not reachable on your network. Make sure it's awake and on the same Wi‑Fi."); return
            }
            do {
                let deviceName = await currentDeviceName()
                let pairing = try await GatewayPairingCoordinator.begin(root: root, deviceName: deviceName)
                phase = .compare(code: pairing.code)
                _ = try await GatewayPairingCoordinator.complete(pairing)  // blocks until approved on the Mac
                phase = .needPassword
            } catch {
                phase = .failed("Secure pairing failed: \(error.localizedDescription)")
            }
        }
    }

    private func enroll() {
        let secret = Data(password.utf8)
        password = ""   // drop the plaintext from view state immediately
        phase = .enrolling
        Task {
            do {
                try await DeviceMacUnlock.live().enroll(password: secret, macID: macID)
                phase = .done
            } catch {
                phase = .failed("Enrollment failed: \(error.localizedDescription)")
            }
        }
    }

    private func currentDeviceName() async -> String {
        #if canImport(UIKit)
        return await MainActor.run { UIDevice.current.name }
        #else
        return ProcessInfo.processInfo.hostName
        #endif
    }

    // MARK: Pieces

    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: 15)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).tint(Theme.textTertiary)
            Text(text).font(.system(size: 14)).foregroundStyle(Theme.textSecondary)
        }
    }

    private func primaryButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.textPrimary)
                .padding(.vertical, 12).frame(maxWidth: .infinity)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.borderSubtle, lineWidth: 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

#if canImport(UIKit)
import UIKit
#endif
