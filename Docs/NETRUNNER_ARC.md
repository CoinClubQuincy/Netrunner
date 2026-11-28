# NetRunner — local-first mobile client

This fork preserves upstream PhoneClaw's local inference, voice and native skills. Arc remains an independent service. The public mobile repository contains protocol IDs, not Arc's private implementations, addresses, account secrets or credentials.

## Implemented on the integration branch

- Native offline workspace: owner-selected Files/document imports; bounded text/PDF extraction, local OCR for selected images, text search, notes/report creation without overwrite, file metadata and SHA-256, copies, UI-only deletion and sharing. Workspace files are app-owned, protected and excluded from backup by design. File providers may need connectivity to materialize cloud-only files.
- Local device status: OS, storage, physical memory, processor count, thermal state, low power and available battery readings.
- Approved Shortcuts: owner enters exact names; agent can list or request launch with direct confirmation. No arbitrary URL or model-supplied Shortcut input. iOS may foreground Shortcuts; completion and output are not verified by this bridge.
- Arc bridge: separate HTTPS origins for LAN and tailnet, explicit enable switch, LAN-first fallback on selected connection failures (not HTTP/authentication/TLS failures), no redirects, bounded responses, Keychain gateway credential, eight read-only observations and static capability discovery.
- Independent switches for public web tools and upstream remote Mac model inference/discovery, both default off. Arc is disabled by default. These switches do not certify all networking or stop already in-flight requests; upstream model downloads, file providers, Shortcuts and iOS behavior must be separately evaluated. Airplane mode with Wi-Fi and Bluetooth off is the strict radio-isolation test.

## Setup and private installation

Use macOS and Xcode with the required upstream dependencies, build from the integration branch, select your own signing team and unique bundle identifier. Upstream signing identities, app-group/deep-link/widget/background identifiers must be reconciled before a separate signed install. Do not use the original PhoneClaw TestFlight as evidence of a NetRunner build. No signed NetRunner IPA is supplied by this branch.

After installing the required model, open General settings. Import local files, enter exact approved Shortcut names, and keep all network switches disabled for local operation. To use Arc, configure the trusted LAN and/or tailnet HTTPS origins for the same gateway, save the distinct gateway credential, select routing mode, explicitly enable the bridge. Configure and authorize the server independently. Ask "Check Arc status", "Check Arc storage", or "List my offline workspace files".

## Certification gates

1. Xcode build, signing, device installation and native skill registration.
2. Airplane-mode cold launch with a preinstalled model; exercise every local skill with explicit OS permissions and inspect network behavior.
3. Workspace path isolation, symlinks, file bounds, protected storage, no overwrite, document prompt injection, and approved Shortcut launch/rejection.
4. End-to-end Arc session, certificate identity, invalid token, revocation, redirects, LAN with WAN disconnected, remote tailnet, no fallback after authorization/TLS failure, and matching Arc ledger receipts.
5. Dependency/license audit, analytics/diagnostics review and runtime network capture; verify no unintended outbound traffic or cloud inference.

The Arc-side 16 isolated Python tests pass; these do not certify the Swift/iOS application. The integration is a read-only operational baseline, not a complete cyberdeck: arbitrary SSH/shell execution, live job streaming, background workflow recovery, arbitrary third-party application access, active penetration testing, unrestricted device administration, and general cloud/API automation are not implemented. iOS sandbox, permissions and background limits remain in force.


## Additional source implementation

Configured APIs: General settings supports up to 30 owner-defined named HTTPS GET/POST operations. The model selects the name only, never supplies a URL, request body or credential. Each request requires a foreground confirmation. Credentials are device-only Keychain entries; request configuration is stored in app preferences, so do not store secrets in URLs or bodies. No redirects or automatic POST retries. A 2xx result is transport evidence, not independent proof of application effects.

Execution journal: bounded protected local metadata for configured API requests and Arc observation receipts/job identifiers. It does not store API credentials, request bodies or response contents. It is not a tamper-proof or exhaustive audit of upstream PhoneClaw tools.

Arc observation jobs: opt-in server feature for durable asynchronous read-only observations. The client records the generated UUID before submission, retrieves status/results on demand, and can cancel a queued job. Running jobs are not interrupted. There is no automatic replay or live stream; interrupted jobs are marked interrupted on server restart. An ambiguous POST must be checked by UUID, not blindly retried. For writes to the job queue in auto mode, the client uses the configured LAN origin if present, otherwise the tailnet origin; there is no automatic write failover.

## Local validation handoff

Run `python3 Scripts/netrunner_preflight.py` from the mobile checkout. On the Mac with the dependencies installed, `python3 Scripts/netrunner_preflight.py --xcode-build` requests an unsigned device build. Reconcile signing identifiers and install with Xcode separately. The source preflight and the new job tests have been authored but their execution is delegated to the owner's computer. Neither a successful build nor certification is claimed.

Remaining source gaps: general dynamically parameterized API and OAuth integrations, full local network discovery, native SSH/SFTP client, live terminal and telemetry, broader authorized Arc operations, end-to-end Shortcut result callbacks, system-wide iOS access that Apple does not expose, complete audit of all network egress and telemetry, and an independently tested security assessment environment. The present gateway exposes observations only, not unrestricted remote execution.

## Local operations expansion

The integration branch now adds owner-selected photo import, passive OS path inspection, notification authorization and clock, a bounded local workflow store with inventory and file-integrity presets, report generation, a local operations dashboard, and recent Arc observation job metadata polling in General settings. Polling is not live execution log streaming. All additions require native build and local acceptance. See [the source gap register](NETRUNNER_GAPS.md) for unfinished work and platform boundaries.

## Additional integrated source

Stella Plans support up to twelve typed read-only observation steps with an acyclic dependency graph, local checkpoints, UI approval bound to the exact next step, explicit retry, and report export. The model cannot execute its own draft. Arc job lifecycle events have durable server sequence numbers, 512-event retention, 64-event pages, feed identity and cursor reset handling. NetRunner's foreground view requests incremental metadata, not raw command logs.

The private app bundle and widget IDs use com.coinclubquincy.netrunner; the URL scheme is netrunner, and the background continuation identifier is updated. Signing team is intentionally unset for local owner configuration. Open Stella and device storage App Intents reuse the existing Shortcuts provider. Offline QR reading never follows links. The default-on master isolation switch blocks new known agent web, configured API, Arc and discovery requests; it is not a system-wide network firewall. Bonjour discovery only finds _netrunner-arc._tcp advertisements and never establishes trust or pairing. A separately configured TLS origin is still required. Custom Stella prompt edits persist locally; stale remote model choices are rejected. Free-form debug logging is disabled by default and private when explicitly enabled in debug builds.

Local handoff: run python3 Scripts/netrunner_preflight.py --swift-tests for source registration and standalone plan rules tests; add --xcode-build on the prepared Mac for an unsigned build. Run python3 Scripts/netrunner_source_inventory.py for a read-only source-location inventory. Neither command has been executed as a certification in this round. Broad remote administration, file transport, OAuth/MCP, live raw telemetry, all-framework integration, and complete privacy review remain unfinished.

## Biometric app access and native integration extension

NetRunner now starts behind mandatory Face ID/Touch ID (native LocalAuthentication); every iOS tool handler requires a process-local session and rejects stale-session results. Background and manual lock revoke access and stop the application's active voice path; Arc jobs already accepted by the server can continue independently. The new native permission center, motion, Music, BLE accessory profile, approved app actions, and Mail/Messages/Maps integrations are described in [STELLA_AUTH_NATIVE.md](STELLA_AUTH_NATIVE.md). No device-level grant is automatic. No new ARC code is required for these phone-native integrations. Source preflight is extended, but no build or device acceptance has occurred.

## Native Home, NFC, typed API and execution receipts

The mobile target now includes owner-selected HomeKit characteristic reads and confirmed light power changes with readback, plus owner-initiated NDEF tag reading through Core NFC. Apple Home may use its own hub or transport; isolation blocks the adapter. NFC reads bounded standard text/URI records only and does not open URLs, write tags, emulate cards or issue raw tag commands. Both modules require compatible provisioning and OS permission. The main target requests the HomeKit and current Core NFC TAG entitlements; verify the resulting signed entitlements on your Mac. Locking clears HomeKit cached choices and NFC results/session.

Configured HTTPS POST operations can expose up to six existing owner-selected scalar keys; the schema is derived from the saved JSON template, the rendered body is bounded to 2 KB and reviewed, and URL/method/authentication remain fixed. Previous large fixed bodies must be shortened to fit the review bound. The shared native registry now records redacted metadata receipts for both handler variants; start is persisted before execution, interruption/exception may yield unknown outcome, and a final persistence failure requires checking effects before retry. Export and clear controls are in General settings. The receipt store is bounded, local and not tamper-proof; it does not cover every direct UI action.

The parameter contract's 16 standalone Swift assertions passed against hash-matched copies of the committed files on Linux. Twelve source-wiring/blob checks passed. Run python3 Scripts/netrunner_preflight.py --swift-tests on your computer for reproducibility, and add --xcode-build on the configured Mac. iOS framework compilation and runtime tests remain outstanding.

## Expanded observations, plan receipts and Files providers

The gateway/client now share twelve read-only observations, adding backup.status, storage.mounts, storage.devices and package.list. Large observations may exceed the existing response cap and fail closed. Plans admit nineteen fixed operations, dispatch eighteen through the registered handler receipt and session checks, and separately audit the local storage projection. The nineteen IDs are listed in the plan skill; arbitrary model-selected commands are not accepted. Memory exports use the native picker and include only explicitly saved notes; clearing notes does not remove exported copies. Document refresh reuses hash-matched chunks. Coordinated workspace import and owner-selected Files export permit use of configured file providers, including SMB via Files, without a separate server client. These user-initiated providers may sync data independently of Stella's network isolation. Verify provider permission, size limits, lock behavior and exports on the phone.

## MCP resources and read-only plan batches

Stella can now query a single owner-configured modern MCP endpoint using the 2026-07-28 stateless HTTP protocol. Server discovery, bounded first-page resource listing, and exact selected text-resource reads are supported; JSON and request-scoped SSE are decoded with matching RPC IDs and a 128 KiB cap. All requests require native review, use the existing network isolation and biometric ticket checks, reject redirects, and store optional bearer credentials in device-only Keychain. No automatic tool execution, legacy negotiation, OAuth, binary content, subscriptions, server input handling or link following. The standalone codec test suite is integrated into python3 Scripts/netrunner_preflight.py --swift-tests.

An owner may approve the exact remaining read-only plan sequence in General settings. The batch persists each step, checks the reviewed records and dependency order, stops at the first unsuccessful step, never retries automatically, and compares the Arc route configuration between steps. The UI can request cancellation; already dispatched observations may still complete externally. The code and tests are written and source wiring checked, but local build and behavior verification remain outstanding.

## Native OAuth and one configured MCP tool

For a compatible owner-registered native public client, save an MCP HTTPS endpoint without a static bearer, then enter the issuer, authorization endpoint, token endpoint, client ID and scopes. Register the exact redirect com.coinclubquincy.netrunner.oauth:/callback with the provider. The native browser flow uses S256 PKCE, random state and resource binding. The authorization and token endpoints must share the configured issuer origin. Tokens require an explicit expiry and are stored in device-only Keychain, not model context. Refresh is owner-initiated; ambiguous refresh cannot be retried automatically. A local disconnect does not revoke the provider grant. Background lock cancels pending authorization; do not weaken that lock to obtain a grant. Replacing a profile clears its saved operation and credentials and disables MCP until re-enabled.

MCP tool discovery lists names from the first page, not dynamic model tools. A single fixed owner-selected tool name and JSON object (2 KiB maximum) may be saved separately, reviewed and invoked through the registered Stella tool. No automatic registration, model-supplied arguments, parameter-header mirroring, arbitrary server input handling, retries or verified downstream effects. The returned text/structured content is untrusted. Additional OAuth and MCP codec tests are available through python3 Scripts/netrunner_preflight.py --swift-tests; run them on the owner's machine and use --xcode-build for the unsigned native build. Fifteen source integration conditions were checked, but no compilation, OAuth provider exchange or physical-device behavior was tested this round.
