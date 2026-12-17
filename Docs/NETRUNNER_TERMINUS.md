# NetRunner Terminus — live SSH transport

Terminus is NetRunner's persistent terminal pillar: live SSH sessions to the operator's own
machines, rendered in a native terminal, with credentials brokered through the Vault and host
keys verified fail-closed.

## Dependencies

Added to `PhoneClaw.xcodeproj` (branch `feature/stella-reach-20261215`):

| Package | Pin | Role |
| --- | --- | --- |
| [Citadel](https://github.com/orlandos-nl/Citadel) | 0.12.1 | SSH client (connect, auth, PTY/exec) |
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) | 1.5.1 | VT/xterm terminal emulator + view |
| swift-nio | 2.106.1 | `NIOCore` (ByteBuffer, EventLoop) |
| swift-nio-ssh (fork, see below) | 0.3.8 / `053c2aaa` | `NIOSSH` (host-key types, delegate) |
| swift-crypto | 3.15.1 | `Crypto` (ed25519/RSA key types Citadel expects) |

All pins are locked in the committed `PhoneClaw.xcworkspace/.../Package.resolved`.

## Supply-chain audit (swift-nio-ssh fork)

Citadel 0.12.1 does **not** depend on Apple's `swift-nio-ssh`. Its manifest declares
`github.com/Wellz26/swift-nio-ssh` — a fork maintained to carry PRs Apple has not merged. This
was audited before shipping:

- **Not tampering.** The dependency is genuine upstream: verified against the raw
  `orlandos-nl/Citadel@0.12.1/Package.swift` fetched directly from GitHub.
- **Trusted lineage.** `apple/swift-nio-ssh` → `Joannis/swift-nio-ssh` (the Citadel author's own
  fork) → `Wellz26/swift-nio-ssh` (fork of that). `Wellz26:main` has **zero** commit divergence
  from `Joannis:main`; its commits come from identifiable contributors.
- **Carries the security fix.** CVE-2026-43798 (GHSA-998x-vgvp-xwpc, "unauthenticated
  out-of-bounds stack write via oversized ECDSA signature"), fixed in Apple's
  `swift-nio-ssh` by commit `31cdc3c`, is present in the fork: commit `c4e3357` patches the same
  `Sources/NIOSSH/Keys And Signatures/NIOSSHSignature.swift` (+9/-2) and adds the same test.
- **Pinned.** `Package.resolved` locks the exact revision
  `053c2aaa300c8c5bca0f3ed39b2eacfa6de07615` (tag 0.3.8), so a later tag move cannot silently
  change what we build.

Decision: retain Citadel with the pinned, verified fork. Apple's upstream is not a drop-in
substitute (Citadel depends on the fork's unmerged API). No new fork or repository was created.

## Security model

- **Credentials never leave the Vault broker.** `NetRunnerSSHSecretOperator` is the broker's
  `VaultSecretOperator`: the raw private key exists only transiently inside `execute`, is handed
  straight to Citadel for the SSH user-auth signature, and the broker wipes the bytes on return.
  Callers receive only an opaque session handle (`VaultBrokerResult.Output.sessionHandle`).
- **Host keys are verified fail-closed.** `NetRunnerSSHHostKeyValidator` bridges Citadel's
  handshake to the pure-logic `KnownHostsStore`: a matching pin accepts, an unpinned host is
  **rejected** by default (its SHA-256 fingerprint is surfaced for explicit owner confirmation,
  never auto-pinned), and a changed key is a hard reject (possible MITM).
- **Sessions** live in `NetRunnerSSHSessionRegistry`, keyed by handle; the terminal layer opens
  shell/exec channels from a handle, never from credential material.

## Files

- `Tools/NetRunnerSSHHosts.swift` — host profile + `KnownHostsStore` (pure logic, pre-existing).
- `Tools/NetRunnerSSHHostKeyValidator.swift` — NIOSSH host-key delegate, fail-closed.
- `Tools/NetRunnerSSHTransport.swift` — session registry, Vault-broker SSH operator, `NetRunnerTerminus.connect`.
- `UI/` terminal view (SwiftTerm) + Multi-Terminal wiring — the interactive layer.

## Acceptance

- **Compiled**: the app target builds with the five deps linked.
- **Functional acceptance** requires a reachable SSH host; against one, a Vault-brokered connect
  returns a handle, the host key is pinned on owner confirmation, and an interactive shell runs
  in the SwiftTerm view. Simulated vs. genuine-hardware acceptance is labeled per run.
