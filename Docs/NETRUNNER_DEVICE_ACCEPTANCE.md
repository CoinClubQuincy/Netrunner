# NetRunner — Physical-Device Acceptance Checklist

Everything below is **software-complete and verified in the iOS Simulator** (build-for-testing + XCUITest
journeys on iPhone 17 / iOS 27.3, plus Mac-package `swift test`). The simulator shares the host network
stack and exercises the real state machines, but it cannot stand in for Secure Enclave hardware, the
camera/HID, a cellular radio, a real SSH peer, BLE, or a live ARC endpoint. This checklist is the list of
acceptances that require the registered **iPhone Duo** and real peers — the only work the completion
mandate leaves genuinely outstanding.

Legend: **[SIM ✓]** proven in simulator · **[HW]** needs the physical device / real peer.

## 0. Prerequisites
- [ ] Ad Hoc provisioning profile for the registered Duo (UDID enrolled) + an Apple signing identity available to `xcodebuild archive`/`-exportArchive`.
- [ ] Duo on the Tailnet; Mac gateway reachable over Tailscale HTTPS.
- [x] A reachable ARC instance that serves `/.well-known/aip.json` (AIP 0.1) for the live-endpoint items.
      ARC's native-profile AIP runtime (capability `agent.workspace`), tailnet-only HTTPS, bearer auth.
      Live objectives also need ARC's agent CLI signed in (owner step); until then planning fails closed.

## 1. Stella voice (first-class, voice-first) — [SIM ✓] session state machine
- [ ] [HW] Wake / activate with the real microphone; confirm on-device speech path (no network inference).
- [ ] [HW] Full cycle listening→capturing→processing→speaking→listening with real audio; barge-in interrupts TTS.
- [ ] [HW] Face ID gate: a privileged action prompts biometrics; denial fails closed.

## 2. Reach control (phone-as-controller) — [SIM ✓] wire-decode + tamper rejection
- [ ] [HW] Real pointer/keystroke actuation on the paired Mac; out-of-range/NaN coordinates rejected end-to-end.
- [ ] [HW] Grant/expiry: control stops at session expiry; no actuation without an unexpired grant.

## 3. Terminus live SSH — [SIM ✓] host-key pin + PTY echo via loopback fixture
- [ ] [HW] Connect to a real SSH server; host-key pin **accept on first use**, and **reject** on a changed key (fail closed).
- [ ] [HW] Secure-Enclave-backed key: private key never leaves the broker; auth succeeds against the real peer.
- [ ] [HW] Interactive PTY: resize, control sequences, and a long-running command stream correctly.

## 4. Mac unlock — [SIM ✓] wire + policy
- [ ] [HW] Unlock the real Mac from the Duo over Tailscale; replay/expired-token attempts rejected.

## 5. ARC governed delegation (AIP 0.1) — [SIM ✓] conformance + reference-runtime round-trip
- [ ] [HW] `stella-arc-objective` against a **live ARC** AIP endpoint: manifest discovery, objective submit,
      drive to `verified`; evidence returned. (Digest parity + R4 exact-hash approvals already proven against
      the reference runtime; this confirms a real ARC runtime conforms.)
- [ ] [HW] Authority ceiling: an action above the authorized `max_effect` is **blocked, never offered** by the real ARC.
      Live ARC, from the Mac over the tailnet (2026-12-18): an observe-only objective is `blocked`
      ("The workspace agent records files, which exceeds the requested observe-only authority"); a wrong
      credential gets 401. Remaining: the same from the Duo.
- [ ] [HW] Consequential objective requires `confirm: true`; denial ends the objective as `failed`.

## 6. BLE / device sensors — [SIM ✓] gated config
- [ ] [HW] Real BLE read with the hardware radio; permission prompt and isolation gate honored.

## 7. OTA private deployment (separate initiative — founder message, pending go-ahead)
> Blocked on: Apple signing identity + Ad Hoc profile, the physical Duo, and confirmation to proceed.
> Must isolate proprietary Bureauify artifacts from any public surface; no new repos / paid infra without approval.
- [ ] Build → Test → Archive → Sign (Ad Hoc) → Export IPA → generate OTA manifest (plist).
- [ ] Publish privately over **Tailscale HTTPS**; private mobile-friendly install portal.
- [ ] Preserve bundle id `com.coinclubquincy.netrunner`, existing data, Keychain continuity, entitlements.
- [ ] Versioned artifacts + checksums + previous builds retained for rollback.
- [ ] **Verify an actual install + launch on the Duo over cellular** (not just Wi-Fi/Tailscale on LAN).

## How to run the device acceptances
1. `xcodebuild -workspace NetRunner.xcworkspace -scheme NetRunner -configuration Release -destination "platform=iOS,id=<DUO_UDID>" archive`
2. Export with the Ad Hoc profile; install to the Duo (reuse artifacts per device-install notes).
3. Walk sections 1–6 on the device, recording pass/fail + evidence (screen capture / console) per line.
4. Section 7 only after the OTA go-ahead.

**Acceptance rule:** a line is only "accepted" with device/peer evidence attached. Simulated acceptance is
never reported as hardware acceptance.
