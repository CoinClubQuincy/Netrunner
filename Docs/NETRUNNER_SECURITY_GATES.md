# NetRunner security gates

Every change to NetRunner passes the same checks on a contributor's machine, in CI, and before a build is uploaded. Each check fails closed: if a scanner cannot run, finishes with an error or finds something unreviewed, the change does not go forward.

A passing scan is evidence, not proof, that no secret is present. A secret that was ever pushed is treated as exposed even after the file is deleted. It is rotated through its issuer and recorded as an incident.

## On your machine

```bash
git config core.hooksPath Scripts/hooks
brew install gitleaks   # or your platform's package
```

- **`pre-commit`** runs `Scripts/secret_scan.py` over tracked files, then `gitleaks git --staged` over the staged changes.
- **`pre-push`** runs Gitleaks over every commit about to be pushed. If Gitleaks is missing, the push stops.

## In CI

| Workflow | Job | What it checks |
|---|---|---|
| `secret-scan.yml` | Repository secret scan | `Scripts/secret_scan.py` self-test and tracked files, on every push and pull request. |
| `security-gate.yml` | Secret history scan | `Scripts/secret_scan.py`, then Gitleaks and TruffleHog over every commit on every fetched ref. Results are triaged against `.security-baseline.json`. |
| `security-gate.yml` | Workflow lint | actionlint and zizmor (medium and above). |
| `security-gate.yml` | Dependency vulnerabilities | OSV-Scanner over every lockfile. |
| `codeql.yml` | CodeQL | `security-extended` queries for TypeScript, Rust, Python and the workflows. |
| `netrunner-android.yml` | Contracts, unit tests and debug APK | `Scripts/secret_scan.py --artifacts` over the APK (every zip member) before upload. |
| `netrunner-desktop.yml` | Native build | The same scan over `Desktop/dist` and the bundle directory before the installers upload. |

How the gate itself is protected:

- **Verification is off.** No scanner ever sends a found value to a provider to test it.
- **Scanners are pinned.** `Scripts/security/install-scanners.sh` installs each one at a fixed version and checks the SHA-256 published with that release. A mismatch stops the job.
- **Actions are pinned** to full commit SHAs.

### Not yet covered

- **Swift and Kotlin static analysis.** CodeQL needs a compiled build for these languages: a macOS runner for the iOS app and Mac gateway, and a Gradle build for Android. Until that job exists, those sources rely on review and the tests.
- **Installer formats.** The pre-upload scan opens zip and tar. Installers (dmg, msi, deb, rpm, AppImage) are opened by a periodic deep artifact audit instead. Tauri compresses the web bundle into the binary, so `Desktop/dist` is scanned before it is embedded.

## Reviewed findings and exceptions

These files record things a person has reviewed and found acceptable:

- **`.security-baseline.json`** lists scanner hits reviewed and found not to be secrets, such as an upstream GPG fingerprint or a test asserting that a URL with credentials is rejected. Each entry names one exact occurrence (scanner, rule, commit, file and line) and carries a classification and a reason. There are no path or detector wildcards. An entry without a reason makes the gate fail.
- **`.secret-scan-allow`** does the same for `Scripts/secret_scan.py`, one `<path-glob> <rule> <reason>` per line. It can never exempt private keys or secret-bearing file types.
- **`osv-scanner.toml`** lists dependency advisories that have no fixed version. Each entry has a reason and an expiry date; after that date the gate fails again. An advisory with a fix is never listed: upgrade instead.

## Repository settings these gates rely on

The checks only block a merge once branch protection on `main` requires them. The owner applies those settings; this repository does not change them.
