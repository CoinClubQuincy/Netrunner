# NetRunner Gateway Channel, version 1

How a NetRunner device (iPhone, iPad, desktop) pairs with a NetRunner Gateway Mac and then talks
to it. The reference implementation is `LLM/Backends/Remote/GatewayChannel.swift` (both ends) with
`GatewayClient.swift` (device) and `MacGateway.swift` (Mac). Every other implementation must pass
the test vectors at the end of this document.

## Goals

- Only the paired Mac can read a device's requests, and only that device can have sent them.
- Only the Mac that read a request can produce its answer, and a cut-short answer is detected.
- Nothing a device or the Mac stores is a bearer secret that works when copied elsewhere.
- Pairing needs the owner at the Mac, comparing a code with the one on the device.
- Credentials expire, rotate and can be revoked from either side.

The transport is plain HTTP on the local network. TLS is not used: the channel does not depend on
certificates, pinning or the Keychain, and a machine that intercepts the connection learns which
paths were called (only `/pair/start`, `/pair/finish` and `/v1/sealed`) and how large the messages
were, nothing else.

## Primitives

| Use | Algorithm |
| --- | --- |
| Long-term keys (Mac identity, device key) | P-256 key agreement; public keys travel as x9.63 uncompressed points (65 bytes), base64 |
| Request sealing | HPKE (RFC 9180) **auth mode**, DHKEM(P-256, HKDF-SHA256), HKDF-SHA256, AES-256-GCM |
| Response key | HPKE exporter, context `nr-response/1`, 32 bytes |
| Response frames | AES-256-GCM under the response key |
| Commitment, code | SHA-256 |

`info` for HPKE is the UTF-8 string `nr-gateway/1|<macID>|<deviceID>`. The HPKE AAD is the UTF-8
device id.

`len(x)` below is the 4-byte big-endian length of `x` followed by `x`.

## Pairing

1. **Start.** The device makes a fresh key pair `D` and a 16-byte nonce `Nd` and sends
   `POST /pair/start` `{"name": <device name>, "commitment": hex(SHA-256("nr-pair-commit/1" || len(D.pub) || len(Nd)))}`.
   The Mac answers `{"version", "pairing_id", "mac_id", "mac_public_key", "mac_nonce"}` with a fresh
   16-byte `Nm`. One pairing may be pending at a time (another start gets 429 for 120 s); at most
   10 starts per 10 minutes.
2. **Code.** The device computes
   `code = SHA-256("nr-pair-code/1" || len(macID) || len(M.pub) || len(D.pub) || len(Nd) || len(Nm))`,
   takes the first 4 bytes as a big-endian integer modulo 1,000,000 and shows it as 6 digits.
3. **Finish.** The device sends `POST /pair/finish` `{"pairing_id", "device_public_key", "device_nonce"}`
   from the same address, within 120 s. The Mac checks the commitment (a mismatch is refused before
   the owner is asked), computes the same code and asks the owner, showing the device name, its
   address and the code. The owner allows only if the codes match. No approval handler means the
   pairing is refused. The Mac answers `{"device_id", "expires_at"}`, or 403.
4. **Confirm.** The device sends a sealed `GET /v1/hello` and treats the Mac as paired only when it
   answers with the same `mac_id` and `device_id`.

The commitment makes the device fix its key before it sees the Mac's nonce, and the Mac sends its
nonce before it sees the device's key, so a machine in the middle that substitutes keys has one
chance in a million of producing matching codes on both screens.

## Requests

`POST /v1/sealed`, header `X-NetRunner-Device: <deviceID>`, body:

```
2-byte big-endian length of enc || enc || HPKE ciphertext
```

The plaintext is the JSON envelope `{"method", "path", "time", "nonce", "body"}`: `time` is Unix
seconds, `nonce` 16 random bytes in base64, `body` the inner request body in base64 (absent when
empty). Key order is not significant.

The Mac refuses (outer 401, unsealed) a request from an unknown or expired device, one it cannot
open with that device's current key (or its previous key during the rotation grace), and one it has
seen before (`SHA-256(enc)` plus nonce, kept for 4 minutes). A request whose `time` is more than
120 s from the Mac's clock gets a sealed 400. The record of seen requests is in memory, so a request
captured and replayed within two minutes across a gateway restart is not caught; it can only repeat
what the device already asked, and its answer is readable only by that device.

Inner routes: `GET /v1/hello`, `GET /v1/models`, `POST /v1/model/prepare`,
`POST /v1/chat/completions` (streamed), `POST /v1/device/rotate`, `POST /v1/device/revoke`.

## Responses

Outer status 200, `Content-Type: application/vnd.netrunner.frames`, `Connection: close`. The body
is a sequence of frames:

```
4-byte big-endian length L || final flag (1 byte: 0 or 1) || AES-256-GCM ciphertext || 16-byte tag
```

Frame `n` (from 0) uses nonce `0x00000000 || n as 8 bytes big-endian` and AAD
`"nr-frame/1" || n as 8 bytes big-endian || final flag`. A plaintext frame is at most 1 MiB.
Frame 0 is the head `{"status", "contentType"}` with the real status. The rest carry the body; a
stream (chat) sends one frame per provider line. The last frame has the final flag set; a
response that ends without it was cut short and is an error. Frames after the final one, frames out
of order and frames under another key are errors.

## Credentials

- A device credential lasts 30 days from pairing or the last rotation.
- In its last 7 days the device rotates: a sealed `POST /v1/device/rotate`
  `{"device_public_key"}` answered with the new `expires_at`. The previous key keeps working for
  24 hours in case the answer was lost; a retry during that window does not extend it.
- `POST /v1/device/revoke` (from the device) and *Revoke* in the Mac app (from the owner) end the
  pairing at once.
- The device stores `GatewayCredentials.encoded()` (its private key, the Mac's public key, both ids,
  the expiry) in the NetRunner Key Service only. The Mac keeps its identity key in the NetRunner Key
  Service and each device's public key and expiry in its preferences, under an HMAC-SHA256 keyed
  by HKDF(identity key, salt `nr-paired-store/1`, info macID). Preferences are writable by any
  process of the same user, so a list that fails its HMAC is discarded whole and every device pairs
  again; a key cannot be slipped in without reading the identity key. Neither side stores anything
  that lets a copy act as the other.
- Pre-v1 pairings (bearer tokens) are dropped on both sides; those devices pair again. A pre-v1
  client gets 426 from `/pair` and the old `/v1/*` paths.

## Transport limits on the Mac

Local peers only (loopback, 10/8, 172.16/12, 192.168/16, 169.254/16, 100.64/10, `::1`, fc00::/7,
fe80::/10 and IPv4-mapped forms of these), never over a cellular interface; 64 connections in
total and 16 per peer; request headers up to 16 KiB, bodies up to 8 MiB with `Content-Length`
(chunked bodies get 411); the request must arrive within 30 s.

## Status by platform

| Platform | Status |
| --- | --- |
| Mac gateway | v1 only |
| iPhone / iPad app | v1 (pairing with the code, sealed chat, rotation, unpair) |
| Desktop (Tauri) | v1 in source (2026-12-07, X8): TypeScript reference `Desktop/src/contracts/channel.ts` passes every vector below; the app's Rust core (`Desktop/src-tauri/src/channel.rs`, `gateway.rs`) is written but not yet compiled or run live. The bearer path is removed. |
| Android | Does not use the Mac gateway. |

## Test vectors

All values are from `Tests/NetRunnerStandalone/GatewayChannelTests.swift`. The keys are test values
(every byte `0x11` for the Mac, `0x22` for the device) and are never used elsewhere.

| Input | Value |
| --- | --- |
| Mac private key (raw scalar) | 32 bytes of `0x11` |
| Device private key (raw scalar) | 32 bytes of `0x22` |
| Device nonce `Nd` | 16 bytes of `0x33` |
| Mac nonce `Nm` | 16 bytes of `0x44` |
| macID / deviceID | `mac-vector` / `device-vector` |

| Output | Value |
| --- | --- |
| Mac public key | `BAIX5hfwtkQ5KCePlpmeaaI6TywVK99tbN9m5bgCgtTtGUp968uXcS0t2jyoWqh2Wlb0X8dYWZZS8ol8ZTBuV5Q=` |
| Device public key | `BNZak5d8qj0bCBhS/1ennkZfFmBXcwS66tUF3TpIWJzzUBheiVNy32Ih6joTdVfkc/3bZ1XwW9UHw8Uz/OnJEoU=` |
| Commitment | `b12704ced1a024978bc90ba3c76119a7d914621e883a661f4d51a3a87ea70c5a` |
| Code | `929299` |

A recorded request. Opening it with the Mac key (and the device public key, auth mode) must give
the envelope `{"method":"GET","path":"/v1/hello","time":1800000000,"nonce":"AAAAAAAAAAAAAAAAAAAAAA=="}`
and the response key `qnTnYhjOhusMyaBrB6y+JCnqLDtJO6Sa7UaSQU5Pfo4=` (base64):

```
AEEE1+wgemPPMUTa5IQ96/KEW2FfowkaUUNbORiGI5DMjKB4n5uIzdZUEtAok5y3eNKWEvIQVfvtQc2Xl+0sUpqhH3F13R3xCndF10B3dxThH/mJkiAUqSlBavFMaJ+cY6ZeYejithrYkkkYLP/torm9CaU5TzjF07mmpvqzFvabVesg8FZQX8eEGcwS0Mt/2kmlGbhBDkkx2dd4+MKwkbLp3E2HW1adDIzeYaA=
```

Frames under the key of 32 bytes of `0x55`:

| Frame | Plaintext | Wire (base64) |
| --- | --- | --- |
| 0 | `head` | `AAAAFQABGNlXB4l1fzHkCtHkziQ1rwmhEQ==` |
| 1, final | empty | `AAAAEQEfOuicPlTXiB5j5faeDBQ8` |

## Tests

- `Tests/NetRunnerStandalone/GatewayChannelTests.swift` (run by `scripts/netrunner_preflight.py --swift-tests`): vectors, sealing, framing, replay, credentials.
- `MacGateway/Tests/PhoneClawGatewayTests/PairingVerificationTests.swift` (`swift test` in `MacGateway`): a real gateway on loopback with the real client: pairing with the code, sealed models and chat, replay and tampering, rotation, expiry, revocation by either side, owner denial, a reveal that breaks its commitment, peer ranges.
- `scripts/netrunner_preflight.py` refuses a gateway or app source that sends or accepts a bearer token on this path.
