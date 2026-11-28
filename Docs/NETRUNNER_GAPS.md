# NetRunner implementation gap register

Status: partial source implementation; no release certification. This register defines a bounded private stock-iOS application, not unrestricted OS access. Arc and NetRunner remain independently maintained and communicate through authenticated versioned contracts. No production rollout is implied.

## Source present (not certified)

| ID | Module | Present source | Acceptance on owner's machine |
|---|---|---|---|
| NR-01 | Local AI and voice | Inherited PhoneClaw inference, voice, skill registry | Build and run installed local model in airplane mode |
| NR-02 | Native data | Inherited Calendar, Reminders, Contacts, Clipboard, Health | Verify permissions and explicit action handling |
| NR-03 | Workspace | Imported files and selected Photos, bounded text/PDF/image OCR, search, create, copy, metadata, SHA-256, export/delete UI | Verify file limits, provider behavior, permissions, no overwrite, malicious file handling |
| NR-04 | Native device diagnostics | OS/memory/storage/battery, passive network path, notification authorization and clock | Verify on actual hardware, distinguish path from reachability |
| NR-05 | Shortcuts | Owner allowlist and foreground confirmation | Test approval, rejection, launch and iOS restrictions |
| NR-06 | Configured APIs | Fixed owner-configured HTTPS GET/POST, per-operation Keychain bearer, confirmation and bounded response | Test TLS, redirects, timeouts, secrets, no replay, downstream evidence |
| NR-07 | Arc transport | Explicit trusted LAN/tailnet HTTPS origins, separate bearer, bounded responses, read fallback | Test certificate/identity, failure cases and WAN-disconnected LAN |
| NR-08 | Arc observation catalog | Twelve fixed observation IDs and canonical receipts; candidate discovery | Verify deployed registry, bounded Arc session, ledger and redaction |
| NR-09 | Durable Arc observation jobs | SQLite queue, UUID, status/list/result, queued cancellation, interruption | Test retention, concurrency, restart and ambiguous submissions |
| NR-10 | Job dashboard | Foreground metadata polling and result retrieval | Test cancellation of polling and disabled-state behavior |
| NR-11 | Local workflow/report | Two fixed three-step offline presets; persisted checkpoint, explicit resume, report | Verify recovery and file-integrity coverage; no general workflow DAG |
| NR-12 | Local journal | Bounded API/Arc metadata records | Verify protected persistence, redaction, event coverage |
| NR-13 | Connection controls | Opt-in agent web, Arc, configured API, Mac inference controls | Trace all egress including inherited code, in-flight requests and OS providers |

## Outstanding source implementation

| ID | Priority | Gap | Required implementation / completion criterion |
|---|---|---|---|
| NR-14 | P0 | Universal route selection | Partial: typed Stella system router selects phone, Arc or both for status/storage/inventory; passive network path local only. General capability metadata and wider orchestration remain open. |
| NR-15 | P0 | General agent workflow | Partial: typed DAG over nineteen local/Arc read-only operations, dependency validation, durable checkpoints, owner-reviewed steps, explicit retries and evidence export. Plans dispatch eighteen registered handlers through biometric checks and local receipts; the local storage projection is audited separately. An owner-approved exact read-only batch now executes remaining dependency-ordered steps with persisted checkpoints and stops on failure or cancellation. Generalized action workflows and arbitrary registry-wide orchestration remain open. |
| NR-16 | P0 | General remote administration | Owner-authorized administrative SSH session with host-key verification and credential isolation; Arc policy remains authoritative; no autonomous unrestricted execution bridge |
| NR-17 | P0 | Service discovery | Partial: opt-in bounded Bonjour browsing for the Arc gateway advertisement, with no automatic pairing. Broader service integrations and independent identity verification remain open. |
| NR-18 | P0 | Live telemetry | Partial: authenticated durable job lifecycle feed with monotonic cursors, bounded retention, reset detection and foreground mobile polling. Continuous raw execution output streaming remains open. |
| NR-19 | P0 | Trust and privacy | Partial: default-on master isolation for known agent web/API/Arc/discovery requests, private opt-in debug logging and source-location inventory script. Inherited SDK, model downloads, OS services, all egress and runtime privacy still require review. |
| NR-20 | P1 | Remote files | Partial: coordinated imports and explicit native file exports through owner-configured iOS Files providers, including SMB if connected in Files. No native SFTP/SMB protocol client or autonomous remote filesystem writes. |
| NR-21 | P1 | API expansion | Partial: typed editable scalar POST fields, exact-key and type validation, fixed host/method/headers, bounded owner review, credential isolation and standalone tests. Modern MCP resource discovery/list/read over JSON and request-scoped SSE now implemented for one owner-configured HTTPS endpoint. OAuth/token refresh, MCP tool invocation, older protocol compatibility, pagination and provider-specific response/effect verification remain open. |
| NR-22 | P1 | Native augmentation | Partial: one-time location, local notification schedule/list/cancel and native text sharing implemented. Native Open Stella and storage App Intents plus offline QR reading implemented. Motion history, Music playback metadata/pause, approved BLE characteristic reads, named third-party app routes and native Mail/Messages/Maps handoffs are now written. Owner-selected HomeKit sensor/state reads and light power control with readback, plus owner-initiated standard NDEF text/URI reading, are now written. Direct Matter commissioning, broader Bluetooth profiles, share extension, wider media and accessibility remain open. |
| NR-23 | P1 | Shortcut callbacks | Authenticated or correlated return handling where supported; distinguish launch from completion |
| NR-24 | P1 | Knowledge engine | Partial: protected local chunk index, source hashes, ranked token matching and owner-managed memory/erase implemented. Hash-based incremental extraction reuse, invalidation during refresh, explicit memory JSON export and erase-all implemented. Wider retrieval coverage and a dedicated full-text index remain open. |
| NR-25 | P1 | Evidence/reporting | Partial: metadata-only local receipts at both registered tool handler entry points, bounded retention, explicit reported-success/failure/unknown states, crash recovery and owner export/erase. Plan-step execution now uses the registered receipt boundaries or a separate local receipt. Other direct UI actions, full end-to-end Arc receipt correlation and tamper-evident audit remain open. |
| NR-26 | P1 | Defensive security review | Scope/asset registry, configuration and dependency assessment, evidence review and lab isolation; no claim of an implemented active exploit or autonomous penetration testing system |
| NR-27 | P1 | Arc administration expansion | Additional reviewed typed capabilities governed by Arc's own registry, policy, targets and approvals; gateway exposes twelve read-only observations only |
| NR-28 | P2 | Cloud integrations | Specific supported cloud/account connectors with least privilege and verified actions; configured fixed HTTPS calls are not full cloud management |
| NR-29 | P2 | Interface/accessibility | Dedicated operations experience, accessibility and dynamic type review, lifecycle and failure feedback |
| NR-30 | P0 | Private app identity | Partial: main and widget bundle IDs, new URL scheme, background continuation identifier and upstream signing-team removal are committed. Complete tracked-source inventory, inherited identifiers and signing entitlements still require review. |
| NR-31 | P0 | Verification completeness | Partial: standalone pure Swift DAG rules tests, Arc lifecycle tests, expanded source preflight and read-only source inventory written. Full native behavioral coverage, CI, device acceptance and runtime network traces remain open. |

## Platform boundaries

A private signed app remains subject to iOS sandboxing and system permission gates. No unrestricted access to arbitrary app data, global terminal/root access, other-app UI automation, persistent background execution, or unsupported radio/packet interfaces is promised. Use owner-configured app intents/Shortcuts and public APIs where available. Arc is optional; an offline phone cannot reach a disconnected Arc host. Arc's reachability does not imply reachability of devices on the phone's current LAN.

## Local handoff

Run the mobile source preflight from the development branch and execute the Xcode build on the owner-controlled Mac when dependencies are installed. Run the Arc-side registry and NetRunner test checks from its own development branch. Review the actual diff and verify full source builds before merge. Do not activate gateways or create credentials before independent review. No new tests or device checks have been run in this development round. Closing an implementation ticket requires source, tests and a documented acceptance criterion; signing/production verification is a separate release gate.

## Stella migration (founder addition)

Stella is the one on-device conversational harness and NetRunner supplies its runtime and tools. The existing AgentEngine is reused, Gemma 4 E2B is the new compact default, remote inference is disabled, and text/live voice identity is updated. NR-32: finish local model selection and identity validation, including older saved state, prompt path persistence, multimodal and voice flows. NR-33: complete dependency-verified removal of legacy server-only Stella source, residency units, credentials and exclusively owned model weights; preserve Arc institutional authority and shared data. See [STELLA_MIGRATION.md](STELLA_MIGRATION.md). Legacy source cutover is staged separately, not deployed. No resource savings have been measured.

## Integrated mobile source additions

Stella's knowledge, device actions and local-first system inspection are now registered in the native tool registry, built-in skill registry, app sources and settings. Source preflight checks those registrations. The system router defaults to the phone and delegates only a supported remote infrastructure observation to the existing Arc adapter. No local failure silently escalates to Arc. This is a narrow typed routing implementation, not a general remote shell. All native additions remain uncompiled and untested on the owner device. No source ticket is closed merely because code was committed.

## Latest integration batch

Added typed observation plans (draft in chat, owner-approved step execution in settings), evidence report export, incremental Arc lifecycle events, QR decoding of selected imported images, native App Intents, independent application identifiers, default-on network isolation, opt-in Arc Bonjour discovery, local prompt persistence, and stale remote model selection rejection. These are source implementations, not claims of successful compilation or deployment. All additions require local checks. Legacy retirement now includes an owner-run residency shutdown entry point; original legacy modules, release metadata, and shared storage have not been removed.

## Biometric security and additional native requirements

NR-34 (P0): Mandatory Face ID/Touch ID application lock, per-session tool tickets, inactive privacy shield, app-background revocation, and local manual lock are source implemented. No app-level passcode fallback; physical-device security, pending operation behavior, full data-protection and lifecycle audit remain required. See [STELLA_AUTH_NATIVE.md](STELLA_AUTH_NATIVE.md). The new permissions center, approved native app routes and BLE integration widen the public API surface; arbitrary installed-app enumeration and unrestricted data access remain unsupported by iOS. Direct framework integrations and all remaining source gaps still require implementation and checks.

## Latest native and contract implementation

HomeKit and Core NFC adapters are registered in the mobile target, settings and skills, and clear their data/sessions on biometric lock. HomeKit only reads a selected supported characteristic and can switch a selected light after explicit confirmation and readback. HomeKit may use Apple-managed transport; the adapter honors network isolation. NFC is owner-initiated NDEF text/web-link reading only; no automatic URI opening, raw commands, credential copying or tag writing. The Xcode entitlement uses the current TAG format; confirm provisioning and NDEF behavior on hardware. Apple documentation: https://developer.apple.com/documentation/xcode/configuring-homekit-access and https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.nfc.readersession.formats.

Configured POST APIs now support up to six owner-selected existing scalar fields and review of the bounded rendered body. Existing fixed requests continue to work if they fit the new 2 KB review limit. The standalone pure Swift parameter contract passed 16 assertions on Linux; both source/test Git blob hashes matched the branch. Twelve source-wiring and blob checks passed. Native framework compilation and actual HTTP/device behavior have not been verified. A bounded local receipt store now covers ordinary and canonical registered tool handlers, including inherited tools, without recording arguments or response bodies. Handler-reported success is not independent effect verification. The log is not tamper-proof and does not capture every direct UI action. No server changes were made in this batch.

## Latest implementation and evidence

The mobile and Arc catalogs now agree on twelve governed observations (four new: backup status, storage mounts/devices, installed packages). The typed plan catalog has nineteen operations with audited dispatch and same-session checks. Memory refresh reuses unchanged content hashes and excludes invalidated documents; owner-controlled JSON export and erase-all are written. Native Files import uses coordinated reads and export uses the system provider picker. Provider access is user initiated and may use a network independently of Stella's tool isolation; no dedicated SFTP/SMB transport is supplied.

Verified on Linux using Git-blob-matched source copies: 22 standalone Swift plan assertions, 12 mocked HTTP gateway tests, and 3 legacy warmer retirement tests passed. The connector-based source comparison matched all twelve observation IDs, skill handlers and plan mappings. The new owner-side cross-repo contract checker is written; its CLI has not been executed against complete local checkouts in this round. No iOS framework compilation or live Arc dispatch was performed. Legacy warmer and installer are now retirement shims in the private migration branch; historical source paths and other Stella modules remain pending dependency closure. No live service was stopped or model storage removed.

## MCP and observation batch integration

The iPhone-side MCP resource adapter supports the 2026-07-28 per-request metadata protocol, HTTPS JSON-RPC, JSON or bounded SSE responses, exact response IDs, one configured endpoint and owner-selected text resource URI, optional device-only Keychain bearer, native approval and isolation/session checks. It does not invoke MCP tools, follow returned links, answer server input requests or negotiate legacy revisions. The resource list is bounded to the first page; binary resource contents are not accepted. The remote server is not assumed trustworthy. See https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http and https://modelcontextprotocol.io/specification/2026-07-28/server/discover.

Stella Plans now support a reviewed batch of the remaining read-only steps, rather than requiring separate approval of each step. The exact stored plan records and topological step order are checked at execution, session checks persist across the batch, and Arc configuration is compared between steps. This does not guarantee cancellation of an in-flight request or a complete atomic snapshot of external credentials. Failed/interrupted steps must be retried explicitly. No new mutations or arbitrary command execution are introduced. Added standalone codec tests and batch-order assertions to local preflight. Source registration and wiring were checked via the repository connector; the new tests and iOS compilation have not been run this round.
