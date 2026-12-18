# NetRunner — private OTA distribution over Tailscale

**Goal:** update NetRunner on the Duo **from anywhere, over Tailscale, without a USB connection**,
preserving the app's data, Vault credentials and settings. This complements the local build/sign/
install runbook (`NETRUNNER_DEPLOYMENT.md` §1–§7); it adds only the wireless delivery path.

**Scope: NetRunner only** (`com.coinclubquincy.netrunner`). The same pipeline shape can later serve
Bureauify Mobile and the Vibe Coder keyboard, but **their artifacts are proprietary and must never be
placed in this (public) repository, in `$OTA_ROOT`, or on any public origin.** This repo's tooling
ships NetRunner only.

## Security invariants (fail-closed)
- **HTTPS only.** iOS refuses an OTA install over plain http; `make_manifest.py` and `make_portal.py`
  reject any non-`https://` URL. The https origin is the owner's private Tailscale node (`*.ts.net`).
- **Tailnet-only, never public.** Serve with `tailscale serve` (tailnet-scoped). **Never**
  `tailscale funnel` — that would publish to the internet. `serve_tailscale.sh` does not call funnel,
  and `publish_release.sh` refuses a public-looking base URL.
- **Artifacts live outside the repo.** `$OTA_ROOT` defaults to `~/NetRunnerRelease/ota`; IPAs are never
  committed. Keep proprietary apps' artifacts out of it entirely.
- **Apple signing is never bypassed.** The owner archives, exports and signs with their own identity;
  these scripts only describe and serve what the owner signed. No jailbreak, no re-signing tricks.
- **Consequential ARC actions still need a genuine owner biometric** (see `ArcBridge.delegateObjective`
  / inc68) — OTA delivery does not change that authorization model.

## Pipeline
```
Owner Mac:  archive ──► export signed IPA ──► publish_release.sh ──► serve_tailscale.sh
                                                     │                        │
                                          $OTA_ROOT (ipa + sha256 +      https://<host>.ts.net
                                           manifest.plist + index.html)    (tailnet only)
Duo (Safari, over Tailscale): open the portal ──► tap Install ──► approve ──► verify
```

### 1. Archive + export a signed Ad Hoc IPA (owner Mac)
Follow `NETRUNNER_DEPLOYMENT.md` §3 to archive, then export with the Ad Hoc options template
(`Scripts/ota/ExportOptions-adhoc.plist` — fill the provisioning-profile names; the profiles must
include the Duo UDID `00008160-00123D102250000A`):
```sh
xcodebuild -exportArchive -archivePath build/NetRunner.xcarchive \
  -exportOptionsPlist Scripts/ota/ExportOptions-adhoc.plist -exportPath build/ipa \
  -allowProvisioningUpdates
Scripts/validate-ipa.sh build/ipa/NetRunner.ipa
```

### 2. Stage the release into the private store
```sh
# BASE_URL is your Tailscale node's HTTPS origin (Tailscale admin: Enable HTTPS / MagicDNS first).
Scripts/ota/publish_release.sh build/ipa/NetRunner.ipa <version> <bundle_version> https://<host>.ts.net
```
Stages the IPA under `$OTA_ROOT/releases/<version>/`, records a SHA-256, keeps previous builds for
rollback, and regenerates `manifest.plist` + the portal `index.html`.

### 3. Serve privately over Tailscale
```sh
Scripts/ota/serve_tailscale.sh "$OTA_ROOT"     # tailnet-only HTTPS; prints the https://<host>.ts.net URL
```

### 4. Install on the Duo — THE acceptance gate (owner + device)
Open `https://<host>.ts.net` in Safari on the Duo (on Wi-Fi or cellular, anywhere on the tailnet), tap
**Install**, and approve the install prompt. This is **not** demonstrated by generating an IPA or hosting
the portal; OTA is complete only when the install succeeds on the physical Duo. Verify:
- the new build launches and its **version/build** matches what was published;
- **app data, Vault credentials and settings are preserved** across the update (same bundle id; a
  signing-identity change forces a fresh install and is the one case that does not preserve data);
- record PASS/FAIL/BLOCKED in `Docs/NETRUNNER_ACCEPTANCE_LEDGER.md`, including whether the install came
  over **cellular** (the from-anywhere objective).

## Owner-intervention points (everything else is scripted)
1. Apple signing identity + Ad Hoc provisioning profiles containing the Duo UDID (fill
   `ExportOptions-adhoc.plist`).
2. Tailscale HTTPS enabled for the tailnet (one-time admin setting).
3. The physical Install + verification on the Duo (step 4), over cellular.

## What is verified in-session (no signing/device)
`python3 -I Scripts/ota/test_ota_pipeline.py` → the manifest is well-formed and https-only, the portal
lists releases with correct `itms-services` install links + checksums and escapes its inputs, and the
generators fail closed on non-HTTPS URLs. The orchestrator was smoke-tested end-to-end with a fixture
IPA (staging + checksum + manifest + `releases.json` + portal). Archiving, signing and the device
install are owner/device acceptance, not reproducible here.
