# NetRunner — Native-build & device-acceptance register

Consolidated list of work that is **implemented in source but NOT verified**, because this
development environment cannot run Xcode / iOS-simulator / device builds, sign, or exercise
Apple frameworks beyond pure-Foundation/CryptoKit standalone compiles.

Rule: a security property is **not** considered verified on the strength of standalone tests
alone. Everything below must pass `Scripts/netrunner_preflight.py --xcode-build`, the
`native-build` CI job, and the physical-device acceptance ledger before any completion claim.

Legend: ⧗ written, unverified · ☐ not yet written · ✔ verified (standalone only, noted)

## Pillar 1 — SSH / Terminal (Termius)
- ✔ `Tools/NetRunnerSSHHosts.swift` — host profiles, known-hosts fail-closed verification (standalone-tested).
- ✔ `Tools/NetRunnerSSHCommandPolicy.swift` — read-only vs consequential classification, untrusted-output rule (standalone-tested).
- ☐ Citadel SSH transport (connect, exec, interactive channel, SFTP, ProxyJump), SwiftTerm emulation view, tmux attach, Multi-Terminal SwiftUI integration, Keychain/Vault-brokered key auth. **Needs SPM deps (SwiftTerm, Citadel) + Xcode.**

## Pillar 2 — Agent & model connectivity (Happy / ACP)
- ✔ `Tools/NetRunnerACP.swift` — JSON value model, JSON-RPC 2.0 envelope codec, session state machine, agent descriptor (no credential surface), tool-permission gate (voice never authorizes). Standalone-tested, 25 checks.
- ☐ Claude Code / Codex / Gemini-CLI / local-LLM (Ollama/llama.cpp/MLX) adapters, process/stdio transport (`Process`/pipes), session attach/resume/stream wiring to the Intelligence Object. **App-target + process spawning; needs Xcode + real agents.**

## Pillar 3 — Vault
- ✔ `Tools/NetRunnerVaultBroker.swift` — credential-broker core (standalone-tested, commit ca353f9).
- ✔ `Tools/NetRunnerTOTP.swift` — RFC 4226 HOTP / RFC 6238 TOTP (CryptoKit), validated against the RFC test vectors; `NetRunnerTOTPOperator` returns only the code to the broker.
- ✔ `Tools/NetRunnerVaultCrypto.swift` — HKDF per-compartment key derivation + AES-256-GCM seal/open; personal/bureauify/xdc proven cryptographically isolated (standalone-tested, 31 checks).
- ☐ NetRunnerKeyService-backed `VaultSecretSource` providing the HKDF **root** from Secure Enclave / Keychain hardware backing; AutoFill/passkey credential-provider extension; KDBX import/export. **Needs Xcode + entitlements + device.**

## Pillar 4 — Stella Live (voice)
- ✔ `Tools/NetRunnerVoiceSession.swift` — full-duplex session state machine: activation-gated wake listening, end-of-turn, barge-in interrupt, voice-never-authenticates invariant. Standalone-tested, 15 checks.
- ☐ Audio stack: AVAudioEngine capture, SFSpeechRecognizer streaming STT, TTS voices, VAD DSP, AirPods/Bluetooth routing, echo/noise suppression, App Intents/Siri activation. **Needs AVFoundation/Speech + device.**

## Pillar 5 — Secure transport integration (forward-port of HPKE channel)
- ✔ `LLM/Backends/Remote/GatewayChannel.swift` + `GatewayClient.swift` — HPKE channel core (standalone-tested, commit ce0cf59).
- ✔ `Tools/NetRunnerRemoteTransport.swift` — fail-closed sealed-only selector (result type cannot express a token/plaintext fallback) + `nr-screen/1` media channel over the validated frame crypto. Standalone-tested, 6 checks.
- ✔ `Docs/NETRUNNER_TRANSPORT_INTEGRATION.md` — authoritative two-sided call-site migration spec (device + Mac companion), step by step, with physical acceptance.
- ☐ **Device-side call-site migration** (`RemoteInferenceService.swift`, `NetRunnerAgentSessions.swift`, credential store, pairing UI): route through `GatewayClient` on `.useSealed`, STOP on `.unavailable`, keep baseline admission guards. **App-target; must be compiled — cannot be verified here.**
- ☐ **Mac-companion migration** (`MacGateway/` package): serve `POST /v1/sealed` + pairing endpoints, reject unsealed/replayed/downgraded requests, retire the token path. **Security-critical; needs the Mac build + device acceptance.**

## Pillar 6 — Graphical remote desktop + conversational computer control (Sill / Skydive)
- ✔ `Tools/NetRunnerComputerControl.swift` — action gate (observe free / input needs an active grant / high-risk always explicit; observation never authorizes), owner-takeover state machine (manual halts AI immediately and absolutely), adaptive stream-parameter clamping. Standalone-tested, 21 checks.
- ☐ ScreenCaptureKit capture, VideoToolbox HEVC encode/decode, Metal render, CGEvent input injection, accessibility-tree observation, the Freefall (MIT) / Open-Computer-Use (Apache-2.0) operator behind the provider abstraction. **Needs macOS/iOS frameworks + device.** Media transport rides `NetRunnerMediaChannel` (pillar 5).

## Pillar 7 — Persistent autonomy + notifications
- ✔ `Tools/NetRunnerAutonomy.swift` — event-sourced host task ledger: validated transitions, approval pause/resume, idempotent terminal states + secret-free receipts, restart recovery (mid-run → interrupted/resumable), transition-derived notifications. Device-agnostic (no connectivity input). Standalone-tested, 16 checks.
- ☐ Daemon host (MacGateway task runner surviving app termination), on-disk event store, BGTask + a zero-cost push/local-on-reconnect delivery path. **Needs the Mac build + device.**

## Standalone test evidence (this environment)
199 checks across 9 suites, all passing (direct `swiftc` compile + run, the same compiles the
preflight `--swift-tests` blocks invoke): vault-broker 18, gateway-channel 23, ssh 44, acp 25,
vault-complete 31, voice 15, transport 6, control 21, autonomy 16.

## Known pre-existing baseline blocker (NOT introduced by this work)
`Scripts/netrunner_preflight.py` source-preflight fails before `--swift-tests` runs:
`stella-intelligence-search: registered but exposed by no skill (StellaKnowledge.swift)`. This
check and `Tools/StellaKnowledge.swift` both predate this branch and were never touched here; it
gates the swift-test wrapper on the baseline too. Resolve separately (owner / NetRunner session);
our suites are verified by direct compile above meanwhile.

## Cross-cutting device-acceptance gates (from NETRUNNER_ARC.md / A17)
- Xcode build + signing + install on physical iPhone Duo + Mac + ARC.
- Performance gates (60/120 fps, <60 ms p95 input-to-photon, 8-hour persistence) measured on real hardware.
- Airplane-mode radio-isolation, permission-denial, revocation paths.
