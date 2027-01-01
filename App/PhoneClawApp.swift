import SwiftUI
import Security
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        NRFreshInstall.clearKeychainIfReinstalled(protectedDataAvailable: application.isProtectedDataAvailable)
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BackgroundDownloadSession.shared.setBackgroundCompletionHandler(
            identifier: identifier,
            completionHandler: completionHandler
        )
    }
}

@main
struct PhoneClawApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // ⚠️ CRITICAL: LiteRTBootstrap MUST be the first call.
        // LiteRT's accelerator registry is a process-level singleton that seals
        // on the first litert_lm_engine_create(). GPU Metal accelerator must be
        // registered before that happens, otherwise GPU engines can never be
        // created in this process. See Docs/RUNTIME_ARCHITECTURE_PLAN.md §VI.
        NRPerf.mark("app.init")
        #if DEBUG && targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "NRResetQuickhacks") {
            Task { await StellaPlanStore.shared.resetQuickhacksForSimulatorTests() }
        }
        #endif
        LiteRTBootstrap.bootstrap()
        LiveLandBackgroundContinuation.shared.register()

        #if DEBUG
        AudioBypassTest.runIfRequested()
        #endif
    }
    var body: some Scene {
        WindowGroup {
            StellaLockedRoot()
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .background(Theme.bg.ignoresSafeArea())
        }
    }
}

/// iOS keeps an app's Keychain items after the app is deleted. A fresh install (no marker and
/// none of the app's folders) therefore removes every item this app can reach, so keys from an
/// earlier installation (account keys, paired-device credentials, the Secure Enclave handle)
/// never come back. An update from a build without the marker finds the app's folders and only
/// sets the marker. Nothing happens before first unlock, when the marker cannot be read.
enum NRFreshInstall {
    static let markerKey = "nr.install.keychain-scope.v1"

    static func clearKeychainIfReinstalled(protectedDataAvailable: Bool) {
        guard protectedDataAvailable else { return }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: markerKey) else { return }
        if !hasEarlierData() {
            for itemClass in [kSecClassGenericPassword, kSecClassInternetPassword, kSecClassKey, kSecClassCertificate, kSecClassIdentity] {
                SecItemDelete([kSecClass as String: itemClass] as CFDictionary)
            }
        }
        defaults.set(true, forKey: markerKey)
    }

    private static func hasEarlierData() -> Bool {
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return true }
        let known = [NetRunnerKeyService.defaultDirectory(), support.appendingPathComponent("PhoneClaw"),
                     support.appendingPathComponent("StellaAuthority"), support.appendingPathComponent("NetRunnerAgentSessions")]
        return known.contains { $0.map { fm.fileExists(atPath: $0.path) } ?? false }
    }
}
