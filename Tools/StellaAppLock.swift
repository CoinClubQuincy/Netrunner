import Foundation
import SwiftUI
import LocalAuthentication
import UIKit
import ActivityKit

// Process-local authorization: no persisted unlock flag and no biometric data.
@MainActor
final class StellaAppLock: ObservableObject {
    static let shared = StellaAppLock()
    @Published private(set) var unlocked = false
    @Published private(set) var authenticating = false
    @Published private(set) var message = ""
    @Published private(set) var method = NetRunnerBiometricModality.currentName
    @Published private(set) var symbol = NetRunnerBiometricModality.symbol(for: NetRunnerBiometricModality.current())
    private var context: LAContext?
    private var attempt: UUID?
    private var session: UUID?
    private let privacyTag = 7309182
    private init() {}

    func inspect() {
        let ctx = LAContext()
        var error: NSError?
        let available = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        // Detect the modality from the hardware; never assume Face ID (the Duo is Touch ID).
        method = NetRunnerBiometricModality.name(for: ctx.biometryType)
        symbol = NetRunnerBiometricModality.symbol(for: ctx.biometryType)
        if !available { message = "Enable or restore \(method) in iOS Settings, then retry. NetRunner requires enrolled biometrics." }
        else if !authenticating { message = "" }
    }

    /// A fresh biometric check (Touch ID or Face ID, as the device has) for one authorization
    /// (e.g. a build grant). Never reuses the
    /// unlock: reuse duration 0. The test unlock does not apply here.
    static func confirmWithBiometrics(_ reason: String) async -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        // Test-only consequential-action grant for simulator integration journeys that cannot
        // drive the GUI Face ID enrollment (launch argument -NRTestBiometricConfirm YES). Mirrors
        // the -NRTestUnlock affordance in unlock(): compiled out of every release and device build,
        // so the shipping biometric gate on real hardware is unchanged. Owner-approved 2026-12-18
        // to unblock in-sim verification of auth-handoff resume and cross-object import.
        if UserDefaults.standard.bool(forKey: "NRTestBiometricConfirm") {
            NRPerf.mark("faceid.test_confirm")
            return true
        }
        #endif
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        ctx.touchIDAuthenticationAllowableReuseDuration = 0
        var error: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return false }
        NRPerf.mark("faceid.authorize.prompt")
        let ok = (try? await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)) ?? false
        NRPerf.mark("faceid.authorize", "ok=\(ok)", since: "faceid.authorize.prompt")
        return ok
    }

    func unlock() async {
        guard !unlocked, !authenticating, UIApplication.shared.applicationState == .active else { return }
        #if DEBUG && targetEnvironment(simulator)
        // Test-only unlock for simulator journeys that don't certify Face ID (launch argument
        // -NRTestUnlock YES). Compiled out of every release and device build. Journey 1 keeps
        // the real (simulated) Face ID path, which is its own checkpoint.
        if UserDefaults.standard.bool(forKey: "NRTestUnlock") {
            unlocked = true
            session = UUID()
            NRPerf.mark("faceid.test_unlock")
            return
        }
        #endif
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        ctx.touchIDAuthenticationAllowableReuseDuration = 0
        var error: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            inspect()
            return
        }
        let id = UUID()
        attempt = id
        context = ctx
        authenticating = true
        message = ""
        do {
            NRPerf.mark("faceid.prompt")
            let accepted = try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                       localizedReason: "Unlock Stella and your NetRunner tools.")
            guard attempt == id else { return }
            // Authentication can temporarily make the app inactive. Never accept
            // a success delivered after the app entered the background.
            unlocked = accepted && UIApplication.shared.applicationState != .background
            session = unlocked ? UUID() : nil
            if unlocked { NRPerf.mark("faceid.unlocked", since: "faceid.prompt") }
            if !unlocked { message = "Authentication was not completed." }
        } catch {
            guard attempt == id else { return }
            unlocked = false
            session = nil
            message = "Authentication not completed. Retry with \(method). If locked out, restore biometrics using iOS Settings."
        }
        if attempt == id {
            attempt = nil
            context = nil
            authenticating = false
        }
    }

    func lock() {
        attempt = nil
        context?.invalidate()
        context = nil
        authenticating = false
        unlocked = false
        session = nil
        NotificationCenter.default.post(name: Notification.Name("NetRunnerInferenceSessionRevoked"), object: nil)
        message = ""
        // Deep links/shortcuts may open the app but cannot queue microphone actions
        // across a locked session.
        _ = LiveLaunchRequestStore.consumeLiveLandLaunchRequest()
        _ = LiveLaunchRequestStore.consumeVoiceLaunchRequest()
        NRIntentRequests.shared.clear()   // App Intent requests (workspace, Ask Stella draft)
        LiveLandBackgroundContinuation.shared.end(success: false)
        StellaArcDiscovery.shared.cancel()
        StellaBLEReader.shared.cancel()
        StellaCommunicationPresenter.shared.dismissOnLock()
        StellaHome.shared.clear()
        StellaNFCReader.shared.clear()
        StellaOAuthSession.shared.cancel()
        NetRunnerRunStore.shared.stopAllAutomatic()
        NetRunnerAgentSessionStore.shared.stopAll()
        Task {
            for activity in Activity<LiveLandActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    // A UIKit shield also covers presented sheets before iOS takes a snapshot.
    func shieldWindows(_ covered: Bool) {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                if covered {
                    if window.viewWithTag(privacyTag) == nil {
                        let cover = UIView(frame: window.bounds)
                        cover.tag = privacyTag
                        cover.backgroundColor = UIColor(red: 8/255, green: 9/255, blue: 11/255, alpha: 1)
                        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                        cover.accessibilityLabel = "NetRunner privacy screen"
                        cover.isAccessibilityElement = true
                        window.addSubview(cover)
                    }
                } else { window.viewWithTag(privacyTag)?.removeFromSuperview() }
            }
        }
    }

    static func sessionTicket() throws -> UUID {
        guard shared.unlocked, UIApplication.shared.applicationState == .active,
              let ticket = shared.session else {
            throw NSError(domain: "StellaAuthentication", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Unlock NetRunner with \(NetRunnerBiometricModality.currentName) before using tools."])
        }
        return ticket
    }

    static func validateTicket(_ ticket: UUID) throws {
        guard shared.unlocked, shared.session == ticket, UIApplication.shared.applicationState != .background else {
            throw NSError(domain: "StellaAuthentication", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "The authenticated session ended. Any in-flight result is no longer available in this session. Check external effects separately."])
        }
    }

    static func requireUnlocked() async throws {
        let allowed = (try? sessionTicket()) != nil
        guard allowed else {
            throw NSError(domain: "StellaAuthentication", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Unlock NetRunner with \(NetRunnerBiometricModality.currentName) before using tools."])
        }
    }
}

@MainActor
struct StellaLockedRoot: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var lock = StellaAppLock.shared

    var body: some View {
        ZStack {
            if lock.unlocked {
                NetRunnerUnlockedRoot()
                    .allowsHitTesting(phase == .active)
                    .accessibilityHidden(phase != .active)
            } else {
                NetRunnerLockTerminal(lock: lock, interactive: phase == .active)
                    #if DEBUG
                    .task { await NRSnapshotTour.captureLockIfRequested() }
                    #endif
            }
            if phase != .active {
                Theme.bg.ignoresSafeArea()
                    .overlay(Text("NETRUNNER_").font(Theme.mono(15, weight: .bold)).tracking(3)
                        .foregroundStyle(Theme.accent))
                    .accessibilityLabel("NetRunner privacy screen")
            }
        }
        .onAppear {
            lock.inspect()
            #if DEBUG && targetEnvironment(simulator)
            // Measurements without XCUITest attached (-NRTestUnlock YES -NRAutoUnlock YES).
            if UserDefaults.standard.bool(forKey: "NRAutoUnlock") {
                Task { try? await Task.sleep(nanoseconds: 800_000_000); await lock.unlock() }
            }
            #endif
        }
        .onChange(of: lock.unlocked) { _, unlocked in
            if unlocked {
                let d = UserDefaults.standard
                if let prior = d.object(forKey: LockTerminalProbe.lastUnlockKey) { d.set(prior, forKey: "netrunner.lock.previousUnlockAt") }
                d.set(Date(), forKey: LockTerminalProbe.lastUnlockKey)
            }
        }
        .onChange(of: phase) { _, value in
            if value == .background { lock.lock() }
            if value == .active && !lock.unlocked { lock.inspect() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            lock.shieldWindows(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            lock.shieldWindows(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            lock.lock()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            lock.lock()
        }
        .onOpenURL { _ in
            if !lock.unlocked {
                _ = LiveLaunchRequestStore.consumeLiveLandLaunchRequest()
                _ = LiveLaunchRequestStore.consumeVoiceLaunchRequest()
            }
        }
    }
}
