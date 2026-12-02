import Foundation

/// The address saved at pairing is a hint, not the Mac's identity: a new Wi-Fi network or DHCP
/// lease moves the Mac, and the old address then hangs until the connect timeout (12-02: J7's
/// first card waited 76 s on a stale 172.27.x address while the Mac was on 192.168.x).
/// Foundation-only so the decision is unit-tested; discovery and HTTP are injected.
enum MacEndpointHealing {
    enum Check: Equatable { case verified, rejected, unreachable }

    struct Outcome: Equatable {
        /// Root (http://host:port) to send to; nil when no address is known at all.
        var root: URL?
        /// Set when the Mac answered at a new address that should replace the saved one.
        var healed: URL?
    }

    /// - Stored address answers (or rejects the token, which only pairing again fixes): keep it.
    /// - Otherwise look for the same Mac (by macID) on the network; adopt a candidate only after
    ///   it accepts this phone's token, so a different gateway can never take over the binding.
    /// - Nothing found: keep the stored address so the caller reports the Mac as unreachable.
    static func resolve(stored: URL?, check: (URL) async -> Check,
                        candidates: () async -> [URL]) async -> Outcome {
        if let stored {
            switch await check(stored) {
            case .verified, .rejected: return Outcome(root: stored, healed: nil)
            case .unreachable: break
            }
        }
        for candidate in await candidates() where candidate != stored {
            if await check(candidate) == .verified { return Outcome(root: candidate, healed: candidate) }
        }
        return Outcome(root: stored, healed: nil)
    }
}
