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
- ✔ `Tools/NetRunnerLLMWire.swift` — OpenAI-compatible chat request body + streaming SSE delta parser (chunk-split-safe, role-only/empty deltas ignored, `[DONE]` terminal). The real wire codec for Ollama/llama.cpp/LM-Studio and chat-shaped ACP agents. Standalone-tested, 7 checks.
- ☐ The thin transport that carries these bytes: `URLSession` to local endpoints, `Process`/pipes stdio spawn of the owner's own `claude`/`codex`/`gemini` installs, MLX in-process; session attach/resume wiring to the Intelligence Object. **App-target + process spawning; needs Xcode + real agents.**

## Pillar 3 — Vault
- ✔ `Tools/NetRunnerVaultBroker.swift` — credential-broker core (standalone-tested, commit ca353f9).
- ✔ `Tools/NetRunnerTOTP.swift` — RFC 4226 HOTP / RFC 6238 TOTP (CryptoKit), validated against the RFC test vectors; `NetRunnerTOTPOperator` returns only the code to the broker.
- ✔ `Tools/NetRunnerVaultCrypto.swift` — HKDF per-compartment key derivation + AES-256-GCM seal/open; personal/bureauify/xdc proven cryptographically isolated (standalone-tested, 31 checks).
- ✔ `Tools/NetRunnerVaultStore.swift` — persistent encrypted-at-rest store (sealed records on disk via the compartment crypto), conforms to `VaultSecretSource`; metadata-only listing, cross-compartment refusal, plaintext-never-on-disk, broker-through-store path. Standalone-tested, 9 checks (temp file).
- ☐ NetRunnerKeyService supplying the store's HKDF **root** from Secure Enclave / Keychain hardware backing; AutoFill/passkey credential-provider extension; KDBX import/export. **Needs Xcode + entitlements + device.**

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

## Pillar 1b — Yosei-parity remote wake / login / biometric unlock (part of remote-desktop + Vault)
Independent implementation of Yosei's *documented* behavior (help + releases); no proprietary
source used. Security validated before any real credential enrollment.
- ✔ `Tools/NetRunnerMacUnlock.swift` — biometric-authorized unlock protocol: enrollment splits
  the credential (encrypted blob on Mac) from the decryption authority (biometric-gated phone
  key); authorizations are host-bound (AAD), time-boxed and single-use; Stella never receives
  the password or key. Adversarial standalone suite, 10 checks (replay, device theft, revoked
  device, wrong host, expiry, MITM/wrong-session, tamper, credential/authority separation).
- ☐ LocalAuthentication / `LAContext` biometric prompt (Face ID / Touch ID). **Native + device.**
- ☐ Secure Enclave / `SecAccessControl(.biometryCurrentSet)` custody of the phone key, excluded
  from sync/backup; biometric-enrollment change invalidates it. **Native + device.**
- ☐ State detection: locked / sleeping / logged-out / unreachable / FileVault-preboot. **Native.**
- ☐ Wake-for-Network-Access (local), configurable keep-awake, closed-lid operation, opt-in
  off-network unlock over Tailscale. **Mac power management; needs the Mac build + device.**
- ☐ Logged-out recovery via authenticated macOS Screen Sharing over encrypted transport, then
  handover to the native NetRunner remote desktop. **Native + device.**
- ☐ Physical-display privacy mode; auto-lock on session end / unexpected disconnect per owner
  policy; MacGateway lifecycle supervision + crash recovery + reconnection. **Native + device.**
- ☐ Wire the protocol's session key to the HPKE GatewayChannel session (depends on pillar 5
  transport migration). Never use automatic login; never disable FileVault/SIP/OS auth.
- Physical acceptance: enroll a throwaway account first; prove replay/theft/revocation/enrollment
  -change refusals on real hardware before enrolling a real credential + owner authorization.

## Pillar 7 — Persistent autonomy + notifications
- ✔ `Tools/NetRunnerAutonomy.swift` — event-sourced host task ledger: validated transitions, approval pause/resume, idempotent terminal states + secret-free receipts, restart recovery (mid-run → interrupted/resumable), transition-derived notifications. Device-agnostic (no connectivity input). Standalone-tested, 16 checks.
- ☐ Daemon host (MacGateway task runner surviving app termination), on-disk event store, BGTask + a zero-cost push/local-on-reconnect delivery path. **Needs the Mac build + device.**

## Standalone test evidence (this environment)
251 checks across 14 suites, all passing — and the **full `netrunner_preflight.py --swift-tests`
runs them end-to-end (exit 0)** with the source preflight passing: vault-broker 18,
gateway-channel 23, ssh 44, acp 25, vault-complete 31, voice 15, transport 6, control 21,
autonomy 16, mac-unlock 10, vault-store 9, llm-wire 7, posture 14, power-profile 12.

## Pre-existing preflight blocker — RESOLVED (did not weaken the gate)
The source-preflight failure (`stella-intelligence-search: registered but exposed by no skill`)
was resolved by exposing the tool in `Skills/Library/stella-knowledge/SKILL.md` `allowed-tools`
(its siblings' skill), the legitimate fix. The exposure check itself is unchanged.

## Cross-cutting — Unified interface, Core Stella + IML, Duo-first (not a new pillar)
- ✔ `Tools/NetRunnerPosture.swift` — posture-driven mode selection (folded→Stella, half→Laptop,
  unfolded→Multi-Tenant) with debounce + hysteresis + manual override; `.unknown` holds current
  (fail-safe). Takes an abstract posture signal — does NOT invent hinge APIs. Standalone, 14 checks.
- ✔ `Tools/NetRunnerPowerProfile.swift` — Performance/Balanced/Efficiency/Pocket/Offline selection
  from battery/LPM/thermal/network/pocket/interaction, with derived stream caps feeding pillar 6's
  `ScreenStreamParameters.clamped`. Standalone, 12 checks.
- ☐ **IML — do NOT implement or redefine here (repository independence doctrine).** Canonical IML
  is its OWN independent project: `CoinClubQuincy/Contract_Interface_Model_Language` (schemas
  `iml/1` for HTTP-API-bound interfaces, `ciml/2` for EVM-contract-bound, `@ciml/openapi`; shared
  declarative model + validator + renderer; currently unreleased/unaudited). NetRunner CONSUMES the
  applicable IML standard via a **conformant native Swift renderer/adapter** and must not fork or
  redefine the language; general-purpose language changes are upstreamed to the IML repo through its
  own review, never invented privately in NetRunner. Security in the NetRunner adapter: validate
  every document, enforce Authority at every actionable capability boundary, and keep
  security-sensitive surfaces (biometric/credential/approval) native-trusted — a document can only
  *request* them, never inline/override. **Cross-repo + Xcode; cannot be done in this repo/sandbox.
  Do not modify the IML, ARC or Bureauify repositories from here without separately authorized scope.**
- ☐ Four native navigation surfaces (Stella/Terminal/Cyberdecks/Quickhacks) + secondary drawer
  (Vault/settings/devices/knowledge); reconcile existing `UI/` screens (NetRunnerRoot, ContentView,
  Quickhack*) — eliminate duplicates, one design system/tokens/typography/motion. **Native SwiftUI.**
- ☐ Posture detection source (supported device posture / size-class / layout signals → `DuoPosture`),
  adaptive layouts, animated transitions preserving sessions/buffers/cursors/scroll. **Native + device.**
- ☐ Duo-first native integration: Live Activities, App Intents/Shortcuts, Lock Screen/Control Center,
  physical-button activation, AirPods routing, external keyboard/mouse, drag-and-drop, external display.
  **Native + device.**
- ☐ Independent rendering/audio/network/inference/input pipelines; MetricKit/signpost measurement;
  session continuity + state restoration across posture/orientation/reconnect. **Native + device.**
- Tests to add in the build: interface-conformance, navigation, accessibility (VoiceOver/Dynamic
  Type/reduced-motion), state-restoration/lifecycle, memory/energy/thermal, performance acceptance.

## Duo-first performance acceptance targets (measure on the physical Duo — none demonstrated yet)
Cold launch <1 s · warm restore <300 ms · local interaction <100 ms · fold/unfold transition
<300 ms · native UI 60 fps (120 where supported) · LAN remote-desktop <60 ms p95 · voice
interruption <200 ms · host-side continuity 8 h+ · negligible idle draw. All BLOCKED until measured.

## Cross-cutting device-acceptance gates (from NETRUNNER_ARC.md / A17)
- Xcode build + signing + install on physical iPhone Duo + Mac + ARC.
- Performance gates (60/120 fps, <60 ms p95 input-to-photon, 8-hour persistence) measured on real hardware.
- Airplane-mode radio-isolation, permission-denial, revocation paths.
