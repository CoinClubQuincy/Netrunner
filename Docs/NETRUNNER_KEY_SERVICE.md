# NetRunner Key Service

NetRunner keeps every secret it uses in its own key service, on the device that uses it. That covers gateway pairing tokens, provider API keys, endpoint and MCP credentials, OAuth records and account keys. No secret lives in the repository, in UserDefaults or preferences, in plain files, in logs, in the UI or in model messages.

The service needs no server and no other product. ARC has its own, separate key service; the two never share key material.

## Per platform

| Platform | Where values live | Hardware | Source |
|---|---|---|---|
| iPhone, iPad | this-device-only Keychain items | sealed first to a **Secure Enclave** P-256 key (ECDH + HKDF + AES-GCM, bound to the slot) | `LLM/Backends/Remote/NetRunnerKeyService.swift` |
| Mac gateway | the same file (symlinked into `MacGateway/`) | Secure Enclave on Apple silicon and T2 Macs; Keychain only elsewhere | same |
| Android | sealed records in `noBackupFilesDir` | **Android Keystore** AES-256-GCM key, StrongBox-backed where the device has it, otherwise the TEE; bound to the slot | `Android/contracts/.../KeyVault.kt`, `Android/app/.../KeyService.kt` |
| Desktop | the OS credential store (macOS Keychain, Windows Credential Manager, Secret Service) | the OS store's own protection | `Desktop/src-tauri/src/secrets.rs` |

On a device that has a Secure Enclave, the Apple service refuses to store a value unsealed. If the enclave key is briefly unreadable, for example before the first unlock after a restart, the store fails rather than downgrading.

Items created before the service existed are read as they are and resealed on first use. Their Keychain service and account names did not change, so nothing had to be re-paired.

## Access classes (Apple)

| Class | Readable | Used for |
|---|---|---|
| `afterFirstUnlock` | after the first unlock since boot | gateway pairing tokens, phone bindings, provider keys (background reconnects) |
| `whenUnlocked` | only while unlocked | ARC bridge token, endpoint, MCP and OAuth credentials, model connections |
| `biometry` | after a passcode and a fresh Face ID match on every read; invalidated by re-enrolment | Stella account keys |

## Rules every platform follows

- **Named slots.** A value is addressed by a slot (service and account on Apple and Desktop, a name on Android) and nothing else.
- **No read-back to the UI.** UI code may ask whether a slot exists, store into it or forget it. Only the code that authenticates an outgoing request reveals a value. The Desktop web view has no command that returns one.
- **Versions.** Every store increments the slot's version and records created and rotated times. Android keeps exactly one previous version for in-flight readers and destroys it on the next rotation or on revoke.
- **Audit trail.** Each operation (store, rotate, forget or revoke, reseal, failed reveal) appends a line with time, actor, slot, version and result, chained to the previous line by SHA-256. Values never appear in it. Successful reveals are not logged because they happen on every request. Editing an earlier line breaks the chain; a hash chain cannot by itself detect a rewrite of the newest line.
- **No backup.** Apple items are `ThisDeviceOnly`. Android records sit in `noBackupFilesDir` with backup disabled. Keystore and Secure Enclave keys cannot be exported.

## Tests

- `MacGateway/Tests/PhoneClawGatewayTests/NetRunnerKeyServiceTests.swift` covers:
  - sealing, slot binding, legacy reseal, no downgrade;
  - versions and forget, size and name bounds;
  - audit tamper detection;
  - a live Secure Enclave round trip where the Mac has one.
- `Android/contracts/.../KeyVaultContractTest.kt` (JVM) covers vault rules, rotation and revoke, slot binding and the audit chain.
- `Android/app/src/androidTest/.../KeyServiceTest.kt` runs on the CI emulator against the real Android Keystore: sealing, slot binding, non-exportable key, revoke.
- `Desktop/src-tauri/src/secrets.rs` tests cover the index, the audit chain, tamper detection and owner-only files.
