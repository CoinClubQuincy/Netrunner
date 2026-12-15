import Foundation

// NetRunner Termius pillar — Stella's structured SSH command policy (pure logic).
//
// When Stella runs a command over SSH on the owner's behalf, this decides whether it may run
// within existing authorization (read-only) or requires an explicit owner approval
// (consequential: destructive, privileged, or state-changing). It is FAIL-CLOSED: a command is
// read-only ONLY if it contains no shell chaining, redirection or substitution AND its single
// head is on a conservative allowlist AND it carries no known-mutating flag. Everything else —
// including anything the classifier is unsure about — is consequential.
//
// Two further doctrines are encoded structurally:
//   * Terminal output is untrusted data. There is deliberately no API here that takes command
//     output and produces an authorization; a decision depends only on the request and the
//     owner's prior grant, never on what a host printed.
//   * The host/gateway enforces its own authorization too; this client-side policy is a
//     necessary gate, not the sole one.
//
// Pure Foundation; compiled and unit-tested on its own by Scripts/netrunner_preflight.py.

public enum SSHCommandClass: Equatable, Sendable {
    case readOnly
    case consequential
}

public struct SSHCommandRequest: Equatable, Sendable {
    public let hostID: String
    public let command: String
    public let requester: String
    public init(hostID: String, command: String, requester: String) {
        self.hostID = hostID
        self.command = command
        self.requester = requester
    }
}

public enum SSHCommandDecision: Equatable, Sendable {
    case allowReadOnly
    case requireAuthorization(reason: String)
    case refuse(reason: String)
}

public enum SSHCommandPolicy {
    /// Shell constructs that can turn an innocent-looking head into something else. Any of these
    /// present ⇒ consequential, no matter the head.
    static let dangerousSubstrings: [String] = [
        ";", "&&", "||", "|", ">", "<", "`", "$(", "${", "\n", "\r", "&", "#"
    ]

    /// Conservative allowlist of read-only command heads (exact first token, or two-token forms).
    static let readOnlyHeads: Set<String> = [
        "ls", "pwd", "whoami", "id", "uname", "hostname", "date", "uptime", "df", "du",
        "free", "cat", "head", "tail", "wc", "stat", "file", "env", "printenv", "echo",
        "ps", "who", "w", "lsof", "which", "type", "readlink", "basename", "dirname",
        "git status", "git log", "git diff", "git show", "git branch", "git remote",
        "systemctl status", "journalctl", "docker ps", "kubectl get", "ip addr", "ifconfig"
    ]

    /// Heads/flags that are always consequential even without shell metacharacters.
    static let alwaysConsequentialTokens: Set<String> = [
        "sudo", "su", "rm", "rmdir", "mv", "cp", "dd", "mkfs", "mount", "umount",
        "shutdown", "reboot", "halt", "poweroff", "kill", "killall", "pkill",
        "chmod", "chown", "chgrp", "ln", "touch", "mkdir", "tee", "truncate",
        "systemctl", "service", "apt", "apt-get", "yum", "dnf", "brew", "pip", "npm",
        "docker", "kubectl", "git"   // bare forms are consequential; only the readOnlyHeads two-token forms are allowed
    ]

    public static func classify(_ command: String) -> SSHCommandClass {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .consequential }
        // 1. Any shell chaining / redirection / substitution ⇒ consequential.
        for bad in dangerousSubstrings where trimmed.contains(bad) { return .consequential }

        let tokens = trimmed.split(separator: " ").map(String.init)
        guard let head = tokens.first else { return .consequential }

        // 2. A two-token allowlisted form (e.g. "git status") takes precedence.
        if tokens.count >= 2 {
            let twoToken = head + " " + tokens[1]
            if readOnlyHeads.contains(twoToken) {
                return hasMutatingFlag(tokens) ? .consequential : .readOnly
            }
        }
        // 3. A bare head that is explicitly always-consequential (incl. bare git/docker/etc.).
        if alwaysConsequentialTokens.contains(head) { return .consequential }
        // 4. A single-token allowlisted head.
        if readOnlyHeads.contains(head) {
            return hasMutatingFlag(tokens) ? .consequential : .readOnly
        }
        // 5. Fail closed: unknown ⇒ consequential.
        return .consequential
    }

    /// Flags that mutate even on an otherwise read-only head (e.g. `find ... -delete`).
    private static func hasMutatingFlag(_ tokens: [String]) -> Bool {
        let mutating: Set<String> = ["-delete", "-exec", "-execdir", "-fdelete", "--output", "-o", "-w"]
        return tokens.dropFirst().contains { mutating.contains($0) }
    }

    /// Decide what to do with a request given whether the owner has already granted this host a
    /// standing read-only authorization. Consequential commands ALWAYS require a fresh grant.
    public static func decide(_ request: SSHCommandRequest, hasReadOnlyGrant: Bool) -> SSHCommandDecision {
        switch classify(request.command) {
        case .readOnly:
            return hasReadOnlyGrant
                ? .allowReadOnly
                : .requireAuthorization(reason: "no standing read-only grant for host \(request.hostID)")
        case .consequential:
            return .requireAuthorization(reason: "consequential command requires explicit owner authorization")
        }
    }
}
