import Foundation
import SwiftUI

// NetRunner Terminus pillar — persistent known-hosts (TOFU pins across sessions).
//
// KnownHostsStore (Tools/NetRunnerSSHHosts.swift) is the pure, fail-closed verdict logic. This is
// its durable home: the pinned fingerprints are encoded to JSON in UserDefaults so a host trusted
// once stays trusted on later connects and across app launches, and a later key CHANGE is a hard
// mismatch — never a silent re-trust. A first-use fingerprint is pinned only after explicit owner
// confirmation (confirmFirstUse), mirroring OpenSSH's "are you sure you want to continue
// connecting" prompt; pinFirstUse itself refuses to overwrite a differing existing pin.
public final class NetRunnerKnownHostsStore: ObservableObject {
    @Published public private(set) var store: KnownHostsStore
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "netrunner.terminus.knownhosts") {
        self.defaults = defaults
        self.key = key
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(KnownHostsStore.self, from: data) {
            store = decoded
        } else {
            store = KnownHostsStore()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(store) { defaults.set(data, forKey: key) }
    }

    public func fingerprint(host: String, port: Int) -> String? {
        store.fingerprint(host: host, port: port)
    }

    public func verify(host: String, port: Int, presentedFingerprint: String) -> HostKeyVerdict {
        store.verify(host: host, port: port, presentedFingerprint: presentedFingerprint)
    }

    /// Pin a first-use fingerprint after the owner has seen and confirmed it. Returns false — and
    /// pins nothing — if a different fingerprint is already pinned for this host (never a silent
    /// re-trust; a genuine rotation is a separate, deliberate `rotate`).
    @discardableResult
    public func confirmFirstUse(host: String, port: Int, fingerprint: String) -> Bool {
        let ok = store.pinFirstUse(host: host, port: port, fingerprint: fingerprint)
        if ok { persist() }
        return ok
    }

    /// Owner-driven deliberate rotation (the server legitimately rekeyed).
    public func rotate(host: String, port: Int, fingerprint: String) {
        store.rotatePin(host: host, port: port, fingerprint: fingerprint)
        persist()
    }
}
