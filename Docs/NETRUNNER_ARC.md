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
