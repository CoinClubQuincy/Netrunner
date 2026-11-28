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
| NR-08 | Arc observation catalog | Eight fixed observation IDs and canonical receipts; candidate discovery | Verify deployed registry, bounded Arc session, ledger and redaction |
| NR-09 | Durable Arc observation jobs | SQLite queue, UUID, status/list/result, queued cancellation, interruption | Test retention, concurrency, restart and ambiguous submissions |
| NR-10 | Job dashboard | Foreground metadata polling and result retrieval | Test cancellation of polling and disabled-state behavior |
| NR-11 | Local workflow/report | Two fixed three-step offline presets; persisted checkpoint, explicit resume, report | Verify recovery and file-integrity coverage; no general workflow DAG |
| NR-12 | Local journal | Bounded API/Arc metadata records | Verify protected persistence, redaction, event coverage |
| NR-13 | Connection controls | Opt-in agent web, Arc, configured API, Mac inference controls | Trace all egress including inherited code, in-flight requests and OS providers |

## Outstanding source implementation

| ID | Priority | Gap | Required implementation / completion criterion |
|---|---|---|---|
| NR-14 | P0 | Universal route selection | Partial: typed Stella system router selects phone, Arc or both for status/storage/inventory; passive network path local only. General capability metadata and wider orchestration remain open. |
| NR-15 | P0 | General agent workflow | Bounded typed plan DAG, durable steps, explicit resume, evidence, idempotency and policy checks; not arbitrary shell generation |
| NR-16 | P0 | General remote administration | Owner-authorized administrative SSH session with host-key verification and credential isolation; Arc policy remains authoritative; no autonomous unrestricted execution bridge |
| NR-17 | P0 | Service discovery | User-initiated discovery of explicitly approved advertised services; pairing and trusted identity verification; no network discovery implied by passive path inspection |
| NR-18 | P0 | Live telemetry | Authenticated bounded incremental event stream, backpressure, reconnect cursors and redaction; existing polling is metadata only |
| NR-19 | P0 | Trust and privacy | Review inherited analytics, model downloads, network paths, storage, backup, logs, redirects, third-party dependencies; remove unwanted telemetry and verify with runtime capture |
| NR-20 | P1 | Remote files | Owner-selected SFTP/SMB access, host identity, root/scope restrictions, bounded transfer and explicit writes |
| NR-21 | P1 | API expansion | Typed parameter schemas with user-visible preview, provider-specific OAuth and token refresh, restricted MCP integrations, response validation |
| NR-22 | P1 | Native augmentation | Partial: one-time location, local notification schedule/list/cancel and native text sharing implemented. Motion, HomeKit/Matter, Bluetooth, App Intents, share extension, media and accessibility remain open. |
| NR-23 | P1 | Shortcut callbacks | Authenticated or correlated return handling where supported; distinguish launch from completion |
| NR-24 | P1 | Knowledge engine | Partial: protected local chunk index, source hashes, ranked token matching and owner-managed memory/erase implemented. Incremental full-text indexing, export and wider retrieval coverage remain open. |
| NR-25 | P1 | Evidence/reporting | Unified structured receipt model for native and Arc actions, explicit failure/unknown states, export, retention and redaction |
| NR-26 | P1 | Defensive security review | Scope/asset registry, configuration and dependency assessment, evidence review and lab isolation; no claim of an implemented active exploit or autonomous penetration testing system |
| NR-27 | P1 | Arc administration expansion | Additional reviewed typed capabilities governed by Arc's own registry, policy, targets and approvals; existing gateway exposes observations only |
| NR-28 | P2 | Cloud integrations | Specific supported cloud/account connectors with least privilege and verified actions; configured fixed HTTPS calls are not full cloud management |
| NR-29 | P2 | Interface/accessibility | Dedicated operations experience, accessibility and dynamic type review, lifecycle and failure feedback |
| NR-30 | P0 | Private app identity | Reconcile bundle ID, signing team, app group, widgets, deep links and background identifiers. Owner executes signing/certification locally; source-level identity reconciliation still open |
| NR-31 | P0 | Verification completeness | Native unit/integration tests for each new module, full CI, device acceptance and network trace. Existing preflight checks only source wiring |

## Platform boundaries

A private signed app remains subject to iOS sandboxing and system permission gates. No unrestricted access to arbitrary app data, global terminal/root access, other-app UI automation, persistent background execution, or unsupported radio/packet interfaces is promised. Use owner-configured app intents/Shortcuts and public APIs where available. Arc is optional; an offline phone cannot reach a disconnected Arc host. Arc's reachability does not imply reachability of devices on the phone's current LAN.

## Local handoff

Run the mobile source preflight from the development branch and execute the Xcode build on the owner-controlled Mac when dependencies are installed. Run the Arc-side registry and NetRunner test checks from its own development branch. Review the actual diff and verify full source builds before merge. Do not activate gateways or create credentials before independent review. No new tests or device checks have been run in this development round. Closing an implementation ticket requires source, tests and a documented acceptance criterion; signing/production verification is a separate release gate.

## Stella migration (founder addition)

Stella is the one on-device conversational harness and NetRunner supplies its runtime and tools. The existing AgentEngine is reused, Gemma 4 E2B is the new compact default, remote inference is disabled, and text/live voice identity is updated. NR-32: finish local model selection and identity validation, including older saved state, prompt path persistence, multimodal and voice flows. NR-33: complete dependency-verified removal of legacy server-only Stella source, residency units, credentials and exclusively owned model weights; preserve Arc institutional authority and shared data. See [STELLA_MIGRATION.md](STELLA_MIGRATION.md). Legacy source cutover is staged separately, not deployed. No resource savings have been measured.

## Integrated mobile source additions

Stella's knowledge, device actions and local-first system inspection are now registered in the native tool registry, built-in skill registry, app sources and settings. Source preflight checks those registrations. The system router defaults to the phone and delegates only a supported remote infrastructure observation to the existing Arc adapter. No local failure silently escalates to Arc. This is a narrow typed routing implementation, not a general remote shell. All native additions remain uncompiled and untested on the owner device. No source ticket is closed merely because code was committed.
