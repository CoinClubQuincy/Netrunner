# NetRunner — reproducible build / sign / install / update runbook

**Scope: NetRunner only** (`com.coinclubquincy.netrunner`). The other two apps in the deployment
objective — **Bureauify Mobile** (`com.bureauify.mobile`) and **Command Center**
(`com.bureauify.commandcenter`) — are owned by the **Bureauify** repository/session and are out of
this repo's scope; they are built and installed from there, not from here (repository-independence
doctrine). This runbook does not touch them.

**What this sandbox can and cannot do.** The engineering session verifies NetRunner's pure-logic/
crypto/protocol cores and the `netrunner_preflight.py` gates (done). It **cannot** run `xcodebuild`,
sign, provision, install, or talk to the Duo (Launch Services / Apple Events / device access are
blocked), and it **cannot** `git push` (no auth). Every step below runs on the **owner's Xcode-capable
Mac**. Nothing here is "verified" until it passes on that Mac and the physical Duo; record outcomes in
`Docs/NETRUNNER_ACCEPTANCE_LEDGER.md` (hardware-unavailable = BLOCKED, never PASS).

> **UPDATE 2026-12-16 (verified on this Mac).** The "cannot build/sign/install" limitation above is
> a *sandbox* limitation, not a capability limitation. With the OS sandbox disabled for the command,
> this machine runs the full path end to end: the Metal toolchain resolves (`xcrun metal` works,
> toolchain at `~/code/metal-toolchain-mnt/`), the `PhoneClaw`/NetRunner app target
> compiles to a device `arm64` `.app` + LiveActivity widget, `--swift-tests` passes (exit 0),
> automatic signing with `-allowProvisioningUpdates DEVELOPMENT_TEAM=4LU2RYBLDG` signs both the app
> and the widget with the Duo (`00008160-00123D102250000A`) in both embedded profiles, and
> `devicectl` installs to the Duo over its `localNetwork` tunnel. Still genuinely owner-gated:
> launching requires the **Duo physically unlocked** (`FBSOpenApplicationErrorDomain error 7: Locked`),
> and all §6 functional acceptance needs a human at the device. See §1b for the isolated-build
> procedure that MUST be used, because the default `~/Library/Developer/Xcode/DerivedData` was wiped
> mid-install by a concurrent session.

## 0. Source state to build from
- Branch `feature/stella-reach-20261215` @ `9a335f6` — 15 commits off baseline `6dd36ce`, tree clean.
- NetRunner additions are pure-logic Swift under `Tools/NetRunner*.swift` + `Tests/NetRunnerStandalone/`.
  The native app targets (UI, transport call sites, audio/screen/daemon, IML renderer) are the
  outstanding work itemized in `NETRUNNER_NATIVE_BUILD_REGISTER.md` — they must be implemented in the
  Xcode project before a device build is meaningful.
- Push (owner): `gh auth login --hostname github.com --web`, then `git push -u origin feature/stella-reach-20261215`.
  Do NOT merge to `main` or force-push; open a PR for review.

## 1. Preconditions (owner Mac)
- Xcode + iOS SDK + Metal toolchain installed; `xcode-select -p` points at the full Xcode.
- A valid Apple Developer signing identity + provisioning profiles for `com.coinclubquincy.netrunner`
  and `com.coinclubquincy.netrunner.LiveActivityWidget` (entitlements: biometrics/LocalAuthentication,
  Keychain/Secure Enclave access group, network, Live Activities/ActivityKit, App Intents, background
  modes actually used). Personal/free signing works for a 7-day device install.
- The Duo paired and trusted. Per prior device work: **`ios-deploy` installs to the Duo without a
  mounted Developer Disk Image**; `xcrun devicectl` needs the DDI. Prefer the proven `ios-deploy` path.

## 1b. Isolated build directory — MANDATORY (prevents concurrent-session artifact loss)
Multiple Claude/engineering sessions share this machine, and the default
`~/Library/Developer/Xcode/DerivedData` is not safe: on 2026-12-16 the whole tree (signed `.app`
plus every cached SPM framework) was deleted out from under an in-progress install. **Do not build a
release/install candidate into the default DerivedData.** Build into a dedicated, user-owned path and
preserve the signed app in a durable location before installing.

```sh
BASE=$HOME/NetRunnerRelease              # durable, user-owned, outside DerivedData
mkdir -p "$BASE/DerivedData" "$BASE/SourcePackages" "$BASE/signed"

# Signed device build into the isolated paths (reuses the global SwiftPM clone cache; ~2 min warm).
xcodebuild -workspace PhoneClaw.xcworkspace -scheme PhoneClaw -configuration Debug \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$BASE/DerivedData" \
  -clonedSourcePackagesDirPath "$BASE/SourcePackages" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM=4LU2RYBLDG \
  build          # Debug + get-task-allow dev profile; use `-configuration Release ... archive` for §3

# Preserve the signed artifact BEFORE install (install reads this copy, not DerivedData).
rm -rf "$BASE/signed/PhoneClaw.app"; cp -R \
  "$BASE/DerivedData/Build/Products/Debug-iphoneos/PhoneClaw.app" "$BASE/signed/"
codesign --verify --deep --strict "$BASE/signed/PhoneClaw.app"   # must pass
```
Notes: a custom `-derivedDataPath` also isolates the clang `ModuleCache.noindex` (so the
`Session.modulevalidation: no such file` error from a half-run default-path build cannot occur here).
`CODE_SIGN_STYLE` is already `Automatic` in the project with an empty team, so pass
`DEVELOPMENT_TEAM=4LU2RYBLDG` on the command line — no `project.pbxproj` edit, nothing to commit.
Targeting `-destination 'id=<DUO_UDID>'` once is what first added the Duo to the widget's managed
profile; afterwards `generic/platform=iOS` reuses the Duo-inclusive profiles.

## 2. Verify before building
```
python3 Scripts/netrunner_preflight.py --swift-tests     # standalone suites (currently green)
python3 Scripts/netrunner_preflight.py --xcode-build      # compiles the app target (needs Xcode)
```
`--swift-tests` must stay green (251 NetRunner checks / 14 suites + the baseline suites). Fix any
`--xcode-build` break before proceeding.

## 3. Archive (Release)
```
xcodebuild -workspace PhoneClaw.xcworkspace -scheme PhoneClaw \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/NetRunner.xcarchive archive
```

## 4. Export a signed IPA
```
xcodebuild -exportArchive -archivePath build/NetRunner.xcarchive \
  -exportOptionsPlist build/ExportOptions.plist -exportPath build/ipa
Scripts/validate-ipa.sh build/ipa/NetRunner.ipa        # existing IPA validator
```
`ExportOptions.plist`: `method = development`, the team id, and `signingStyle` matching the profiles.

## 5. Install on the Duo
```
# VERIFIED 2026-12-16: the Q Duo is a localNetwork device (no USB), so `ios-deploy` just prints
# "Waiting for iOS device to be connected" and times out. Use devicectl, installing from the
# PRESERVED durable copy (§1b), never straight from DerivedData.
xcrun devicectl device info details --device <DUO_UDID>          # wakes the idle network tunnel
xcrun devicectl device install app --device <DUO_UDID> "$BASE/signed/PhoneClaw.app"
xcrun devicectl device process launch --device <DUO_UDID> --terminate-existing com.coinclubquincy.netrunner
```
Install succeeds headless. **Launch requires the Duo physically unlocked** — a locked device returns
`FBSOpenApplicationErrorDomain error 7: Locked`. Unlock the Duo, then re-run the launch line (or just
tap the app on the Home screen).

## 6. Verify on device → record in the acceptance ledger
Exercise and record (PASS/FAIL/BLOCKED) in `Docs/NETRUNNER_ACCEPTANCE_LEDGER.md`:
authentication (Face ID / Vault), connectivity (pair + HPKE channel to Mac/ARC), posture transitions
(folded Stella / half-folded Laptop / unfolded Multi-Tenant with debounce), seamless state restoration,
accessibility (VoiceOver / Dynamic Type / reduced motion), and the Duo-first performance targets
(cold launch <1 s, warm restore <300 ms, interaction <100 ms, fold/unfold <300 ms, 60/120 fps, LAN
remote-desktop <60 ms p95, voice interruption <200 ms, 8 h+ host continuity, idle draw). Measure with
Instruments / MetricKit; none is demonstrated yet.

## 7. Repeatable update process (so maintenance is not a burden)
1. Land changes on a feature branch; keep `netrunner_preflight.py --swift-tests` green.
2. One command archives, exports, validates and installs (owner wraps steps 3–5 in a local
   `scripts/deploy-netrunner.sh <DUO_UDID>` — not committed with secrets; keep signing config local).
3. Bump the build number each install; keep the prior `.xcarchive` for one rollback.
4. Re-run the §6 device checklist for any change touching auth, transport, posture or performance;
   append a dated row to the acceptance ledger.
5. Updates reinstall over the same bundle id, preserving app data; a signing-identity change forces a
   fresh install.

## Existing NetRunner test infrastructure — reconcile BEFORE adding new (for the Mac session)
Map the 12 required testing areas to what already exists in this repo; extend these, don't duplicate.
- **(1) Unit** — EXISTS: `Tests/NetRunnerStandalone/*` (14 suites / 251 checks via `netrunner_preflight.py --swift-tests`) + `Tests/Tests/PhoneClawCoreTests/*` XCTest (SkillRouter, GoldenRequests, PromptTokenEstimator, GenerationTransaction, RuntimeSessionTransition, ContextFollowUp, WebFreshness, MacEndpointHealing…).
- **(2) Integration** — EXISTS: `MacGateway/Tests/PhoneClawGatewayTests/*` (NetRunnerKeyService, PairingVerification, AgentSession, LiveGatewayHTTP, ClaudeCodeProvider, PairOriginPolicy, LiveBuildLoop) + `NetRunnerBuildWorkerTests`.
- **(3) E2E / (4) UI** — PARTIAL: `UITests/*` XCUIAutomation golden journeys (GoldenJourney1 Stella, 3 Cyberdeck, 3b CardVoice, 4 Quickhack, 6 Greeting, 7 Engineering, PairMac, ScreenTour, DiagnosticAsk, ModelLane, NRJourney) + `Scripts/nr-sim-journeys.sh`. Extend to every critical journey.
- **(10) Security** — PARTIAL: `.github/workflows/secret-scan.yml`, PairingVerification, and our adversarial standalone suites (mac-unlock, vault, ssh classifier). **(11) Resilience** — PARTIAL: MacEndpointHealing + recovery tests.
- **MISSING, to add on the Mac**: (5) visual-regression/screenshot compare, (6) posture (folded/half/unfolded + transitions, XCUITest), (7) accessibility audits (VoiceOver/Dynamic Type/contrast/touch targets), (8) performance (Instruments/signposts vs the §6 targets), (9) energy (MetricKit, Low Power Mode), (12) long-duration/leak/8 h+ persistence.
- CI present: `netrunner-standalone.yml`, `netrunner-desktop.yml`, `netrunner-android.yml`, `pages.yml`, `secret-scan.yml`. Add an Xcode `test`/UI/perf job (xcodebuild test + `xcresulttool` extraction) for the loop.

## Minimal owner authorization + hardware-interaction checklist
Consolidated, unavoidable owner steps (everything else the Mac session automates):
1. Stand up / authorize the Xcode-capable Mac Claude session ("Claude Software Operations").
2. `gh auth login` so the 16 commits can be pushed (branch `feature/stella-reach-20261215`, tip `2df3d04`).
3. Provide/confirm the signing identity + provisioning for the three bundle ids; plug in and trust the Duo; mount the DDI (or rely on `ios-deploy`).
4. Owner-assisted device acceptance that can't be automated: physical fold/half-fold/unfold transitions, Face ID / Touch ID prompts, AirPods routing, and any hardware interaction — observe and sign off in the acceptance ledger.

## Exact installation actions to authorize (NetRunner only)
A single consolidated request to the owner: run §2 (verify) → §3 (archive) → §4 (sign+validate) →
§5 (`ios-deploy` install to the Duo) → §6 (device verification). These are the only steps that leave
the sandbox; each is an owner action on the Xcode Mac. Bureauify Mobile and Command Center are
installed from the Bureauify repository under its own session and are not part of this request.
