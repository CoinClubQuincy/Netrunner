# NetRunner — secure-transport call-site integration (pillar 5)

**Status: SPECIFICATION — native-build-required, UNVERIFIED.** This describes the two-sided
migration from the baseline's token-bearer transport to the HPKE-sealed gateway channel. It is
security-critical on both ends and cannot be compiled or verified in the pure-logic sandbox.
Execute and verify it in Xcode + the MacGateway package + physical devices. Do not mark any
step done from standalone tests.

## Why a branch merge was rejected
`security/gates` predates the baseline (PR #23) and carries an incompatible pairing model
(`PairedMac` with `.credentials`/`.root` vs the baseline's `.token`/`.base`; `MacGateway.swift`
diverges ~784 lines). Merging it auto-combined the two into non-compiling, dual-transport code.
Instead the channel's self-contained files were forward-ported (`GatewayChannel.swift`,
`GatewayClient.swift`, commit `ce0cf59`) and the call sites are migrated deliberately below.

## Verified foundation already landed
- `GatewayChannel` (HPKE RFC 9180 auth mode, replay/tamper/framing) — 23 standalone checks.
- `GatewayClient` — self-contained device transport: `GatewayPairing.begin/finish`, `send`,
  `hello`, `rotate`; carries its own `GatewayCredentials` (no dependency on `PairedMac`).
- `NetRunnerRemoteTransport` — fail-closed selector whose result type cannot express a token or
  plaintext fallback (6 checks).
- `NetRunnerMediaChannel` — `nr-screen/1` media key (HKDF, domain-separated from `nr-response/1`)
  over the validated frame crypto (part of the 6 checks).

## Device-side migration (app target)
1. **Credential store.** Persist `GatewayCredentials` per Mac (Keychain, `.whenUnlockedThisDevice`,
   access-group none). Keep the baseline token record ONLY until a Mac is re-paired over HPKE;
   never use both for one Mac.
2. **Pairing.** Add a pairing flow calling `GatewayPairing.begin(root:deviceName:)` → show the
   6-digit comparison code → owner confirms on the Mac → `GatewayPairing.finish(...)`; store the
   returned credentials. This replaces token issuance.
3. **`RemoteInferenceService.load` / request path.** Before any remote call, consult
   `NetRunnerRemoteTransport.decide(sealedChannelReady:credentialsExpired:)`. On `.useSealed`,
   route through `GatewayClient.send("POST","/v1/chat/completions",body:)`. On `.unavailable`,
   surface the reason and STOP — no `URLRequest`+Bearer fallback. Preserve the baseline's
   `NetRunnerNetworkPolicy` admission checks and `StellaAppLock` ticket revalidation around the
   call; only the transport changes.
4. **`NetRunnerAgentSessions.agentOffers` / dispatch.** Same: build a `GatewayClient` from stored
   credentials and `gateway.send("GET","/v1/models")`; keep the baseline guards verbatim —
   `StellaAppLock.validateTicket`, `!NetRunnerNetworkPolicy.isolated`, the paired-Mac identity
   recheck (adapt `mac.token` → `credentials.macID`/`deviceID` equality via `hello()`), the
   `running.count < 4` cap, and the post-discovery re-validation.
5. **Screen channel (pillar 6).** Derive the session key during `GatewayChannel.open`, pass it to
   `NetRunnerMediaChannel.makeSealer/Opener`, and stream HEVC frames over those.

## Mac-companion migration (`MacGateway/` Swift package)
6. **Sealed endpoint.** Add `POST /v1/sealed` that opens envelopes with `GatewayChannel.open`
   using the Mac's long-term key, dispatches the inner request, and replies with the response
   frames. This is where fail-closed matters most: an unsealed or wrongly-sealed request is
   rejected, never served.
7. **Pairing endpoints.** `POST /pair/start` and `POST /pair/finish` mirroring `GatewayPairing`,
   with owner approval of the comparison code in the companion UI before credentials are issued.
8. **Retire the token path** only once every device for a Mac is re-paired; do not run both
   transports concurrently (no duplicate architecture).

## Acceptance (physical)
- Device ↔ Mac inference + agent offers over `/v1/sealed` only; token path removed.
- Tamper/replay/downgrade attempts rejected on the Mac (extend `PairingVerificationTests`).
- Re-pair recovers from expired/rotated credentials; revocation on the Mac immediately blocks a
  device.
- Media frames decode on the device with acceptable latency (see the performance gates).
