import Foundation

// Standalone regression suite for the Termius pillar: SSH host model, fail-closed host-key
// verification, and the read-only/consequential command classifier. Synthetic data only.
// Compiled by Scripts/netrunner_preflight.py with NetRunnerVaultBroker.swift (VaultCompartment),
// NetRunnerSSHHosts.swift and NetRunnerSSHCommandPolicy.swift.

@main
enum NetRunnerSSHTests {
    static var passed = 0

    static func require(_ condition: Bool, _ name: String) {
        if !condition {
            FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8))
            exit(1)
        }
        passed += 1
        print("PASS: " + name)
    }

    static func main() {
        hostProfileValidation()
        hostKeyFailClosed()
        knownHostsNeverSilentlyRepins()
        commandClassifierReadOnly()
        commandClassifierConsequential()
        commandInjectionIsConsequential()
        decisionRequiresAuthorization()
        vaultBackedIdentity()
        print("\nAll \(passed) NetRunner SSH checks passed.")
    }

    static func hostProfileValidation() {
        let good = SSHHostProfile(id: "arc", alias: "ARC", hostname: "arc.tailnet", port: 22,
                                  username: "q", auth: .vaultKey(ref: "arc-ssh"), compartment: .personal)
        require((try? good.validated()) != nil, "profile: valid profile accepted")

        let badPort = SSHHostProfile(id: "x", alias: "X", hostname: "h", port: 0, username: "u",
                                     auth: .agentForwarding, compartment: .personal)
        require((try? badPort.validated()) == nil, "profile: port 0 rejected")

        let selfJump = SSHHostProfile(id: "x", alias: "X", hostname: "h", port: 22, username: "u",
                                      auth: .agentForwarding, jumpHostID: "x", compartment: .personal)
        require((try? selfJump.validated()) == nil, "profile: self-jump rejected")
    }

    static func hostKeyFailClosed() {
        var store = KnownHostsStore()
        // First contact: no pin yet.
        if case .firstUse(let fp) = store.verify(host: "arc.tailnet", port: 22, presentedFingerprint: "AAAA") {
            require(fp == "AAAA", "hostkey: first use surfaces the fingerprint")
        } else {
            require(false, "hostkey: first contact should be .firstUse")
        }
        // Owner confirms and pins.
        require(store.pinFirstUse(host: "arc.tailnet", port: 22, fingerprint: "AAAA"), "hostkey: first-use pin accepted")
        // Same key later: trusted.
        require(store.verify(host: "arc.tailnet", port: 22, presentedFingerprint: "AAAA") == .trustedMatch, "hostkey: matching key trusted")
        // Different key: MISMATCH (possible MITM), never silent re-trust.
        if case .mismatch(let expected, let presented) = store.verify(host: "arc.tailnet", port: 22, presentedFingerprint: "BBBB") {
            require(expected == "AAAA" && presented == "BBBB", "hostkey: changed key is a mismatch (fail-closed)")
        } else {
            require(false, "hostkey: changed key must be .mismatch")
        }
    }

    static func knownHostsNeverSilentlyRepins() {
        var store = KnownHostsStore(pinned: ["h:22": "AAAA"])
        // pinFirstUse must refuse to overwrite a differing existing pin.
        require(store.pinFirstUse(host: "h", port: 22, fingerprint: "BBBB") == false, "hostkey: pinFirstUse refuses to re-pin a differing key")
        require(store.fingerprint(host: "h", port: 22) == "AAAA", "hostkey: original pin preserved")
        // Explicit rotation is the only way to change a pin.
        store.rotatePin(host: "h", port: 22, fingerprint: "CCCC")
        require(store.fingerprint(host: "h", port: 22) == "CCCC", "hostkey: explicit rotation updates the pin")
    }

    static func commandClassifierReadOnly() {
        for cmd in ["ls -la", "pwd", "whoami", "cat /etc/hostname", "git status", "git log --oneline",
                    "df -h", "uptime", "systemctl status sshd", "journalctl -u sshd"] {
            require(SSHCommandPolicy.classify(cmd) == .readOnly, "classify: '\(cmd)' is read-only")
        }
    }

    static func commandClassifierConsequential() {
        for cmd in ["sudo reboot", "rm -rf /tmp/x", "git commit -am x", "git", "docker",
                    "systemctl restart sshd", "apt-get install foo", "find . -delete",
                    "chmod 777 /etc", "unknowncmd --do-thing", ""] {
            require(SSHCommandPolicy.classify(cmd) == .consequential, "classify: '\(cmd)' is consequential")
        }
    }

    static func commandInjectionIsConsequential() {
        // A read-only head made dangerous by shell constructs must be consequential.
        for cmd in ["ls; rm -rf /", "cat x && rm y", "echo hi > /etc/passwd", "cat `rm -rf /`",
                    "ls $(reboot)", "cat a | tee /etc/shadow", "pwd || shutdown", "echo ${EVIL}"] {
            require(SSHCommandPolicy.classify(cmd) == .consequential, "classify: injection '\(cmd)' is consequential")
        }
    }

    static func decisionRequiresAuthorization() {
        let ro = SSHCommandRequest(hostID: "arc", command: "ls -la", requester: "stella")
        require(SSHCommandPolicy.decide(ro, hasReadOnlyGrant: true) == .allowReadOnly, "decide: read-only with grant allowed")
        if case .requireAuthorization = SSHCommandPolicy.decide(ro, hasReadOnlyGrant: false) {
            require(true, "decide: read-only without grant needs authorization")
        } else {
            require(false, "decide: read-only without grant should require authorization")
        }
        let danger = SSHCommandRequest(hostID: "arc", command: "sudo reboot", requester: "stella")
        if case .requireAuthorization = SSHCommandPolicy.decide(danger, hasReadOnlyGrant: true) {
            require(true, "decide: consequential needs authorization even with a read-only grant")
        } else {
            require(false, "decide: consequential must require authorization")
        }
    }

    static func vaultBackedIdentity() {
        // "Connect to ARC using my SSH identity" — the host references a Vault key, not the key.
        let host = SSHHostProfile(id: "arc", alias: "ARC", hostname: "arc.tailnet", username: "q",
                                  auth: .vaultKey(ref: "arc-ssh"), compartment: .personal)
        if case .vaultKey(let ref) = host.auth {
            require(ref == "arc-ssh", "vault: host auth references a Vault key ref, not key material")
        } else {
            require(false, "vault: expected vaultKey auth")
        }
        require(host.compartment == .personal, "vault: host is scoped to a compartment")
    }
}
