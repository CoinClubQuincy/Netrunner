import Foundation

// App wiring for DeviceMacUnlock. Kept apart from DeviceMacUnlock.swift (which stays dependency-
// light and standalone-testable) because resolving the live gateway root pulls in LAN discovery /
// model-catalog types. This factory is compiled only by the app target.

extension DeviceMacUnlock {
    /// The device service wired for the running app: the phone key lives in the Secure Enclave with
    /// `.biometry` access (a fresh biometric match on every read, invalidated by re-enrolment), and
    /// the live gateway root is resolved from the paired Mac's binding over LAN discovery.
    static func live() -> DeviceMacUnlock {
        DeviceMacUnlock(custodian: KeychainBiometricCustodian(), rootFor: { macID in
            guard let binding = BindingStore().binding(macID: macID) else { return nil }
            return await LANConnectionManager().liveRoot(for: binding)
        })
    }
}
