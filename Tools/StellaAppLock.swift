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
    @Published private(set) var method = "Biometrics"
    private var context: LAContext?
    private var attempt: UUID?
    private var session: UUID?
    private let privacyTag = 7309182
    private init() {}

    func inspect() {
        let ctx = LAContext()
        var error: NSError?
        let available = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch ctx.biometryType {
        case .faceID: method = "Face ID"
        case .touchID: method = "Touch ID"
        default: method = "Biometrics"
        }
        if !available { message = "Enable or restore Face ID or Touch ID in iOS Settings, then retry. NetRunner requires enrolled biometrics." }
        else if !authenticating { message = "" }
    }

    func unlock() async {
        guard !unlocked, !authenticating, UIApplication.shared.applicationState == .active else { return }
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
            let accepted = try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                       localizedReason: "Unlock Stella and your NetRunner tools.")
            guard attempt == id else { return }
            // Authentication can temporarily make the app inactive. Never accept
            // a success delivered after the app entered the background.
            unlocked = accepted && UIApplication.shared.applicationState != .background
            session = unlocked ? UUID() : nil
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
        message = ""
        // Deep links/shortcuts may open the app but cannot queue microphone actions
        // across a locked session.
        _ = LiveLaunchRequestStore.consumeLiveLandLaunchRequest()
        _ = LiveLaunchRequestStore.consumeVoiceLaunchRequest()
        LiveLandBackgroundContinuation.shared.end(success: false)
        StellaArcDiscovery.shared.cancel()
        StellaBLEReader.shared.cancel()
        StellaCommunicationPresenter.shared.dismissOnLock()
        StellaHome.shared.clear()
        StellaNFCReader.shared.clear()
        StellaOAuthSession.shared.cancel()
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
                        cover.backgroundColor = .systemBackground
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
                          userInfo: [NSLocalizedDescriptionKey: "Unlock NetRunner with Face ID or Touch ID before using tools."])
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
                          userInfo: [NSLocalizedDescriptionKey: "Unlock NetRunner with Face ID or Touch ID before using tools."])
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
                ContentView()
                    .allowsHitTesting(phase == .active)
                    .accessibilityHidden(phase != .active)
            } else {
                VStack(spacing: 18) {
                    Image(systemName: "lock.shield").font(.system(size: 52))
                        .accessibilityHidden(true)
                    Text("NetRunner").font(.largeTitle.bold())
                    Text("Stella is locked").font(.headline)
                    Text("Authenticate to access local intelligence, private data and connected tools.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button {
                        Task { await lock.unlock() }
                    } label: {
                        Label("Unlock with " + lock.method,
                              systemImage: lock.method == "Touch ID" ? "touchid" : "faceid")
                    }.buttonStyle(.borderedProminent).disabled(lock.authenticating || phase != .active)
                    if lock.authenticating { ProgressView() }
                    if !lock.message.isEmpty {
                        Text(lock.message).font(.caption).multilineTextAlignment(.center)
                    }
                }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemBackground))
            }
            if phase != .active {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                    .overlay(Image(systemName: "lock.shield").font(.largeTitle))
                    .accessibilityLabel("NetRunner privacy screen")
            }
        }
        .onAppear { lock.inspect() }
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
