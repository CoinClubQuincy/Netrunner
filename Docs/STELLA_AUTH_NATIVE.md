# NetRunner biometric and native capability acceptance

This branch extends the existing Stella runtime; it does not create a second AI, a second ARC gateway, or a cloud requirement.

## Authentication contract
- Cold launch starts locked, creates the conversational view only after a successful native biometric evaluation, and has no persisted unlock token. No application-level passcode fallback. Restore enrollment or biometric lockout in iOS Settings.
- Face ID/Touch ID capability is determined by LocalAuthentication. The app receives success/failure, never biometric templates.
- A successful unlock creates a process-local UUID ticket. Registry entry points and registered handler closures require the active session. Handler results associated with a previous session are rejected. This does not undo an external action already accepted before lock.
- Background, protected-data unavailability and manual Lock NetRunner revoke the session, invalidate pending authentication, cancel Bluetooth/Bonjour discovery, stop LiveLand continuation, dismiss communications composers and request immediate removal of Live Activities. The inactive privacy screen covers the SwiftUI root and attempts to cover existing app windows; verify snapshots and presented sheets on hardware.
- No new native tool starts from a locked widget or Shortcut. External links/Shortcuts may open the app but do not bypass the gate. Legacy voice startup now checks the session around asynchronous preparation. Background voice continuation is deliberately not supported in locked mode.
- Direct Documents exposure via iOS file sharing is disabled. Owner-selected import/export still uses the workspace. App lock is not a claim that every existing file is cryptographically bound to biometrics; audit actual storage and backup behavior separately.

## Added integrations
| Capability | Actual implementation | Permission/limit |
|---|---|---|
| Permission center | Request/inspect existing microphone, camera, calendar write/read, reminders, contacts, Health read request | OS owns grants; Health read access may be limited or unverifiable |
| Motion & Fitness | One bounded CMPedometer historical query, up to 24 hours | Owner toggle, native consent, OS availability |
| Music | System Music playback state/current-track metadata and confirmed pause | Media authorization; not arbitrary audio access or universal player control |
| Bluetooth LE | Owner configures documented service and characteristic, selects an advertised accessory and saves one profile; Stella reads that exact characteristic after consent | No writes, no pairing bypass, no generic model-generated scanning; OS manages Bluetooth permission |
| Approved app routes | Owner adds documented deep links/universal links and selects by name from chat, native confirmation | No enumeration of installed apps, arbitrary app data, route rewriting, or downstream execution guarantee |
| Mail and Messages | Native draft composers with explicit recipient and owner review | User sends; native account/device support required |
| Maps | Native handoff of explicitly supplied coordinates | User confirms; receiving app controls network and routing |
| Existing Shortcuts | Owner names explicitly approved workflows | Exposes supported actions of installed apps, not all internals |

Use owner-approved Shortcuts for supported third-party and Home automations. Direct HomeKit/Matter access, NFC tag reading, broader Bluetooth accessory profiles, CarPlay, screen capture, wallet/payment and other entitlement-gated frameworks are not automatically enabled. Review actual platform and signing eligibility for each integration; no broad permission request can override iOS access control.

## Local checks
1. Run python3 Scripts/netrunner_preflight.py --swift-tests; then --xcode-build on the prepared Mac.
2. On an enrolled Face ID phone and, if available, a Touch ID device, verify cold launch, success, cancellation, denial, no enrollment, lockout, repeated failures, app switcher snapshot, modal privacy cover, manual lock, sleep, background and foreground return, deep links, widgets, Shortcuts and stale tool result rejection. Do not bypass auth with a production test flag.
3. Confirm a locked app cannot open settings, chats, documents or tools. Test pending operations, cancelled voice initialization, background microphone shutdown, Live Activities and external actions whose completion becomes unknown on lock.
4. Test every native permission with granted, denied, restricted and limited states where applicable. Verify Health requests are not misreported as complete read access. Verify user-selected Photos and Files access without unrestricted library browsing.
5. Test Motion & Fitness on physical hardware, Music authorization and pause/readback, and the BLE read path using a known owner-controlled peripheral with documented UUIDs. Test cancellation, backgrounding, wrong UUID, unreadable characteristic, disconnected device, denied Bluetooth permission, profile changes and oversized data.
6. Test app routes, Mail/Messages drafts and Maps handoffs with isolation on/off and denied consent. Verify no automatic sends or claims of external completion.
7. Verify ARC is unavailable while locked, credential and session boundaries remain independent, and already accepted remote jobs are not represented as cancelled by an app lock. Check data protection, retained history, notifications visible outside app, inherited code, SDKs and runtime network behavior independently.

These checks are authored for the owner's computer and phone; no physical-device verification or successful compilation is claimed by this source-only change.
